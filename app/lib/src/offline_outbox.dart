/// Per-host persistent outbox for non-message actions (approvals, answers,
/// stop, archive, read, rename, session settings) sent while disconnected or
/// lost in transit when the socket dropped.
library;

import 'dart:async';
import 'dart:convert';

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import 'disk_session_cache.dart';
import 'host_connection.dart';
import 'prefs.dart';

final _log = Logger('offline_outbox');

/// Maximum number of automatic re-enqueue attempts after `connectionLost`
/// before giving up on a specific action.
const maxOutboxRequeueAttempts = 3;

/// Action `type` values that are safe to queue locally while offline and
/// replay FIFO once the host reconnects.
const retryableOutboxActionTypes = <String>{
  'chat/toolCallConfirmed',
  'chat/toolCallResultConfirmed',
  'chat/inputCompleted',
  'chat/turnCancelled',
  'session/isArchivedChanged',
  'session/isReadChanged',
  'session/titleChanged',
  'session/workingDirectoryReplaced',
  'session/configChanged',
};

/// Action types where only the newest value per `(channel, type)` matters.
const _coalescedActionTypes = <String>{
  'session/isArchivedChanged',
  'session/isReadChanged',
};

/// Whether [action] can be queued in the offline outbox and retried on
/// reconnect.
bool isRetryableOutboxAction(JsonMap action) =>
    action['type'] is String &&
    retryableOutboxActionTypes.contains(action['type']);

/// A non-message action waiting for a host to connect.
class QueuedAction {
  /// Creates a [QueuedAction].
  const QueuedAction({
    required this.id,
    required this.channel,
    required this.action,
    this.attempts = 0,
  });

  /// Unique client-side identifier for deduplication.
  final String id;

  /// Target AHP channel URI.
  final String channel;

  /// JSON action payload.
  final JsonMap action;

  /// How many times this action has already been automatically re-queued
  /// after a connection drop.
  final int attempts;

  /// Returns a copy with [attempts] incremented.
  QueuedAction withAttempt() => QueuedAction(
    id: id,
    channel: channel,
    action: action,
    attempts: attempts + 1,
  );
}

/// Prefs key for [host]'s persisted offline outbox.
String offlineOutboxPrefsKey(String host) =>
    'offline_outbox_${diskCacheKey(host)}';

/// Encodes [queue] as a JSON string for [PrefsStore].
String encodeQueuedActions(List<QueuedAction> queue) => jsonEncode([
  for (final item in queue)
    {
      'id': item.id,
      'channel': item.channel,
      'action': item.action,
      'attempts': item.attempts,
    },
]);

/// Decodes a JSON string from [PrefsStore] into [QueuedAction]s, ignoring
/// malformed or non-retryable entries.
List<QueuedAction> decodeQueuedActions(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    final items = <QueuedAction>[];
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final id = entry['id'];
      final channel = entry['channel'];
      final action = entry['action'];
      if (id is! String || channel is! String || action is! Map) continue;
      final actionMap = Map<String, Object?>.from(action);
      if (!isRetryableOutboxAction(actionMap)) continue;
      final attempts = entry['attempts'] is int ? entry['attempts']! as int : 0;
      items.add(
        QueuedAction(
          id: id,
          channel: channel,
          action: actionMap,
          attempts: attempts,
        ),
      );
    }
    return items;
  } on Object {
    return const [];
  }
}

/// Appends [item] to [queue], deduplicating by `id` and coalescing idempotent
/// toggle actions on the same `(channel, type)`.
List<QueuedAction> enqueueOutboxAction(
  List<QueuedAction> queue,
  QueuedAction item,
) {
  if (queue.any((existing) => existing.id == item.id)) return queue;
  final type = item.action['type'];
  final coalesced = type is String && _coalescedActionTypes.contains(type);
  return [
    for (final existing in queue)
      if (!coalesced ||
          existing.channel != item.channel ||
          existing.action['type'] != type)
        existing,
    item,
  ];
}

/// Removes the action with [id] from [queue].
List<QueuedAction> removeOutboxAction(List<QueuedAction> queue, String id) => [
  for (final item in queue)
    if (item.id != id) item,
];

/// Per-host offline outbox of non-message actions waiting to be sent.
final offlineOutboxProvider =
    NotifierProvider.family<OfflineOutboxNotifier, List<QueuedAction>, String>(
      OfflineOutboxNotifier.new,
    );

/// Holds one host's queued non-message actions, persists them in [PrefsStore],
/// automatically re-queues retryable actions lost in transit, and flushes them
/// FIFO when the host connects.
class OfflineOutboxNotifier extends Notifier<List<QueuedAction>> {
  /// Creates the outbox for the host with key [host].
  OfflineOutboxNotifier(this.host);

  /// The host key ([SavedHost.key]).
  final String host;

  StreamSubscription<ActionFailure>? _failureSub;
  final _requeueCounts = <String, int>{};

  @override
  List<QueuedAction> build() {
    final connection = ref.read(hostConnectionProvider(host).notifier);
    _failureSub = connection.failures.listen(_onFailure);
    ref.onDispose(() {
      unawaited(_failureSub?.cancel());
      _failureSub = null;
    });
    ref.listen(hostConnectionProvider(host), (previous, next) {
      if (next.status == ConnectionStatus.connected && state.isNotEmpty) {
        _flush();
      } else if (previous != null &&
          previous.status != ConnectionStatus.disconnected &&
          next.status == ConnectionStatus.disconnected) {
        clear();
      }
    });
    unawaited(_hydrate());
    return const [];
  }

  Future<void> _hydrate() async {
    final raw = await ref
        .read(prefsStoreProvider)
        .read(offlineOutboxPrefsKey(host));
    if (!ref.mounted) return;
    final loaded = decodeQueuedActions(raw);
    if (loaded.isEmpty) return;
    var merged = loaded;
    for (final item in state) {
      merged = enqueueOutboxAction(merged, item);
    }
    state = merged;
    if (ref.read(hostConnectionProvider(host)).status ==
        ConnectionStatus.connected) {
      _flush();
    }
  }

  void _persist() {
    unawaited(
      ref
          .read(prefsStoreProvider)
          .write(offlineOutboxPrefsKey(host), encodeQueuedActions(state)),
    );
  }

  void _onFailure(ActionFailure failure) {
    if (failure.kind != ActionFailureKind.connectionLost) return;
    if (!isRetryableOutboxAction(failure.action)) return;
    final key = '${failure.channel}:${jsonEncode(failure.action)}';
    final count = (_requeueCounts[key] ?? 0) + 1;
    if (count > maxOutboxRequeueAttempts) return;
    _requeueCounts[key] = count;
    enqueue(
      QueuedAction(
        id: const Uuid().v4(),
        channel: failure.channel,
        action: failure.action,
        attempts: count,
      ),
    );
    if (ref.read(hostConnectionProvider(host)).status ==
        ConnectionStatus.connected) {
      scheduleMicrotask(() {
        if (ref.mounted &&
            ref.read(hostConnectionProvider(host)).status ==
                ConnectionStatus.connected &&
            state.isNotEmpty) {
          _flush();
        }
      });
    }
  }

  /// Appends [item] to the outbox and persists it.
  void enqueue(QueuedAction item) {
    final next = enqueueOutboxAction(state, item);
    if (identical(next, state)) return;
    state = next;
    _persist();
  }

  /// Queues [action] for [channel] if it is a retryable outbox action.
  /// Returns `true` when queued.
  bool enqueueIfRetryable(String channel, JsonMap action) {
    if (!isRetryableOutboxAction(action)) return false;
    enqueue(
      QueuedAction(id: const Uuid().v4(), channel: channel, action: action),
    );
    return true;
  }

  /// Clears all queued actions and updates persistence.
  void clear() {
    final hadItems = state.isNotEmpty;
    _requeueCounts.clear();
    state = const [];
    if (hadItems) _persist();
  }

  void _flush() {
    final connection = ref.read(hostConnectionProvider(host).notifier);
    final remaining = <QueuedAction>[];
    var disconnectedMidFlush = false;
    for (final item in state) {
      if (disconnectedMidFlush) {
        remaining.add(item);
        continue;
      }
      try {
        connection.dispatch(item.channel, item.action);
      } on UnsupportedActionError catch (error) {
        _log.fine('dropping unsupported queued action: $error');
      } on StateError {
        disconnectedMidFlush = true;
        remaining.add(item);
      }
    }
    if (remaining.length != state.length) {
      state = remaining;
      _persist();
    }
  }
}
