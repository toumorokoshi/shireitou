/// Riverpod state for the connections to AHP hosts, one [HostConnection]
/// per host (AV-012), and the [HostScope] that tells widgets which host
/// they show.
library;

import 'dart:async';

import 'package:ahp_client/ahp_client.dart';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import 'auth/oauth_browser.dart';
import 'auth/sign_in_dialog.dart';
import 'composer/completion_cache.dart';
import 'disk_session_cache.dart';
import 'hosts/host_store.dart';
import 'hosts/open_hosts.dart';
import 'hosts/saved_hosts.dart';
import 'session_cache.dart';
import 'session_list/pinned_store.dart';

final _log = Logger('host_connection');

/// A host's state, by host key ([SavedHost.key], the URL without its
/// token). Widgets watch this; the [AhpClient] owns the socket and
/// publishes [HostState] changes.
final hostConnectionProvider =
    NotifierProvider.family<HostConnection, HostState, String>(
      HostConnection.new,
    );

/// How long the host's tool calls ran, as this app saw them (AHP-032,
/// AV-077), by host key. [HostConnection] feeds it every state; it lasts
/// as long as the app runs.
final toolCallTimingsProvider =
    NotifierProvider.family<ToolCallTimingsNotifier, ToolCallTimings, String>(
      ToolCallTimingsNotifier.new,
    );

/// Holds one host's [ToolCallTimings].
class ToolCallTimingsNotifier extends Notifier<ToolCallTimings> {
  /// Creates the timings of the host with key [host].
  ToolCallTimingsNotifier(this.host);

  /// The host key ([SavedHost.key]).
  final String host;

  @override
  ToolCallTimings build() => const {};

  /// Advances the timings to [next], observed at [now].
  void observe(HostState next, DateTime now) =>
      state = observeToolCalls(state, next, now);
}

/// The sessions of a host, by host key, with background work running in
/// a chat the app mirrors (AHP-033). It changes only when that set does,
/// not with every streamed delta.
final backgroundWorkSessionsProvider =
    NotifierProvider.family<BackgroundWorkSessions, Set<String>, String>(
      BackgroundWorkSessions.new,
    );

/// Follows one host's [sessionsWithBackgroundWork].
class BackgroundWorkSessions extends Notifier<Set<String>> {
  /// Creates the busy sessions of the host with key [host].
  BackgroundWorkSessions(this.host);

  /// The host key ([SavedHost.key]).
  final String host;

  @override
  Set<String> build() {
    ref.listen(
      hostConnectionProvider(host),
      (_, next) => state = sessionsWithBackgroundWork(next),
    );
    return sessionsWithBackgroundWork(ref.read(hostConnectionProvider(host)));
  }

  @override
  bool updateShouldNotify(Set<String> previous, Set<String> next) =>
      !setEquals(previous, next);
}

/// The protected resources a host holds a token for (AHP-060), by host
/// key.
final signedInResourcesProvider = StreamProvider.family<Set<String>, String>(
  (ref, host) =>
      ref.watch(hostConnectionProvider(host).notifier).signedInChanges,
);

/// Tells the widgets below which host (a [SavedHost.key]) they show, so
/// they can watch `hostConnectionProvider(context.host)`. Routes pushed
/// from inside need their own [HostScope].
class HostScope extends InheritedWidget {
  /// Creates a [HostScope] for [host].
  const HostScope({super.key, required this.host, required super.child});

  /// The host key.
  final String host;

  /// The host of the nearest [HostScope]. It does not register a
  /// dependency: views are keyed by host, so it never changes under them.
  static String of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<HostScope>()?.host ??
      (throw FlutterError('No HostScope above ${context.widget}'));

  @override
  bool updateShouldNotify(HostScope oldWidget) => host != oldWidget.host;
}

/// Shorthand for [HostScope.of].
extension HostScopeContext on BuildContext {
  /// The key of the host this part of the tree shows.
  String get host => HostScope.of(this);
}

/// Whether the transition [previous] -> [next] only streams content into an
/// already-active turn (such as `chat/delta`, `chat/reasoning`,
/// `chat/toolCallDelta`, or `chat/usage`) without changing connection state,
/// catalogues, turn lifecycle, or part counts. Such updates can be safely
/// coalesced at the UI boundary to avoid re-parsing markdown on every token.
bool isCoalescableChatUpdate(HostState previous, HostState next) {
  if (previous.status != ConnectionStatus.connected ||
      next.status != ConnectionStatus.connected) {
    return false;
  }
  if (previous.root != next.root ||
      previous.sessions != next.sessions ||
      previous.sessionChannels != next.sessionChannels ||
      previous.terminalChannels != next.terminalChannels ||
      previous.changesetChannels != next.changesetChannels ||
      previous.canvasChannels != next.canvasChannels ||
      previous.missingChannels != next.missingChannels ||
      previous.latencyMs != next.latencyMs ||
      previous.error != next.error ||
      previous.chatChannels == next.chatChannels ||
      previous.chatChannels.length != next.chatChannels.length) {
    return false;
  }
  for (final MapEntry(key: uri, value: nextMirror)
      in next.chatChannels.entries) {
    final prevMirror = previous.chatChannels[uri];
    if (prevMirror == null) return false;
    if (identical(prevMirror, nextMirror)) continue;
    final prevChat = prevMirror.state;
    final nextChat = nextMirror.state;
    final prevTurn = prevChat.activeTurn;
    final nextTurn = nextChat.activeTurn;
    if (prevTurn == null ||
        nextTurn == null ||
        prevTurn.id != nextTurn.id ||
        prevChat.turns.length != nextChat.turns.length ||
        prevChat.status != nextChat.status ||
        (prevChat.queuedMessages?.length ?? 0) !=
            (nextChat.queuedMessages?.length ?? 0) ||
        prevTurn.responseParts.length != nextTurn.responseParts.length ||
        (prevChat.backgroundWork?.length ?? 0) !=
            (nextChat.backgroundWork?.length ?? 0)) {
      return false;
    }
    for (var i = 0; i < prevTurn.responseParts.length; i++) {
      final prevPart = prevTurn.responseParts[i];
      final nextPart = nextTurn.responseParts[i];
      if (identical(prevPart, nextPart)) continue;
      if (prevPart.runtimeType != nextPart.runtimeType) return false;
      if (prevPart is ToolCallResponsePart &&
          nextPart is ToolCallResponsePart &&
          prevPart.toolCall.runtimeType != nextPart.toolCall.runtimeType) {
        return false;
      }
    }
  }
  return true;
}

/// Holds the [AhpClient] for one host and mirrors its state.
class HostConnection extends Notifier<HostState> {
  /// Creates the connection holder for the host with key [host].
  HostConnection(this.host);

  /// The host key ([SavedHost.key]).
  final String host;

  AhpClient? _client;
  StreamSubscription<HostState>? _subscription;
  StreamSubscription<ActionFailure>? _failureSubscription;
  final _failures = StreamController<ActionFailure>.broadcast();
  HostAuthenticator? _auth;
  StreamSubscription<Set<String>>? _authSubscription;
  final _signedIn = StreamController<Set<String>>.broadcast();
  Set<String> _signedInNow = const {};

  /// The host's earlier `completions` answers, shown while it answers
  /// again (AV-044).
  final completionCache = CompletionCache();

  /// Recently read sessions for this host, shown immediately when switching
  /// back while the live subscription refreshes.
  final sessionCache = SessionCache();
  final _warmAttempted = <String>{};
  bool _warmingActive = false;
  Timer? _warmDelayTimer;
  SessionCatalogue _hydratedCatalogue = emptyCatalogue;
  Timer? _diskFlushTimer;
  bool _catalogueDirty = false;
  final _dirtySessions = <String>{};
  final _removedSessions = <String>{};
  Timer? _deltaThrottleTimer;
  HostState? _pendingDeltaState;

  static const _warmStartDelay = Duration(seconds: 2);
  static const _warmStepDelay = Duration(milliseconds: 250);
  static const _diskFlushDelay = Duration(seconds: 1);
  static const _deltaThrottleInterval = Duration(milliseconds: 50);

  @override
  HostState build() {
    ref.onDispose(_dispose);
    ref.listen(pinnedSessionsProvider, (_, pinned) {
      _scheduleWarmPinned(pinned);
    });
    return const HostState();
  }

  /// Returns the cached snapshot for [session] without changing its recency.
  CachedSession? cachedSession(String session) => sessionCache.peek(session);

  /// Marks [session] as most recently used in [sessionCache].
  void touchCachedSession(String session) => sessionCache[session];

  /// This client's actions that were undone: rejected by the host, not
  /// confirmed in time, or lost in a reconnect (AHP-022).
  Stream<ActionFailure> get failures => _failures.stream;

  /// Connects to [url], adding [token] as the `tkn` query parameter, and
  /// remembers the host (with its optional [name]) once connected. On
  /// native platforms the token is also sent as an `Authorization: Bearer`
  /// header (AHP-002). With [retry], a host that cannot be reached keeps
  /// being retried, reconnecting, instead of failing (`AhpClient.connect`).
  Future<void> connect(
    String url, {
    String? token,
    String? name,
    bool retry = false,
  }) async {
    await _dispose();
    sessionCache.clear();
    _warmAttempted.clear();
    _hydratedCatalogue = emptyCatalogue;
    await _hydrateFromDisk();
    final client = AhpClient(
      uri: withConnectionToken(normalizeHostUri(url), token?.trim()),
      clientInfo: const Implementation(name: 'shireitou', version: '0.1.0'),
    );
    _client = client;
    _subscription = client.states.listen(_publish);
    _failureSubscription = client.failures.listen(_failures.add);
    // Before connecting, so saved tokens are pushed on the first
    // connection and -32007 is answered from the start.
    final auth = HostAuthenticator(
      client: client,
      store: HostTokenStore(ref.read(hostStoreProvider), host),
      interactive: (challenge) =>
          promptSignIn(challenge, browserSignIn: browserSignIn),
    );
    _auth = auth;
    _authSubscription = auth.changes.listen((resources) {
      _signedInNow = resources;
      _signedIn.add(resources);
    });
    await auth.start();
    await client.connect(retry: retry);
    if (client.state.status == ConnectionStatus.connected) {
      await ref
          .read(savedHostsProvider.notifier)
          .remember(
            SavedHost(
              url: url.trim(),
              token: token?.trim() ?? '',
              name: name?.trim() ?? '',
            ),
          );
    }
  }

  Future<void> _hydrateFromDisk() async {
    final disk = ref.read(sessionDiskCacheProvider);
    final catalogue = await disk.loadCatalogue(host);
    final sessions = await disk.loadSessions(
      host,
      limit: sessionCache.capacity,
    );
    if (!ref.mounted) return;
    for (final MapEntry(:key, :value) in sessions) {
      sessionCache.remember(key, value);
    }
    if (catalogue.isNotEmpty) {
      _hydratedCatalogue = catalogue;
      state = state.copyWith(sessions: catalogue);
    }
  }

  /// Retries or pings now instead of waiting (`AhpClient.checkConnection`).
  /// When [fast] is true (for example on system wake), uses a short single-miss
  /// liveness probe.
  void checkConnection({bool fast = false}) =>
      _client?.checkConnection(fast: fast);

  /// Closes any current socket or stalled attempt and reconnects immediately
  /// (`AhpClient.forceReconnect`).
  void forceReconnect() => _client?.forceReconnect();

  /// Closes the connection.
  Future<void> disconnect() async {
    await _dispose();
    sessionCache.clear();
    _warmAttempted.clear();
    _hydratedCatalogue = emptyCatalogue;
    _dirtySessions.clear();
    _removedSessions.clear();
    _catalogueDirty = false;
    await ref.read(sessionDiskCacheProvider).clearHost(host);
    _publish(const HostState());
  }

  void _publish(HostState next) {
    final baseline = _pendingDeltaState ?? state;
    if (isCoalescableChatUpdate(baseline, next)) {
      if (_deltaThrottleTimer != null) {
        _pendingDeltaState = next;
        return;
      }
      _applyPublish(next);
      _deltaThrottleTimer = Timer(_deltaThrottleInterval, () {
        _deltaThrottleTimer = null;
        final pending = _pendingDeltaState;
        _pendingDeltaState = null;
        if (pending != null && ref.mounted) {
          _applyPublish(pending);
        }
      });
      return;
    }
    _deltaThrottleTimer?.cancel();
    _deltaThrottleTimer = null;
    _pendingDeltaState = null;
    _applyPublish(next);
  }

  void _applyPublish(HostState next) {
    final previous = state;
    final effective =
        next.status != ConnectionStatus.connected &&
            next.sessions.isEmpty &&
            _hydratedCatalogue.isNotEmpty
        ? next.copyWith(sessions: _hydratedCatalogue)
        : next;
    if (next.status == ConnectionStatus.connected) {
      _hydratedCatalogue = emptyCatalogue;
    }
    ref
        .read(toolCallTimingsProvider(host).notifier)
        .observe(effective, clock.now());
    final delta = recordSessionCache(sessionCache, previous, effective);
    state = effective;
    if (effective.status == ConnectionStatus.connected) {
      if (!identical(previous.sessions, effective.sessions)) {
        _catalogueDirty = true;
      }
      if (delta.updated.isNotEmpty ||
          delta.removed.isNotEmpty ||
          _catalogueDirty) {
        _dirtySessions.addAll(delta.updated);
        _dirtySessions.removeAll(delta.removed);
        _removedSessions.addAll(delta.removed);
        _removedSessions.removeAll(delta.updated);
        _scheduleDiskFlush();
      }
    }
    if (effective.status == ConnectionStatus.connected &&
        (previous.status != ConnectionStatus.connected ||
            !identical(previous.sessions, effective.sessions) ||
            (isHighLatencyMs(previous.latencyMs) &&
                !isHighLatencyMs(effective.latencyMs)))) {
      _scheduleWarmPinned(ref.read(pinnedSessionsProvider));
    }
  }

  void _scheduleDiskFlush() {
    _diskFlushTimer?.cancel();
    _diskFlushTimer = Timer(_diskFlushDelay, () {
      _diskFlushTimer = null;
      unawaited(_flushDiskCache());
    });
  }

  Future<void> _flushDiskCache() async {
    if (!ref.mounted) return;
    final disk = ref.read(sessionDiskCacheProvider);
    final saveCatalogue = _catalogueDirty;
    final updated = Set<String>.of(_dirtySessions);
    final removed = Set<String>.of(_removedSessions);
    _catalogueDirty = false;
    _dirtySessions.clear();
    _removedSessions.clear();
    if (saveCatalogue) {
      await disk.saveCatalogue(host, state.sessions);
    }
    for (final sessionUri in updated) {
      final cached = sessionCache.peek(sessionUri);
      if (cached != null) {
        await disk.saveSession(host, sessionUri, cached);
      }
    }
    for (final sessionUri in removed) {
      await disk.removeSession(host, sessionUri);
    }
  }

  void _scheduleWarmPinned(Set<SessionRef> pinned) {
    if (_client == null ||
        state.status != ConnectionStatus.connected ||
        isHighLatencyMs(state.latencyMs)) {
      _warmDelayTimer?.cancel();
      _warmDelayTimer = null;
      return;
    }
    if (pinnedSessionsToWarm(
      host: host,
      pinned: pinned,
      state: state,
      cache: sessionCache,
      attempted: _warmAttempted,
    ).isEmpty) {
      return;
    }
    if (_warmingActive || _warmDelayTimer != null) return;
    _warmDelayTimer = Timer(_warmStartDelay, () {
      _warmDelayTimer = null;
      if (!ref.mounted) return;
      unawaited(_drainWarmQueue());
    });
  }

  Future<void> _drainWarmQueue() async {
    if (_warmingActive) return;
    _warmingActive = true;
    try {
      while (true) {
        final client = _client;
        if (client == null ||
            state.status != ConnectionStatus.connected ||
            isHighLatencyMs(state.latencyMs)) {
          break;
        }
        final next = pinnedSessionsToWarm(
          host: host,
          pinned: ref.read(pinnedSessionsProvider),
          state: state,
          cache: sessionCache,
          attempted: _warmAttempted,
        );
        if (next.isEmpty) break;
        final session = next.first;
        _warmAttempted.add(session);
        String? chat;
        var opened = false;
        try {
          chat = await client.openSession(session);
          opened = true;
        } on Object catch (error) {
          _log.fine('could not pre-cache pinned session $session: $error');
        } finally {
          if (opened) {
            client.closeSession(session, chat);
          }
        }
        await Future<void>.delayed(_warmStepDelay);
        if (!ref.mounted || !identical(_client, client)) break;
      }
    } finally {
      _warmingActive = false;
    }
  }

  /// Subscribes to [session] and its default chat; returns the chat URI.
  Future<String?> openSession(String session) =>
      _connected.openSession(session);

  /// Releases what [openSession] subscribed to.
  void closeSession(String session, String? chat) =>
      _client?.closeSession(session, chat);

  /// Subscribes to [channel], mirrored as [kind] (reference counted,
  /// AHP-020). Pair every call with [unsubscribe].
  Future<void> subscribe(
    String channel,
    ChannelKind kind, {
    SubscribeView? view,
  }) async {
    await _connected.subscribe(channel, kind: kind, view: view);
  }

  /// Releases a [subscribe]. A chat or session with background work stays
  /// subscribed until the work ends (`AhpClient.release`).
  void unsubscribe(String channel) => _client?.release(channel);

  /// Pages older turns into [chat] when the host windowed it (AV-068,
  /// AHP-029). False when there is nothing more to load.
  Future<bool> loadOlderTurns(String chat) => _connected.loadOlderTurns(chat);

  /// Pages all remaining older turns into [chat] (AHP-029).
  Future<void> loadAllTurns(String chat) => _connected.loadAllTurns(chat);

  /// Reads a `ContentRef` [uri] (`resourceRead`), for example a side of a
  /// file edit.
  Future<ResourceReadResult> readResource(String uri) =>
      _connected.readResource(uri, encoding: ContentEncoding.utf8);

  /// Runs a host-declared changeset operation (AV-103).
  Future<InvokeChangesetOperationResult> invokeChangesetOperation(
    String changeset,
    String operationId, {
    ChangesetOperationTarget? target,
  }) => _connected.invokeChangesetOperation(
    changeset,
    operationId,
    target: target,
  );

  /// Moves [chat] within its session (`moveChat`, 1.0.0; AV-069).
  Future<MoveChatResult> moveChat(
    String chat,
    ChatMoveDestination destination,
  ) => _connected.moveChat(chat, destination);

  /// Forks [source] at its completed turn [turnId] into the new chat
  /// [chat] of [session] (`createChat`, AV-144). The chat arrives as
  /// `session/chatAdded`.
  Future<void> forkChat(
    String session, {
    required String chat,
    required String source,
    required String turnId,
  }) => _connected.createChat(
    session,
    chat,
    source: ForkChatSource(chat: source, turnId: turnId),
  );

  /// Dispatches a client action on [channel] (write-ahead, AHP-022) and
  /// returns its `clientSeq`, which an [ActionFailure] for it carries.
  /// Throws [StateError] when not connected or when the negotiated protocol
  /// version does not know the action ([UnsupportedActionError]).
  int dispatch(String channel, JsonMap action) =>
      _connected.dispatch(channel, action);

  /// This client's `clientId` on the host, while connected.
  String? get clientId => _client?.clientId;

  /// Pushes [token] for the protected [resource] (`authenticate`, with
  /// its remaining lifetime and scopes), keeps it for this host (secure
  /// storage) and refreshes it before it expires (AHP-060). Throws when
  /// the host refuses it.
  Future<void> pushToken(String resource, ResourceToken token) =>
      (_auth ?? (throw StateError('not connected to a host'))).push(
        resource,
        token,
      );

  /// Signs in to [challenge]'s resource in the browser (OAuth with PKCE)
  /// and returns the token, without pushing it.
  Future<ResourceToken> browserSignIn(AuthChallenge challenge) async {
    final browser = ref.read(oauthBrowserProvider);
    return signInWithBrowser(
      resource: challenge.resource,
      oauthClient: challenge.oauthClient,
      requiredScopes: challenge.requiredScopes,
      receiver: await browser.receiver(),
      openBrowser: browser.open,
    );
  }

  /// The protected resources this host holds a token for.
  Set<String> get signedIn => _signedInNow;

  /// [signedIn], now and after every change.
  Stream<Set<String>> get signedInChanges async* {
    yield _signedInNow;
    yield* _signedIn.stream;
  }

  /// Lists a folder on the host (`resourceList`, AV-043).
  Future<List<DirectoryEntry>> listDirectory(String uri) =>
      _connected.listDirectory(uri);

  /// The session settings [provider] takes in [workingDirectory]
  /// (`resolveSessionConfig`, AV-041).
  Future<ResolveSessionConfigResult> resolveSessionConfig({
    String? provider,
    String? workingDirectory,
    JsonMap? config,
  }) => _connected.resolveSessionConfig(
    provider: provider,
    workingDirectory: workingDirectory,
    config: config,
  );

  /// Suggested values for a dynamic session setting
  /// (`sessionConfigCompletions`).
  Future<List<SessionConfigValueItem>> sessionConfigCompletions({
    required String property,
    String? provider,
    String? workingDirectory,
    JsonMap? config,
    String? query,
  }) => _connected.sessionConfigCompletions(
    property: property,
    provider: provider,
    workingDirectory: workingDirectory,
    config: config,
    query: query,
  );

  /// The host's completions for [text] typed in [chat] with the cursor at
  /// [offset] (`completions`, AV-044).
  Future<List<CompletionItem>> completions({
    required String chat,
    required String text,
    required int offset,
  }) => _connected.completions(chat: chat, text: text, offset: offset);

  /// Creates a session for [provider] in [workingDirectory] with the
  /// session settings [config], and sends [prompt] as its first turn with
  /// [model] and [attachments] (AV-040, AV-041, AV-044). Returns the
  /// session's URI as the host lists it. Throws
  /// [SessionCreationFailedError] as soon as the host reports that the
  /// session could not start.
  Future<String> startSession({
    required String provider,
    required String workingDirectory,
    required String prompt,
    List<MessageAttachment> attachments = const [],
    ModelSelection? model,
    JsonMap? config,
  }) async {
    final client = _connected;
    final session = await client.createSession(
      provider: provider,
      workingDirectories: [workingDirectory],
      config: config == null || config.isEmpty ? null : config,
    );
    final chat = await client.openSession(session);
    if (chat != null) {
      client.dispatch(
        chat,
        ChatTurnStartedAction(
          turnId: const Uuid().v4(),
          startedAt: DateTime.now().toUtc().toIso8601String(),
          message: userMessage(prompt, model: model, attachments: attachments),
        ).toJson(),
      );
    }
    client.closeSession(session, chat);
    return session;
  }

  AhpClient get _connected =>
      _client ?? (throw StateError('not connected to a host'));

  Future<void> _dispose() async {
    _deltaThrottleTimer?.cancel();
    _deltaThrottleTimer = null;
    _pendingDeltaState = null;
    _warmDelayTimer?.cancel();
    _warmDelayTimer = null;
    _diskFlushTimer?.cancel();
    _diskFlushTimer = null;
    await _authSubscription?.cancel();
    _authSubscription = null;
    await _auth?.close();
    _auth = null;
    await _subscription?.cancel();
    _subscription = null;
    await _failureSubscription?.cancel();
    _failureSubscription = null;
    await _client?.close();
    _client = null;
  }
}
