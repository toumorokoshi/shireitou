/// Client-side queue for messages sent while a host is disconnected or lost
/// in transit when the connection dropped.
///
/// Messages are held locally in order, persisted in [PrefsStore] across app
/// restarts, and shown in [PendingMessagesPanel] with a distinct local-queue
/// indicator until the host connects, then flushed in order via
/// `sendMessageActionsForMessage`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:ahp_client/ahp_client.dart';
import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import '../disk_session_cache.dart';
import '../host_connection.dart';
import '../prefs.dart';
import 'chat_commands.dart';
import 'timeline_items.dart';

final _log = Logger('client_queued_messages');

/// Maximum number of automatic re-queue attempts for the same message ID
/// after repeated `connectionLost` failures.
const maxMessageRequeueAttempts = 3;

/// A message queued locally on the client while the host is disconnected.
class ClientQueuedMessage {
  /// Creates a [ClientQueuedMessage].
  const ClientQueuedMessage({
    required this.id,
    required this.chat,
    required this.message,
    this.sendNow = false,
    this.steer = false,
  });

  /// Unique ID for the turn or pending message once sent.
  final String id;

  /// The chat channel URI this message targets.
  final String chat;

  /// The composed user message (text, model, attachments).
  final Message message;

  /// Whether the user asked to stop a running turn and send immediately.
  final bool sendNow;

  /// Whether the user asked to steer the running turn at the next step.
  final bool steer;
}

/// Prefs key for [host]'s persisted locally queued messages.
String clientQueuedMessagesPrefsKey(String host) =>
    'client_queued_messages_${diskCacheKey(host)}';

/// Encodes [queue] as a JSON string for [PrefsStore].
String encodeClientQueuedMessages(List<ClientQueuedMessage> queue) =>
    jsonEncode([
      for (final m in queue)
        {
          'id': m.id,
          'chat': m.chat,
          'message': m.message.toJson(),
          'sendNow': m.sendNow,
          if (m.steer) 'steer': true,
        },
    ]);

/// Decodes a JSON string from [PrefsStore] into [ClientQueuedMessage]s,
/// ignoring malformed entries.
List<ClientQueuedMessage> decodeClientQueuedMessages(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    final items = <ClientQueuedMessage>[];
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final id = entry['id'];
      final chat = entry['chat'];
      final msgRaw = entry['message'];
      if (id is! String || chat is! String || msgRaw is! Map) continue;
      try {
        items.add(
          ClientQueuedMessage(
            id: id,
            chat: chat,
            message: Message.fromJson(Map<String, Object?>.from(msgRaw)),
            sendNow: entry['sendNow'] == true,
            steer: entry['steer'] == true,
          ),
        );
      } on Object {
        // Skip corrupt entries.
      }
    }
    return items;
  } on Object {
    return const [];
  }
}

/// Reconstructs a [ClientQueuedMessage] from a `connectionLost`
/// [ActionFailure] for a user message (`chat/turnStarted` or a queued
/// `chat/pendingMessageSet`), or returns `null` if [failure] is not a
/// recoverable message send.
ClientQueuedMessage? recoverableClientMessage(ActionFailure failure) {
  if (failure.kind != ActionFailureKind.connectionLost) return null;
  final action = failure.action;
  final type = action['type'];
  if (type == 'chat/turnStarted') {
    final id = action['turnId'];
    final msgRaw = action['message'];
    if (id is! String || msgRaw is! Map) return null;
    try {
      return ClientQueuedMessage(
        id: id,
        chat: failure.channel,
        message: Message.fromJson(Map<String, Object?>.from(msgRaw)),
      );
    } on Object {
      return null;
    }
  }
  if (type == 'chat/pendingMessageSet' && action['kind'] == 'queued') {
    final id = action['id'];
    final msgRaw = action['message'];
    if (id is! String || msgRaw is! Map) return null;
    try {
      return ClientQueuedMessage(
        id: id,
        chat: failure.channel,
        message: Message.fromJson(Map<String, Object?>.from(msgRaw)),
      );
    } on Object {
      return null;
    }
  }
  return null;
}

/// The [PendingMessageItem]s for [chat] from [queue], marked `clientQueued`.
List<PendingMessageItem> clientQueuedForChat(
  List<ClientQueuedMessage> queue,
  String chat,
) => [
  for (final m in queue)
    if (m.chat == chat)
      PendingMessageItem(
        PendingMessageKind.queued,
        PendingMessage(id: m.id, message: m.message),
        clientQueued: true,
      ),
];

/// Appends [message] to [queue], skipping duplicates with the same `id`.
List<ClientQueuedMessage> enqueueClientMessage(
  List<ClientQueuedMessage> queue,
  ClientQueuedMessage message,
) => queue.any((m) => m.id == message.id) ? queue : [...queue, message];

/// Replaces the text of the message with [id] in [queue].
List<ClientQueuedMessage> editClientMessage(
  List<ClientQueuedMessage> queue,
  String id,
  String text,
) => [
  for (final m in queue)
    if (m.id == id)
      ClientQueuedMessage(
        id: m.id,
        chat: m.chat,
        message: m.message.copyWith(text: text),
        sendNow: m.sendNow,
      )
    else
      m,
];

/// Removes the message with [id] from [queue].
List<ClientQueuedMessage> removeClientMessage(
  List<ClientQueuedMessage> queue,
  String id,
) => [
  for (final m in queue)
    if (m.id != id) m,
];

/// Moves the message at [from] to [to] within [chat]'s slice of [queue]
/// ([to] counted after the removal), leaving other chats' order intact.
List<ClientQueuedMessage> reorderClientMessages(
  List<ClientQueuedMessage> queue,
  String chat,
  int from,
  int to,
) {
  final chatItems = [
    for (final m in queue)
      if (m.chat == chat) m,
  ];
  if (from == to || from < 0 || from >= chatItems.length) return queue;
  final moved = chatItems.removeAt(from);
  chatItems.insert(to.clamp(0, chatItems.length), moved);
  var i = 0;
  return [for (final m in queue) m.chat == chat ? chatItems[i++] : m];
}

/// Per-host client-side queue of messages waiting for the host to connect.
final clientQueuedMessagesProvider =
    NotifierProvider.family<
      ClientQueuedMessagesNotifier,
      List<ClientQueuedMessage>,
      String
    >(ClientQueuedMessagesNotifier.new);

/// Holds one host's locally queued messages, persists them in [PrefsStore],
/// recovers messages lost to a dropped connection, and flushes them on connect.
class ClientQueuedMessagesNotifier extends Notifier<List<ClientQueuedMessage>> {
  /// Creates the client queue for the host with key [host].
  ClientQueuedMessagesNotifier(this.host);

  /// The host key ([SavedHost.key]).
  final String host;

  StreamSubscription<ActionFailure>? _failureSub;
  final _requeueCounts = <String, int>{};
  final _subscribingChats = <String>{};
  final _tempSubscribedChats = <String>{};

  @override
  List<ClientQueuedMessage> build() {
    final connection = ref.read(hostConnectionProvider(host).notifier);
    _failureSub = connection.failures.listen(_onFailure);
    ref.onDispose(() {
      unawaited(_failureSub?.cancel());
      _failureSub = null;
      _releaseAllTempChats();
    });
    ref.listen(hostConnectionProvider(host), (previous, next) {
      if (next.status == ConnectionStatus.connected && state.isNotEmpty) {
        _flush(next);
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
        .read(clientQueuedMessagesPrefsKey(host));
    if (!ref.mounted) return;
    final loaded = decodeClientQueuedMessages(raw);
    if (loaded.isEmpty) return;
    var merged = loaded;
    for (final item in state) {
      merged = enqueueClientMessage(merged, item);
    }
    state = merged;
    final hostState = ref.read(hostConnectionProvider(host));
    if (hostState.status == ConnectionStatus.connected) {
      _flush(hostState);
    }
  }

  void _persist() {
    unawaited(
      ref
          .read(prefsStoreProvider)
          .write(
            clientQueuedMessagesPrefsKey(host),
            encodeClientQueuedMessages(state),
          ),
    );
  }

  void _onFailure(ActionFailure failure) {
    final recovered = recoverableClientMessage(failure);
    if (recovered == null) return;
    final count = (_requeueCounts[recovered.id] ?? 0) + 1;
    if (count > maxMessageRequeueAttempts) return;
    _requeueCounts[recovered.id] = count;
    enqueue(recovered);
    final hostState = ref.read(hostConnectionProvider(host));
    if (hostState.status == ConnectionStatus.connected) {
      scheduleMicrotask(() {
        if (!ref.mounted) return;
        final current = ref.read(hostConnectionProvider(host));
        if (current.status == ConnectionStatus.connected && state.isNotEmpty) {
          _flush(current);
        }
      });
    }
  }

  /// Appends [message] to the queue and persists it.
  void enqueue(ClientQueuedMessage message) {
    final next = enqueueClientMessage(state, message);
    if (identical(next, state)) return;
    state = next;
    _persist();
  }

  /// Updates the text of the queued message [id].
  void edit(String id, String text) {
    state = editClientMessage(state, id, text);
    _persist();
  }

  /// Removes the message [id].
  void remove(String id) {
    final next = removeClientMessage(state, id);
    if (next.length == state.length) return;
    state = next;
    _persist();
  }

  /// Reorders [chat]'s queued messages from [from] to [to].
  void reorder(String chat, int from, int to) {
    final next = reorderClientMessages(state, chat, from, to);
    if (identical(next, state)) return;
    state = next;
    _persist();
  }

  /// Clears all locally queued messages.
  void clear() {
    final hadItems = state.isNotEmpty;
    _requeueCounts.clear();
    _subscribingChats.clear();
    _releaseAllTempChats();
    state = const [];
    if (hadItems) _persist();
  }

  void _releaseAllTempChats() {
    if (_tempSubscribedChats.isEmpty) return;
    final connection = ref.read(hostConnectionProvider(host).notifier);
    for (final chat in List<String>.of(_tempSubscribedChats)) {
      connection.unsubscribe(chat);
    }
    _tempSubscribedChats.clear();
  }

  void _ensureChatSubscribed(String chatUri) {
    if (!_subscribingChats.add(chatUri)) return;
    final connection = ref.read(hostConnectionProvider(host).notifier);
    unawaited(() async {
      try {
        await connection.subscribe(chatUri, ChannelKind.chat);
        if (!ref.mounted) {
          connection.unsubscribe(chatUri);
          return;
        }
        _tempSubscribedChats.add(chatUri);
        final current = ref.read(hostConnectionProvider(host));
        if (current.status == ConnectionStatus.connected && state.isNotEmpty) {
          _flush(current);
        }
      } on Object catch (error) {
        _log.fine(
          'could not subscribe to $chatUri to flush queued messages: $error',
        );
      } finally {
        _subscribingChats.remove(chatUri);
      }
    }());
  }

  void _flush(HostState hostState) {
    final connection = ref.read(hostConnectionProvider(host).notifier);
    final chats = <String, ChatState>{
      for (final entry in hostState.chatChannels.entries)
        entry.key: entry.value.state,
    };
    final remaining = <ClientQueuedMessage>[];
    final chatsToSubscribe = <String>{};
    var disconnectedMidFlush = false;
    var changed = false;

    for (final item in state) {
      if (disconnectedMidFlush) {
        remaining.add(item);
        continue;
      }
      if (hostState.missingChannels.contains(item.chat)) {
        changed = true;
        continue;
      }
      var chat = chats[item.chat];
      if (chat == null) {
        // Subscribe to the chat first so we see whether a turn is active on
        // the host before choosing turnStarted vs pendingMessageSet.
        remaining.add(item);
        chatsToSubscribe.add(item.chat);
        continue;
      }
      final actions = sendMessageActionsForMessage(
        chat,
        message: item.message,
        id: item.id,
        now: clock.now(),
        sendNow: item.sendNow,
        steer: item.steer,
      );
      try {
        for (final action in actions) {
          connection.dispatch(item.chat, action);
          chat = reduceChatJson(chat!, action);
        }
        chats[item.chat] = chat!;
        changed = true;
      } on StateError {
        // Connection dropped mid-flush; keep this and later messages queued.
        disconnectedMidFlush = true;
        remaining.add(item);
      }
    }

    if (changed) {
      state = remaining;
      _persist();
    }
    // Release any temporary subscriptions whose chats no longer have queued items.
    for (final chatUri in List<String>.of(_tempSubscribedChats)) {
      if (!remaining.any((m) => m.chat == chatUri)) {
        _tempSubscribedChats.remove(chatUri);
        connection.unsubscribe(chatUri);
      }
    }
    for (final chatUri in chatsToSubscribe) {
      _ensureChatSubscribed(chatUri);
    }
  }
}
