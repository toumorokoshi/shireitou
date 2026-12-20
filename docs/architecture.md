# Architecture

shireitou is split into a pure-Dart protocol client and a Flutter app. Both
follow the project's tenet of keeping state and I/O at the edges and protocol
logic in pure functions.

## packages/ahp_client

```
WebSocket ──► json_rpc_2 Peer ──► AhpClient (I/O edge)
                                     │  calls pure functions:
                                     │  applyInitializeResult, applyEnvelope,
                                     │  applySnapshot, applyDispatchedAction,
                                     │  applyRootNotification, applyReconnectResult
                                     ▼
                               HostState (immutable) ──► states stream
                                 root, sessions (catalogue),
                                 session, chat, terminal, changeset and
                                 canvas channels (ChannelMirror each)
```

- **Wire types:** generated from the protocol's 1.0.0 JSON Schemas into
  `lib/src/generated/` by `packages/ahp_wire_gen` (see
  [wire-types.md](wire-types.md)): immutable classes with
  `fromJson`/`toJson`/`copyWith`, sealed classes for `oneOf` unions (with
  an `…Unknown` fallback member), and enums. `wire.dart` re-exports them
  with a few hand-written helpers. Snapshots and action envelopes keep the
  channel state and action as JSON; the reducers decode them with
  `RootState`/`SessionState`/`ChatState` and the channel's action union
  (`RootAction`, `SessionAction`, `ChatAction`).
- **Transport and framing:** `web_socket_channel` opens the socket and
  `json_rpc_2`'s `Peer` handles JSON-RPC 2.0 in both directions (requests,
  responses, notifications). On native (`dart:io`), `openWebSocket`
  requests RFC 7692 `permessage-deflate` compression
  (`CompressionOptions.compressionDefault`). Inbound frames of at least
  `largeJsonFrameThreshold` (256 KB) are JSON-decoded in `Isolate.run`
  (`decodeJsonFrame`) while preserving strict FIFO ordering, so huge
  session/chat snapshots do not block liveness timers or UI frames. The
  connector is injectable, so tests use an in-memory
  `StreamChannelController` with a fake host peer.
- **Completions:** `completions.dart` is pure: `completionToken` finds
  the `/` or `@` word before the cursor, and `slashCommands` lists the
  user-invocable skills (with their file URI) and prompts of a
  customization list (the app's
  fallback when a host has no `completions`, and the fake host's
  answer). `AhpClient.completions` sends the command.
- **Handshake:** `initialize` offers `['1.0.0', '0.9.0']` and subscribes to
  `ahp-root://`. The token is carried in the URL's `tkn` query parameter;
  `handshakeFor(uri, TokenTransport)` (pure) decides the upgrade request.
  On native platforms (`transport_io.dart`, `IOWebSocketChannel`) the token
  is also sent as `Authorization: Bearer <token>`; on web
  (`transport_web.dart`, chosen by a conditional import) it stays in `tkn`
  only, since browsers cannot set upgrade headers (AHP-002).
- **State:** `HostState` holds the connection status, the root state, the
  session catalogue, and the last `serverSeq`. It is advanced only by pure
  functions in `host_state.dart`, `root_reducer.dart` and
  `session_catalogue.dart`.
- **Session catalogue:** the root channel's `RootState` does not contain the
  session list. The client loads it with `listSessions` (following
  `nextCursor`) and keeps it current from the `root/sessionAdded`,
  `root/sessionRemoved` and `root/sessionSummaryChanged` notifications.
  Those notifications are not replayed by `reconnect`, so the client reloads
  the list after every reconnect.
- **Session and chat channels:** `openSession(uri)` subscribes to the
  session channel, then to its `defaultChat` (pi derives it as
  `ahp-chat://default/<base64url(sessionUri)>` from the session URI it
  published). Their snapshots become
  `ChannelMirror<SessionState>` and `ChannelMirror<ChatState>` entries in
  `HostState`, advanced by `reduceSession` and `reduceChat`, ports of the
  protocol's `sessionReducer` and `chatReducer` that handle every 1.0.0
  action: turns, `chat/delta` streaming, reasoning, the tool call
  lifecycle (including MCP `auth-required`), input requests, pending
  messages and their order, background work, changesets, canvases,
  working directories, drafts; and on the session, chats and their order,
  customizations and MCP server state, server tools, active clients,
  working directories, `_meta` and the session-level `inputNeeded` list,
  which also sets the `InputNeeded` status bit. Tool calls are the
  generated `ToolCallState` sealed union, one class per lifecycle status.
- **Background work (AHP-033):** `ChatState.backgroundWork` is not in any
  summary, so the client only knows it for mirrored chats.
  `AhpClient.release` (used by `closeSession` and the app's
  `HostConnection.unsubscribe`) keeps a chat with background work, and a
  session with such a chat, subscribed until the host removes the last
  entry; every state change lets go of the ones that finished.
  `background_work.dart` is pure: `sessionsWithBackgroundWork` finds the
  busy sessions (through the session mirror's chats or the catalogue's
  `defaultChat` and `chats`, or a summary whose `_meta` reports a count
  under `pi-agent-host-protocol/backgroundWork`, which
  pi-agent-host-protocol keeps current with `root/sessionSummaryChanged`),
  and `withBackgroundWork` sets `InProgress`
  on their status. The app's `backgroundWorkSessionsProvider` follows
  that set (notifying only when it changes), and `allSessionsProvider`
  applies it, so the row's spinner, the "working" filter and the
  "Finished" notification all wait for the work to end.
- **Terminal, changeset and canvas channels:** `subscribe(uri, kind:)`
  with `ChannelKind.terminal`, `.changeset` or `.canvas` mirrors them too,
  advanced by `reduceTerminal` (`terminal_reducer.dart`, a port of
  `terminalReducer`), `reduceChangeset` and `reduceCanvasJson`
  (`changeset_reducer.dart`). Every mirrored kind goes through one
  generic `updateMirror`. `changesets.dart` expands a `Changeset`'s URI
  template (`{turnId}`, `{originalTurnId}`/`{modifiedTurnId}`) and
  classifies file edits (created, deleted, renamed, modified).
  `readResource` (`resourceRead`), `invokeChangesetOperation` and
  `moveChat` (1.0.0 only; `UnsupportedFeatureError` under 0.9.0) are
  plain requests, as is `createChat`; `chat_forks.dart` holds the
  gates for a fork (`canForkChats`, `isForkableTurn`, AHP-045).
- **Tool call timings (AHP-032):** AHP sends a duration for a finished
  turn (measured by the host) and a terminal command, but none for a
  tool call, and says not to subtract its timestamps (other clocks).
  `tool_call_timings.dart` is pure: `observeToolCalls(timings, state,
now)` takes every state the client publishes (each action is its own
  state, so each status change is seen when it happens) and keeps a
  `ToolCallTiming` per chat and `toolCallId`: the time spent `running`,
  whether it runs now, and `partial` when the client may have missed
  some of it (first seen already running, or running when the
  connection or the chat's subscription was lost; the time in between
  is not counted). Calls first seen finished get none. The caller owns
  the timings and the clock.
- **Windowed history (AHP-029):** chat subscriptions request the
  newest `defaultChatTurnWindow` (5) turns (`SubscribeView.turns`), and
  the host may return a tail window and a `turnsNextCursor`;
  `loadOlderTurns(chat)` sends `fetchTurns` with it (one at a time per
  chat), `loadAllTurns(chat)` pages until `turnsNextCursor` is cleared,
  and the host prepends each page with `chat/turnsLoaded` before
  answering.
- **Write-ahead dispatch (AHP-022):** `dispatch(channel, action)` sends a
  `dispatchAction` notification with the next `clientSeq` and applies the
  action to the channel's mirror at once. A `ChannelMirror` holds the
  confirmed state plus the pending `(clientSeq, action)` pairs; its visible
  `state` is the confirmed state with the pending actions replayed. The
  host's echo (same `origin.clientId` and `clientSeq`) removes the pending
  action and applies it to the confirmed state; a `rejectionReason` only
  removes it, which rolls the change back. Sending a message is
  `chat/turnStarted`, stopping is `chat/turnCancelled`, approvals are
  `chat/toolCallConfirmed` / `chat/toolCallResultConfirmed`, answers are
  `chat/inputCompleted`, and read/archive are `session/isReadChanged` /
  `session/isArchivedChanged`.
- **Undone actions:** a pending action is rolled back when the host
  rejects it, when no echo arrives within `pendingActionTimeout` (30 s; a
  one-shot timer per action calls the pure `expirePendingAction`), or when
  the client reconnects (`clearAllPendingActions`, after the replay has
  echoed whatever the host accepted; before a snapshot replaces the
  mirrors). Each one is an `ActionFailure` on `AhpClient.failures`, which
  the app shows as a snackbar (`connection_notices.dart`). A late echo
  still applies, since the host's state wins. `dispatch` is refused while
  reconnecting.
- **Protocol versions:** `protocol_version.dart` lists what 1.0.0 added
  over 0.9.0 (`actionsAddedIn100`, `ProtocolFeature`). Under 0.9.0,
  `applyEnvelope` ignores those actions and `dispatch` throws
  `UnsupportedActionError` for them; the app shows an "AHP 0.9.0" chip.
  See the spec's "0.9.0 compatibility" section.
- **Connection problems (web transport):** `connection_problems.dart` is
  pure: `normalizeHostUri` takes `http(s)://` as `ws(s)://`,
  `transportProblem` refuses `ws://` to another machine from an `https`
  page (mixed content), and `describeTransportError` explains handshake
  failures (HTTP 401/403, TLS, refused, and on the web the causes a
  browser hides). `webSocketConnector` throws a `ConnectionProblem` with
  that message, which becomes `HostState.error`.
- **Authentication:** `authenticate(resource, token, expiresIn, scopes)`
  pushes a token (AHP-060), which is how a client resumes a tool call
  waiting on MCP sign-in. `expiresIn` is dropped under 0.9.0.
  `oauth.dart` gets tokens: pure helpers (PKCE, metadata URLs,
  `authorizationUrl`, `authorizationCodeFrom`, `tokenFromResponse`,
  `ResourceToken.remainingSeconds`) plus `OAuthHttp` (RFC 8414 discovery,
  RFC 7591 registration, the token endpoint, refresh) and
  `signInWithBrowser`, which runs the authorization code flow with PKCE
  and the RFC 8707 `resource` through a `RedirectReceiver`
  (`LoopbackRedirectReceiver` on `dart:io`). `auth.dart`'s
  `HostAuthenticator` keeps one client's resources signed in: it answers
  `-32007` (the client's `onAuthRequired` hook, after which `_request`
  retries the command once) and `auth/required` (the client's
  `authRequired` stream), refreshes tokens before they expire, pushes
  held tokens after every (re)connect and saves them in a `TokenStore`.
  An interactive callback asks the user when no refresh is possible.
- **Creating sessions:** `createSession` retries on `-32003`, then waits for
  the session in the catalogue and returns the URI the host lists
  (`resolveSessionResource` matches a host that lists the session as
  `pi:/<id>` to the `ahp-session:/<id>` that was sent). Meanwhile it
  subscribes to the sent URI, so `session/creationFailed` (or a snapshot
  whose `lifecycle` is `failed`) throws `SessionCreationFailedError` at
  once; the pure
  `creationOutcome` (`session_creation.dart`) decides. A second subscriber
  to a channel waits for the first one's snapshot.
- **Composer commands:** `listDirectory` (`resourceList`),
  `resolveSessionConfig` and `sessionConfigCompletions` are plain
  requests; `isMethodNotFound` tells an optional command the host lacks.
- **Reconnect:** when the socket drops after a successful connect, the client
  retries with jittered exponential backoff (±25% around 0.5 s doubling to
  30 s, `jitteredReconnectDelay`) using
  `reconnect`, and falls back to `initialize` when the host answers
  `-32008 NotFound` (pi does this after a host restart). Channels in the
  replay's `missing` list, and mirrored session or chat channels that a
  snapshot result or the `initialize` fallback has no snapshot for
  (`unresumedChannels`; only field-less channels may omit one), are
  unsubscribed, unmirrored and recorded in
  `HostState.missingChannels` (cleared by subscribing again); the session
  view then says the session is gone.
  Opening the socket and each handshake request (`initialize`,
  `reconnect`, `listSessions`) uses an RTT-adaptive `handshakeTimeout`
  (30 s base, scaled up to 60 s via `effectiveHandshakeTimeout`), so an
  attempt the host never answers is abandoned and retried instead of
  leaving the client in "Reconnecting…". A connection generation,
  bumped by `connect` and `close`, stops a loop or socket from an earlier
  connection from replacing the current one. `connect(retry: true)`
  enters the same loop when the first attempt fails with an error
  `isTransientConnectError` says retrying can fix (unreachable, dropped,
  timed out; not a JSON-RPC error, a refused token or TLS), sending
  `initialize` instead of `reconnect` until the host has initialized
  once. `checkConnection({bool fast = false})` ends the backoff wait early,
  or pings a connected host at once; the app calls it on foreground resume,
  when `NetworkChangeMonitor` detects an interface or browser `online`
  change while any host is reconnecting, and with `fast: true` when
  `SystemWakeMonitor` receives macOS `NSWorkspace.didWakeNotification`
  (`dev.shireitou.shireitou/system_wake`). A fast wake probe uses a short
  timeout (`effectiveWakePingTimeout`, ≤ 5 s), runs independently of any
  in-flight pre-sleep ping, and reconnects after a single missed ping.
- **Subscription refcounting (`subscriptions.dart`, `client.dart`):**
  `AhpClient.subscribe` refuses calls when no socket is open (`StateError`),
  rolls back the refcount on failed `subscribe` RPCs (and `openSession`
  releases the session channel if subscribing to its default chat fails),
  and records each subscribed channel's `ChannelKind` so `applyInitializeResult`
  and `applyReconnectResult` mirror snapshots even for channels not yet
  present in mirror maps. `SessionDetailView`, `ChannelSubscriber`, and
  `HostConnection._drainWarmQueue` track active subscriptions so retries on
  reconnect never double-acquire or leak refcounts.
- **Liveness and link health (`link_health.dart`):** while connected the
  client sends `ping` every `pingInterval` (15 s) and tracks an
  exponentially smoothed RTT (`updateSmoothedRtt`, measured with a
  monotonic `Stopwatch` and filtered through `validRttSample` so pings
  straddling sleep cannot poison the estimate) published as
  `HostState.latencyMs` (cleared on `close()`). Ping timeouts
  (`effectivePingTimeout`, 10 s base up to 45 s) and pending-action
  timeouts (`effectivePendingActionTimeout`, 30 s base up to 90 s) scale
  with the smoothed RTT. Every inbound WebSocket frame timestamps
  `_lastInboundAt`; a `ping` timeout is ignored while inbound traffic
  arrived after the ping was sent (`isInboundFresh`), and the client
  requires `pingMaxMisses` (2) consecutive silent timeouts before closing
  the socket, preventing head-of-line traffic on high-RTT links from
  causing self-inflicted reconnect loops. Any JSON-RPC answer, even an
  error, counts as alive (`isLivenessFailure`).
- **Offline caching, queues, and degraded-link behavior (`app/lib/src/`):**
  - `SessionCache` (`session_cache.dart`) is backed on native platforms by
    `FileSessionDiskCache` (`disk_session_cache.dart`, atomic JSON writes
    in the app cache directory, debounced by 1 s and JSON-encoded off the
    UI isolate via `Isolate.run`), hydrating each host's
    last catalogue and cached sessions on startup so the sidebar and
    recently viewed sessions are immediately readable offline.
  - Background pre-warming (`pinnedSessionsToWarm`) filters out archived
    sessions, sorts by `modifiedAt` descending, caps to
    `min(defaultMaxPinnedWarm, cache.capacity)` (10), defers start by 2 s
    with 250 ms pacing, preserves `_warmAttempted` across reconnects, and
    pauses when `isHighLatencyMs(state.latencyMs)` (≥ 500 ms).
  - `ClientQueuedMessagesNotifier` (`client_queued_messages.dart`) persists
    locally queued messages in `PrefsStore`, automatically re-queues user
    messages lost to `ActionFailureKind.connectionLost`, and subscribes to
    unmirrored chats on reconnect before flushing so it inspects live turn
    state rather than assuming idle.
  - `OfflineOutboxNotifier` (`offline_outbox.dart`) persists and replays
    retryable non-message actions (tool approvals, input answers, stop,
    archive, read, rename, working directory, config) while disconnected
    or on `connectionLost`.
  - `SessionDetailView` and `ChannelSubscriber` automatically retry
    `openSession` / `subscribe` when the host transitions back to
    `connected`; `SessionDetailView` renders the cached session with an
    offline banner, suppresses remote `completions` while offline, and
    throttles draft syncs (`draftDelay`) from 800 ms to 3 s on high-latency
    links. The title bar displays a subtle `Slow link · N ms` indicator
    when connected at ≥ 500 ms RTT.
- **URIs are opaque:** the catalogue is keyed by the `resource` the host
  sends. pi publishes a session under the scheme it was created with, so
  one shireitou creates is `ahp-session:/<id>`. Sessions pi did not create,
  and sessions on older hosts, stay `pi:/<id>`.

## packages/ahp_fake_host

A scripted AHP host in Dart for tests, built on `ahp_client`'s generated
types and reducers. It asks for approvals, input, MCP sign-in, streams
terminals, edits files into changesets, spawns subagent chats and runs
background work when a message names the flow, and serves a windowed
long session. See [fake-host.md](fake-host.md).

## packages/ahp_wire_gen

A pure-Dart generator, run by `just codegen`, that reads the vendored JSON
Schemas (`schema/1.0.0/`) and writes the `ahp_client` wire types. It is
split into a pure `analyze` step (schemas to a model of classes, unions and
enums, using the settings in `config.dart`) and a pure `emit` step (model to
Dart source); `bin/generate.dart` does the file I/O. See
[wire-types.md](wire-types.md).

## app

- `lib/src/stepped_animation.dart`: shared 4 Hz stepped activity indicators
  (`SteppedClock`, `SteppedAnimationScope`, `SteppedAnimationBuilder`, 8-spoke
  radial `SteppedSpinner`, pure `steppedRadialSpokeOpacity` and
  `progressiveDotOpacity`). Replacing 60–120 FPS indeterminate
  `CircularProgressIndicator` and vsync `AnimationController` loops in
  `SessionWorkingIcon`, `WorkingIndicatorRow`, running tool call cards, and
  running todo cards with discrete-motion indicators avoids continuous
  full-window Impeller text rasterization on desktop while remaining crisp at
  4 Hz. `SteppedClock` is reference-counted and cancels its timer as soon as no
  listeners are attached; widgets detach whenever `TickerMode` or
  `SteppedAnimationScope` is disabled (`ShireitouApp` ties
  `SteppedAnimationScope` — not `TickerMode`, which Riverpod 3 uses to pause
  `Consumer` rebuilds — to `AppLifecycleState` via `isForeground`) or reduced
  motion is requested.
- `lib/src/host_connection.dart`: `hostConnectionProvider`, a Riverpod
  `Notifier<HostState>` family keyed by host (the URL without its token),
  each owning one `AhpClient`, mirroring its `states` stream (coalescing
  mid-turn streaming deltas via the pure `isCoalescableChatUpdate`
  predicate to 20 Hz with leading and trailing edges while publishing
  lifecycle, tool-call, and catalogue updates immediately), and
  forwarding `openSession`, `dispatch`, the composer commands and
  `startSession` (create with settings, open, send the first prompt with
  the model). Widgets `select` the fields they need, so chat streaming only
  rebuilds the open timeline. Every state it publishes also goes to
  `toolCallTimingsProvider` (the host's `ToolCallTimings`, AHP-032),
  stamped with `clock.now()` (`package:clock`, so tests control time),
  and to `sessionCache` (`lib/src/session_cache.dart`: an in-memory LRU
  cache of opened `SessionState` and `ChatState` snapshots, capacity 64,
  evicted when a session is disposed or reported missing;
  `SessionDetailView` and `ChangesPane` render from it while
  `openSession` subscribes in the background, and `HostConnection` warms
  pinned sessions from `pinnedSessionsProvider` sequentially on
  connection). `HostScope` (an `InheritedWidget`) tells the
  session view and everything under it which host it shows
  (`context.host`); pages and dialogs pushed from there wrap themselves in
  one.
- `lib/src/hosts/`: `saved_hosts.dart` is the pure host list logic
  (`rememberHost`, `forgetHost`, `hostKey` = URL without `tkn`, JSON
  encoding); `host_store.dart` keeps the host list and per-host resource
  tokens together in one `flutter_secure_storage` entry (`hosts_vault`,
  cached in memory and migrating legacy `hosts`, `last_host_url` and
  `tokens:*` entries) behind the `savedHostsProvider` notifier, keeps the
  non-secret `open_hosts` keys in `PrefsStore` (migrating them out of
  secure storage), and reports storage errors (a locked
  keyring) to `hostStorageProblemProvider`, shown by `HostStorageBanner`
  with Retry. `open_hosts.dart` holds the connected hosts
  (`openHostsProvider`), their status and labels (`hostInfosProvider`,
  pure `hostLabels`) and the merged inbox (`allSessionsProvider` of
  `HostSession`s). `OpenHosts` saves the open hosts' keys
  (`HostStore.saveOpenHosts`) and `restore()` (called by `HomeScreen` on
  start) reconnects them, with `retry: true` so a host that is not up yet
  keeps being retried (reconnecting); `HomeScreen` also calls
  `checkConnections()` when the app returns to the foreground. A
  remembered host whose connect fails otherwise stays
  open, failed, with Retry and Remove in its submenu of the sidebar's
  "…" menu (and its error
  under Recent hosts on the connect screen), while a host that never
  connected is dropped again. The connect screen prefills the most recent
  host and lists the rest; "Add host…" in the sidebar's "…" menu pushes it
  again.
- `lib/src/auth/`: sign-in (AHP-060 to AHP-062). `sign_in_dialog.dart`
  is the dialog ("Sign in with browser" when the resource names an
  authorization server, or paste a token), `signInFromUi` for buttons and
  `promptSignIn` for prompts nobody clicked for (`auth/required`,
  `-32007`), shown on `rootNavigatorKey`. `oauth_browser.dart`
  (`oauthBrowserProvider`) opens the system browser with `url_launcher`
  and starts the platform's redirect receiver: a loopback server on
  native platforms, or `web/oauth_callback.html`, which posts the
  redirect on a `BroadcastChannel`, on the web. `HostConnection` creates
  a `HostAuthenticator` per connection with a `HostTokenStore` (tokens
  per host in the `HostStore`'s secure storage).
- `lib/src/editor/`: opening a folder in VS Code (AV-015).
  `editor_target.dart` is pure (the editors, a host's target, the
  Remote - SSH authority and the `vscode://` URL); `editor_store.dart`
  keeps the chosen editor and each host's target in the prefs store and
  holds the launcher tests replace; `open_in_editor.dart` opens a folder
  and holds the settings dialog. See [open-in-editor.md](open-in-editor.md).
- `lib/src/terminal/`: the terminal panel (AV-016). `ssh_command.dart` is
  pure (the SSH host, the `ssh` arguments and environment, the `ssh://`
  link); `pty_process.dart` is the pty interface tests replace (on
  `packages/flutter_pty` through `pty_process_io.dart`, a conditional
  import); `terminal_session.dart` wires an xterm `Terminal` to `ssh` and
  holds the open terminals per host; `terminal_panel.dart` is the panel,
  `TerminalDock` and the actions. See [terminal.md](terminal.md).
- `lib/src/dictation/`: dictation into the composer (AV-047).
  `dictation_text.dart` is pure (the `Transcript`, `DictationAnchor`
  writing it at the caret, `cleanTranscript`, `decodePcm16`), as is
  `live_transcriber.dart` (guesses and finished utterances from a VAD and
  a batch transcriber); `speech_model.dart` names the models (Whisper
  base.en, Parakeet TDT 0.6B v2) and their files, `model_store.dart`
  downloads them, and `speech_model_store.dart` keeps the chosen one
  (`speechModelProvider`), picked in `dictation_model_menu.dart`'s
  submenu. `dictation.dart` is the interface and `dictationProvider`
  (`dictation_io.dart` on native platforms, `dictation_web.dart`, none,
  on the web); `dictation_session.dart` queues microphone audio for the
  engine; `speech_worker.dart` runs sherpa-onnx in an isolate
  (`speechModelConfig` maps a model to its settings);
  `dictation_button.dart` is the button, given to `FollowUpInput`. See
  [dictation.md](dictation.md).
- `lib/src/composer/`: `config_fields.dart` is pure: a model's
  `configSchema` and a session config schema become `ConfigField`s, with
  `configValues`, `modelSelection`, `isPickerField` and
  `mutableSessionFields`. `composer_labels.dart` is pure (AV-096): the
  placeholder (`composerPlaceholder`), the model chip's text
  (`modelChipLabel`), the reasoning option (`isEffortField`) and the
  effort and context chip's text (`effortChipLabel`,
  `contextWindowLabel`). `message_history.dart` is pure (AV-087): the
  chat's sent messages (`sentMessages`), the steps ↑ and ↓ take through
  them (`olderIndex`, `newerIndex`) and the caret's line
  (`caretOnFirstLine`, `caretOnLastLine`).
  `session_detail/message_settings.dart` holds
  the chips (`ComposerChip`, a `MenuAnchor` with a flat, muted label;
  `pickerChip`; `MessageSettingsBar`).
  `config_form.dart` renders them (dropdowns, switches, text, and host
  suggestions for `enumDynamic`), and `directory_browser.dart` is the
  `resourceList` folder picker. `completions.dart` is pure (AV-044): a
  host `CompletionItem` or a session command becomes a
  `ComposerCompletion`, `filterCompletions` filters while typing,
  `applyCompletion` puts the accepted item into the text (moving the
  host's range by what was typed since it answered),
  `acceptedAttachments` picks the attachments to send, and
  `resolveCompletions` is a stream: the local items first (the host's
  cached answer moved to the word by `rebaseCompletions`, else the
  skills; a skill's item carries a skill reference, `_meta.uri`, so pi
  loads it under its `/skill:` name), then the host's answer unless it
  fails or answers nothing.
  `draftCommands` picks the new-session draft's commands: the agent's
  customizations, else a loaded session's of the same agent (same folder
  first). A session that lists no skills yet uses its agent's.
  `completion_cache.dart` is the state: `CompletionCache` (one per
  `HostConnection`) keeps the host's answer for a bare trigger by chat,
  start or later in the message, and the session's command names
  (`completionCacheKey`), at most 64, least recently used dropped first.
  `completion_popup.dart` is the popup: it watches the field's
  controller, asks at once for a new word and debounces typing in it,
  shows each answer of the stream, drops stale answers, anchors itself
  above the caret (`OverlayPortal` and `CompositedTransformFollower`) and
  takes ↑/↓, Enter, Tab and Esc through `handleKey`, which the field's
  key handler calls first.
- `lib/src/desktop/`: native window setup and system tray.
  `window_bounds.dart` is pure (placement encoding, minimum size, whether
  a saved position is on a display); `desktop_window.dart` applies it
  with `window_manager` and saves the placement with
  `shared_preferences`, and sets the window title; `app_menu.dart` is
  the macOS `PlatformMenuBar` (with the Session menu of shortcuts).
  `tray_menu_items.dart` is pure (`buildTrayMenuModel`, active
  conversations at the top, then pinned conversations); `tray_backend.dart`
  (`tray_backend_io.dart` on `tray_manager`, `tray_backend_web.dart` stub)
  and `tray_menu.dart` (`TrayMenu`) keep the desktop tray dropdown synced
  and open clicked conversations via `bringWindowToFront` and
  `openSessionRequestsProvider`. See [desktop.md](desktop.md).
- `lib/src/diagnostics/`: the AV-145 error log. `error_log.dart` formats
  an entry (`errorLogEntry`, pure) and wraps `FlutterError.onError`
  (`logFlutterErrors`) so each distinct error is written once, up to
  `maxLoggedErrors`, after the console's report; `startErrorLog` turns
  it on in debug builds. `error_log_io.dart` keeps the file in the app's
  support folder; `error_log_web.dart` keeps none.
- `lib/src/shortcuts.dart`: the AV-140 commands (`AppCommand`), their keys
  (`activatorFor`: Cmd on Apple platforms, Ctrl elsewhere; plus
  `extraActivatorsFor`, such as Ctrl+\` beside Alt+T for the terminal) and
  labels, and `appCommandsProvider`, a broadcast of commands.
  `AppShortcuts` maps the keys to commands above the navigator (on macOS,
  where the menu sends the main keys, only the extra ones); the sessions screen handles new session, search and
  next/previous, the visible session view handles stop and focus
  composer (the new-session draft focuses its prompt), and its timeline previous and next turn (AV-074), each only
  while its route is on top.
- `lib/src/app.dart`: `MaterialApp` with light and dark themes in the
  user's appearance (`appearanceProvider`: the mode, by default the
  system's, and a dark and a light colour theme, AV-097), titled with
  the attention count (`windowTitle`, AV-120), and applies the persisted
  font scale (`fontScaleProvider`, `font_scale.dart`) via
  `MediaQuery.textScaler` while listening for `increaseFontSize`,
  `decreaseFontSize` and `resetFontSize` commands. Shows the connect screen
  until connected, and restores the hosts that were open.
- `lib/src/theme/`: the colour themes (AV-090, AV-097) and the chrome's
  icons: `app_icons.dart` (`AppIcons`) names the title bar, sidebar,
  session header and composer icons, VS Code's codicons from
  `vscode_codicons`, so the icon set changes in one place. The themes
  are Base24 palettes (`ThemeSpec`, `theme_spec.dart`) generated into
  `generated/themes.g.dart` from `app/themes/manifest.yaml` (see
  [themes.md](themes.md)); `themes.dart` lists them (`themesFor`,
  `themeById`, `defaultTheme`) and derives the app's colours from one
  (`themeColors`, pure and cached). `app_theme.dart` builds the
  `ThemeData` (`buildTheme(theme)`: the theme's colours in the
  `ColorScheme`, no elevation or `surfaceTint`, hairline borders, 6 px
  radii, and on desktop `VisualDensity.compact` and 13 px body text, in
  the platform's system font). `app_colors.dart` is the `AppColors`
  `ThemeExtension` (`AppColors.forTheme`) with the tokens `ColorScheme`
  has no slot for: `sidebarBackground`, `titleBarBackground`,
  `raisedSurface`, `hairline`, `mutedText`, `bubbleFill`,
  `selectedFill`, `hoverFill`, `statusColors` (running, attention,
  done, error, idle), the diff's `diffAddedFill`, `diffRemovedFill` and
  `diffGutterText`, `terminal` (xterm.dart's `TerminalTheme` with the
  theme's ANSI colours, used by the AHP terminal preview) and `syntax`, the code highlighting theme
  (`highlight_themes.dart` maps the theme's colours to highlight.js
  scopes). Widgets read them with `AppColors.of(context)`, which falls
  back to values derived from the `ColorScheme` under a theme without
  the extension; use these instead of hard-coded colours.
  `contrast.dart` has the WCAG contrast ratio and `readable`, which
  moves a theme's colour only as far as AA needs;
  `test/contrast_test.dart` checks every theme (4.5:1 for text, 3:1 for
  status dots). `appearance.dart` holds the user's choice (the
  `AppearanceNotifier`, kept in `PrefsStore` under `theme_mode`,
  `dark_theme` and `light_theme`; `withTheme` is pure) and the
  "Appearance" submenu of the sidebar's "…" menu, with a `ThemeSwatch`
  per theme.
- `lib/src/screens/`: the connect screen and the sessions screen. The
  sessions screen picks a layout tier with `layoutTierFor(width)`:
  compact (< 700 dp) pushes the session onto a page of its own whose
  only bar is the session header with a back button
  (`SessionDetailView.showBackButton`), medium shows the title bar over
  list plus detail, wide (≥ 1200 dp) adds a review pane. The sidebar and
  the review pane resize by dragging their edge (AV-005):
  `pane_resize_handle.dart` is the strip over the divider,
  `clampedPaneWidth` in `layout.dart` keeps the sidebar within 240–600 px
  and the room left, `clampedReviewPaneWidth` keeps the review pane at
  least 240 px with no fixed maximum, leaving the conversation
  `minConversationWidth` (200 px), and `StoredWidth` in `prefs.dart` keeps
  `sidebarWidthProvider` (`session_list/sidebar_store.dart`) and
  `reviewPaneWidthProvider` (`review/review_pane_store.dart`).
- `lib/src/title_bar/`: the title bar (AV-091). `title_bar.dart` is the
  `TitleBar` widget (callbacks only, no state): back and forward, the
  `appName` label, and a centred search box for the workspace or hosts
  title; `workspaceTitle` ("folder [repo]", built with `workspaceLabel`)
  and `sidebarCollapsedProvider`
  (a `StoredFlag` from `prefs.dart` under `sidebar_hidden`, as
  `reviewPaneOpenProvider` is);
  `session_history.dart` is the back and forward history as pure
  functions over a list of `SessionRef`s and an index. The sessions
  screen keeps the history and passes the bar its actions, including the
  review pane's `ReviewPaneToggle`.
- `lib/src/session_list/`: pure, tested view logic:
  `groupHostSessions` (one folder per host and working directory, with
  repository and branch from `project` and `_meta.git`, AV-025),
  `badgesFor` / `needsAttention` (AV-021), `filterSessions` (Active,
  Needs attention, Done, Archived, All; AV-022), `attentionCount` and
  `windowTitle` (AV-120), `session_query.dart` (`SessionSort` and
  `compareSessions`, AV-026; `parseSessionQuery` and `matchesQuery` for
  title words and `agent:`, `status:`, `repo:`, `host:` qualifiers,
  AV-027), `pinned_sessions.dart` (`withPinned`, the pin set's JSON, and
  `splitPinned`, which takes the shown pinned sessions out in pin order,
  AV-028), and `formatRelativeTime`. `pinned_store.dart` keeps the pinned
  sessions (by host and session) on this device with `PrefsStore`;
  `pinnedSessionsKey` is their key and `mergePinned` unions two saved
  pin lists (used by `desktop/sandbox_prefs.dart`, which on macOS brings
  the settings kept while the app was sandboxed into the unsandboxed
  `UserDefaults` once, before the app starts).
  `session_tree.dart` builds the sidebar's sections (AV-092; hosts are
  not a level): `chatSessions` picks the sessions with no folder,
  `sessionPlace` and `hostLabelsOf` label rows with their workspace
  ("folder [project]", `workspaceLabel` in `folder_grouping.dart`) and
  host, `sidebarRows` flattens the "Pinned" and "Chats" sections and the
  folders into section, folder and session rows while skipping collapsed
  ones, and `revealSession` expands the one holding an opened session.
  `status_badges.dart` derives a row's one status dot from the bitset
  (`dotBadgeFor`) and holds the dot palette (`statusDotColor`);
  `session_status_indicator.dart` shows that dot or a working spinner
  (`SessionStatusLeading`, `isSessionWorking`), with a hover tooltip
  (`workingStatusTooltip`, `workingStatusTooltipForSession`) listing
  foreground activity (running tools, thinking, responding) and
  background work (shells, subagents, or summary counts).
  `folder_order.dart` orders folders by the user's order
  (`orderFolders`) and moves one (`movedFolder`) across hosts;
  `pinned_folders.dart` (`withPinnedFolder`, `withPinnedFolders`) keeps
  pinned folders visible even when they have no active sessions;
  `sidebar_store.dart` keeps that order, the pinned folders, and the
  collapsed sections on this device with `PrefsStore`. `session_list_view.dart` renders the
  rows lazily (56 px two-line rows on medium and wide layouts,
  touch-sized ones on compact layouts): section headers with an
  attention dot, folder headers that drag onto other folder headers to
  reorder them (and move up or down from a menu and screen reader
  actions) with a "+" on hover, and session rows (AV-093) with a status
  dot, pin and "Mark as done" on hover, a hover card, and a menu
  (right-click, long-press, and screen reader actions) to rename (a
  dialog, AV-073), archive, mark read or unread, pin or unpin and select;
  rows swipe left to archive or unarchive and show checkboxes while
  selecting (AV-024, AV-028, AV-029). The sessions screen adds the
  sidebar header ("New", the filter and sort menu with the attention
  count, the search icon and field, and the "…" menu with Select, Add
  host…, Disconnect and a submenu per host) and the bulk action bar.
- `lib/src/session_detail/`: the session view. `timeline_items.dart` and
  `chat_commands.dart` are pure: `timelineItems(ChatState)` flattens turns
  into rows, and the command builders return the chat actions to dispatch.
  `session_detail_view.dart` holds the header (the title, which
  `editable_title.dart` turns into a text field when clicked or on
  "Rename…", AV-073; a failed-turn icon and MCP server alerts beside
  it; and a "…" menu with the `sessionDetailLines`, a "Details" popover
  with the status, background work, canvases, links and the parallel
  run, and the actions, AV-094), the chat switcher, the "Waiting for
  you" panel, the reversed timeline that follows new output (AV-066;
  `scaledTimelineMaxWidth` widens that column with the font size), the
  queued messages and the composer's box (`FollowUpInput`, AV-096,
  which syncs the chat's draft and turns its round send button,
  `ComposerActionButton` in `composer/composer_action_button.dart`,
  into stop while the agent works),
  with the review pane beside it (wide) or as a tab. On wide layouts a
  `ReviewPaneToggle` right of the header (or Cmd/Ctrl+Alt+B) opens and
  closes the `CollapsibleReviewPane`; whether it is open is
  `reviewPaneOpenProvider` (`review/review_pane_store.dart`), kept with
  `PrefsStore` and closed by default (AV-003). Clicking a file path in
  a reply opens the pane on that file (AV-106, `lib/src/files/`).
  `timeline_items.dart` memoizes each finished turn's rows and the rows
  of a whole `turns` list (the reducer keeps both objects while a turn
  streams), so a delta only rebuilds the active turn's rows;
  `TimelineRows` indexes them without copying and finds rows by key for
  the keyed, lazily built list. It also groups consecutive calls of one
  tool (AV-064), and `turnPartItems` folds each turn's steps (reasoning,
  tool calls that do not wait on the user and are not todo lists or
  subagents, and the replies between them; `isStep`) into one
  `StepsItem` at the first step, so the turn reads as the user's
  message, "Completed N steps in T" (`stepsSummary`, from
  `Turn.duration`) and the reply (AV-095). Calls that need approval,
  input or sign-in, input requests and errors stay rows of their own
  after the steps row, so they are never hidden. The exception is an
  error the turn was resumed past (`isResumedError`: `chat/turnResume`
  keeps it in the reopened turn, which runs again or has later parts):
  it folds in as a step where it happened, marked `resumed` so it offers
  no Retry (AV-067). It adds a "load older
  turns" row while the host holds turns back (AV-068), and while the
  chat works (`isChatWorking`: the `InProgress` bit or an active turn,
  not `InputNeeded`; AV-072) the active turn's `StepsItem` carries the
  working indicator ("Working… N steps"), or, when the turn has no
  steps yet, a `WorkingItem` ends the list. Being the last row of the
  reversed list, that row sits at scroll offset 0, so it stays in view
  whenever the user is at the bottom. Which steps rows are expanded is
  kept in the timeline's state, by row key, because the lazy list
  disposes rows scrolled out of view.
  The timeline is a `SuperListView` (`super_sliver_list`): its
  `ListController` keeps every row's measured or estimated extent, so it
  can jump to rows that were never built, and reports the visible range
  after each layout. `turn_markers.dart` is pure: `turnMarkers` lists one
  marker per user turn (row, first line, done/cancelled/error/running),
  `currentTurn` and `steppedTurn` pick the turn in view and the one a
  step away from the oldest row on screen, and `turnRailLayout` spaces
  the dots. `turn_rail.dart` draws the 16 px `TurnRail`, always shown,
  on the list's left side, clear of the scrollbar (AV-074), with a
  "Load all turns" button above the dots while `turnsNextCursor` is set;
  the timeline jumps to a marker's row with alignment 1 (the
  top of the reversed list), and pages older turns in first when the
  user steps back past the oldest loaded one.
  `approval_bar.dart` is the bar under a waiting tool call: Approve/Deny
  or the host's options in groups, the risk assessment, "Edit input" for
  `editable` calls and "Use result"/"Discard result" for results that
  need confirmation. Input request forms sync drafts
  (`chat/inputAnswerChanged`) and take other clients' drafts.
  `tool_call_timing.dart` holds `ToolCallTimingScope`, which the session
  view puts around the timeline with the open chat's timings, and
  `ClockBuilder`, which rebuilds every second while a call runs; tool
  call cards and groups end their subtitle with `toolCallTimingLabel` or
  `toolCallGroupTimingLabel` (`timeline_items.dart`, pure: "12s" while
  running, "~3s" or "<1s" once done, "≥3s" for a lower bound; AV-077).
  `tool_previews.dart` renders tool call previews: live terminals,
  mini-diffs and subagent cards. `diff_lines.dart` (pure, with
  `diffutil_dart`) and `diff_view.dart` show diffs, unified or side by
  side, with collapsible unchanged lines; `code_highlight.dart`
  highlights code with `re_highlight` and renders markdown code blocks
  with a copy button (`copy_button.dart`, which shows a check and
  "Copied" for 1.2 s); `turn_markdown.dart` (pure) turns a finished
  turn's reply, without its tool calls, into the markdown its footer's "Copy as markdown" button copies
  (AV-071), and "Copy as HTML" copies it rendered as HTML (AV-076); a
  completed turn's footer also forks the chat ("Fork from here", AV-144)
  when the agent can, and `SessionDetailView` opens the fork once the
  session lists it; `link_menu.dart` shows a link's URL in a dialog that
  copies or opens it when the link is right-clicked, for markdown links
  (`LinkSecondaryTap`) and link chips and buttons (`LinkContextMenu`)
  (AV-075); `math_syntax.dart` (pure) adds the markdown block and inline
  syntaxes that find TeX math (`$$…$$`, `\[…\]`, `\(…\)`, `$…$`) and
  `math_view.dart`'s `MathBuilder` typesets it with `flutter_math_fork`,
  inline math as a `WidgetSpan` so `flutter_markdown_plus` merges it into
  the paragraph's text; each equation sits in a `_MeasuredMath` proxy
  that answers intrinsic and dry layout queries (a table's column widths)
  from its last layout, since `flutter_math_fork`'s render objects
  cannot (AV-078); `terminal_text.dart` turns terminal output into
  plain text. `chat_switcher.dart`, `pending_messages.dart` and
  `session_info.dart` are the chat switcher (AV-069; primary interactive
  chats as chips, interactive forks grouped into a `Forks` dropdown sorted
  with active and most recently updated forks first, and read-only
  delegate/sub-agent chats grouped into a `Sub-agents` dropdown), the
  queued messages
  panel (AV-081; clicking a message opens an inline editor, saved with
  the pure `savePendingEditAction`; "Send now" on a queued message
  dispatches the pure `sendQueuedNowActions`, which stops the running turn
  and starts the message, and "Steer" dispatches `steerQueuedActions` to
  promote it to the steering message; ↑ in the empty composer opens the
  newest message through `editNewestRequests`, AV-087) and the session
  details page. `client_queued_messages.dart` holds messages sent while
  the host is disconnected (`clientQueuedMessagesProvider` per host,
  using pure list helpers), which `PendingMessagesPanel` shows with a
  local `cloud_off` icon and "Queued locally · Waiting to connect" label
  (editable, removable, and reorderable) and flushes in order as soon as
  the host connects. `inline_message_editor.dart` is the inline editor shared
  by queued messages and the latest user message, whose edit button
  (AV-088) restarts from it with the pure `editableTurnId` and
  `restartActions` (`chat/truncated`, then `chat/turnStarted`) in
  `chat_commands.dart`. The session details page lists working
  directories, canvases, customizations, server tools and active clients.
  The pi session ID and each directory path sit in a `CopyableField`
  (`copy_button.dart`): a one-line read-only field with a copy button on
  the right.
  `session_inputs.dart` is pure: `sessionPrompts` picks the session's `inputNeeded` entries the
  open chat does not already show (requests from other chats, or not yet
  mirrored), and `mcpServerAlerts` the MCP servers that need sign-in or
  failed. `session_status_widgets.dart` renders them; answers go to the
  request's own chat even when it is not subscribed. The view hides an
  answered entry until the host removes it (`unansweredPrompts`), and
  shows it again when the answer is rejected (`answerUndoneBy`) or the
  host does not remove it within 30 s. `toolClientExecution` entries are
  never prompts: other clients' ones show as "N tools running on another
  client", and one delegated to this app (which provides no tools) is
  turned down with a failed `chat/toolCallComplete`
  (`declineClientExecutionAction`).
  `timeline_parts.dart` renders the user's messages as right-aligned
  bubbles with `Turn.startedAt` formatted in the device's local date and
  time conventions below them, markdown (`flutter_markdown_plus`, styled by `markdownStyle`:
  body text with a 1.6 line height and tables with bordered, padded
  cells), the `StepsRow` steps line, the round `JumpToLatestButton`,
  collapsed reasoning, tool call cards with
  Approve/Deny (and Sign in / Cancel for `auth-required` calls, with a
  token dialog), input request forms, errors, grouped tool calls and the
  working indicator (pulsing dots, a static "…" when
  `MediaQuery.disableAnimationsOf` asks for reduced motion);
  Markdown code blocks go through `code_highlight.dart`. Both the timeline
  and run comparison use `MarkdownText`. Its `ReplyFenceSyntax` keeps
  unterminated fences as code while a reply streams. For a closed
  `mermaid` fence, `CodeBlock` paints a themed `MermaidDiagram` locally
  inside the same horizontal scroller. The source view and the error
  fallback use the same text, and the copy button always reads the source
  (AV-148).
  `timeline_selection.dart` fixes copying a selection in the timeline:
  `LineSelection` (around each row) starts a new line between selected
  widgets on different lines, as Flutter joins them with nothing, and
  `ScrollSelection` (around the code, tool output, terminal and diff
  scroll views) places a drag edge above or below a scroll view by its
  row alone, as Flutter treats any point left of a nested scroll view as
  before it. Code block labels and diff line numbers and markers are
  kept out with `SelectionContainer.disabled`. `JoinedLines` joins the
  rows inside a diff's scroll view line by line too, and the full diff
  page (`FileDiffPage`) has its own `RichSelectionArea`.
  `HorizontalScrollPassthrough` (used for code blocks, diffs and display
  math) forwards mostly-vertical `PointerScrollEvent`s to the outer
  timeline `Scrollable` when the inner horizontal scroll view would
  otherwise consume a diagonal trackpad/wheel event.
  `RichSelectionArea` (the timeline's `SelectionArea`) makes copying a
  rich copy (AV-076): it overrides the copy shortcut (only while the
  selection itself is focused, so text fields keep theirs) and the
  context menu's "Copy", collects the selected pieces from every
  `LineSelection` row, and turns each selected paragraph's spans into
  HTML with `lib/src/clipboard/span_html.dart` (pure: links, bold,
  italic, code; a markdown link's URL comes from `linkHref` in
  `link_menu.dart`), other pieces (code) into `<pre>` blocks.
- `lib/src/clipboard/rich_clipboard.dart` puts HTML and plain text on
  the clipboard together and reads HTML back: `setHtml` and `getHtml` on
  `dev.shireitou.shireitou/clipboard`, handled by the macOS and iOS runners
  (`NSPasteboard`, `UIPasteboard`), Android (`ClipData.newHtmlText`),
  Linux (a GTK clipboard with a `text/html` target) and Windows
  (`CF_UNICODETEXT` plus "HTML Format", whose header
  `windowsClipboardHtml` and `cleanWindowsClipboardHtml` handle in Dart),
  and `navigator.clipboard` on the web (`rich_clipboard_web.dart`).
- `lib/src/clipboard/html_to_markdown.dart` (pure) converts rich text HTML
  (such as that copied from Google Docs, web pages, or rich text editors)
  into clean Markdown: lists and bullets (both DOM-nested lists and Google
  Docs flat lists with `aria-level` and `lst-kix_` class indentation, stripping
  redundant bullet symbols), Google Docs wrapper styles (`docs-internal-guid`
  with normal font weight), headings, bold, italic, strikethrough, inline code,
  code blocks with language in `<pre>`, tables, blockquotes, links (unwrapping
  Google redirection URLs), and task checkboxes (`- [ ]`, `- [x]`).
- `lib/src/clipboard/rich_paste.dart` handles pasting into text controllers
  (`FollowUpInput` and `InlineMessageEditor`): Cmd/Ctrl+V and the context
  menu "Paste" convert rich text HTML to Markdown, while Shift+Cmd/Ctrl+V
  pastes plain text without conversion.
- `lib/src/session_detail/todo_list.dart` (pure) recognizes todo tools
  (`TodoWrite`, `update_todo`, `manage_todo_list`, `update_plan`) and
  parses their input into a `TodoList`; `latestTodoList` finds the
  newest one (finished turns searched once per `turns` list).
  `todo_widgets.dart` renders a todo call as a checklist card and the
  open list as a panel above the follow-up box (AV-070).
  `source_links.dart` (pure) reads the pull request
  (`copilot.githubReferences`, `headBranch`) and branch (`git`) from
  `_meta`, shown as items of the session header's "…" menu and chips in its "Details" popover (AV-094, AV-105). The input form lists
  described single-select options and sends free-form text
  (`allowFreeformInput`) with the choice, for plan reviews (AV-046).
- `lib/src/runs/`: parallel runs (AV-045). `run_groups.dart` is pure
  (`RunGroup` of `RunMember`s and a winner, `withGroup`, `withWinner`,
  `groupOf`, `labelsOfRuns`, JSON, `lastReplyOf`, `runOutcome` for the
  started and failed runs); `run_group_store.dart`
  keeps the groups with `PrefsStore`; `runs_editor.dart` is the
  composer's "Add a run" section; `compare_screen.dart` shows the runs
  side by side (subscribing to each run's default chat), picks a winner
  and archives the others.
- `lib/src/notifications/`: local notifications and the chime (AV-121).
  `attention_events.dart` is pure (`attentionEvents` from two session
  lists, `NotificationSettings`, `shouldNotify`, `isForeground`,
  payloads); `os_notifier.dart` is the `OsNotifier` interface
  (`requestPermission`, `show`); `notifications.dart` has the
  `LocalNotifier` (on `flutter_local_notifications`, desktop and
  mobile), picks `browser_notifier_web.dart` (the browser's Notification
  API) on the web through a conditional import, and has the permission
  and settings stores, the
  `visibleSessionProvider` the sessions screen keeps current,
  `openSessionRequestsProvider` (sessions to open, from clicks and the
  run comparison) and `AttentionNotifications`, which the app wraps
  around everything to ask for permission at start and watch the merged
  session list. `notification_menu.dart` is the bell menu, with "Allow
  notifications…" while permission is refused.
- `lib/src/prefs.dart`: `PrefsStore`, small non-secret settings in
  `shared_preferences` (memory in tests), with `StoredFlag` for on/off
  settings and `StoredWidth` for pane widths.
- `lib/src/agent_names.dart` (pure): `agentDisplayName` names an agent by
  the host's `AgentInfo.displayName` ("Pi"), else its provider id; the
  hover card and the composer's placeholder use it.
- `lib/src/review/`: the "Files changed" pane (AV-100 to AV-103),
  the wide layout's collapsible pane and its toggle, and
  `review_pane_store.dart` (whether the pane is open, AV-003, and its
  width, AV-005).
  `review_logic.dart` is pure (which changesets to offer, the URI for the
  chosen turn, counts); `changes_pane.dart` lists files with their change
  kind, counts and "reviewed" boxes and runs host operations.
- `lib/src/files/`: file paths in replies and the file viewer (AV-106).
  `file_paths.dart` (pure) recognises paths (`src/a.dart:12`,
  `README.md`, `#L3-L5`), reads link targets (relative paths, `file:`
  URIs) and resolves them against the session's working directory to a
  `file:` URI. `file_link_syntax.dart` adds markdown inline syntaxes that
  link code spans and bare paths (with a `shireitou-file:` target, so a
  rich copy keeps them as text), and `file_path_text.dart` links the
  paths in plain text such as tool-call titles. `open_file_store.dart`
  holds the file open per session (`openFileProvider`) and the
  `FileLinkScope` through which the session view hands links its
  `_openFile`; without a scope, paths stay text. `ssh_file_read.dart`
  has `fileTextProvider`, which reads a `file:` URI over the system
  `ssh` to the host the terminal panel uses (`cat` in batch mode, the
  process started by `ssh_file_read_io.dart`; desktop apps), falling
  back to `resourceRead` on the web and mobile, for hosts with no SSH
  host, and when `ssh` fails. `file_viewer.dart`
  reads the file with `fileTextProvider` and shows it with line
  numbers and highlighting, scrolled to and marking the reply's lines:
  in the review pane instead of "Files changed" on wide layouts (closing
  it goes back), else on a page of its own.
- `lib/src/session_title.dart` (pure): `renameAction` builds the
  `session/titleChanged` action for a typed title (null when it is empty
  or unchanged), `sessionTitleOf` picks the title to show (the session
  channel's, which carries a pending rename, then the catalogue's), and
  `withMirroredTitle` gives an open session's row that title, so
  `allSessionsProvider` shows a rename in the list before the host
  updates its catalogue (AV-073).
- `lib/src/channels.dart`: `ChannelSubscriber`, which keeps a channel
  subscribed while a widget is mounted, and `resourceTextProvider`, which
  reads `ContentRef` text with `resourceRead`.
- `lib/src/composer/new_session_view.dart`: the new-session draft
  (AV-040), shown in the session pane (or as the session page on compact
  layouts) and laid out like an open session: a "New session" header, an
  empty timeline with a hint, the agent's non-dropdown settings (such as
  `branch`) and the parallel runs editor, then a row of host and agent chips and
  the working directory field (with "Browse…" and recent folders) above
  the composer's box (`FollowUpInput` with its own `controller`), whose
  chips pick the model, its options and the choice settings (such as
  `mode`). Sending starts the session (or runs) and hands the draft, the
  first message and the start's future (`StartOutcome`) to `onStarting`
  at once; the start uses no widget state, so it outlives the view. The
  sessions screen turns the draft into a `StartingSession`: a row atop
  the sidebar (the prompt's `startingTitle`, a spinner, "Initializing…")
  and, in the pane, `StartingSessionView` (that title as the header, and
  `StartingTimeline`: the prompt's `UserMessageBubble` and a
  `WorkingIndicatorRow` reading "Initializing…"), so the session is
  listed and shown the moment Enter is pressed, before the host has
  created it (pi takes seconds). When the start ends, the row goes; the
  first session opens in place if the starting one is still shown, and
  a failure reopens the draft with its prompt and the error (or, when
  the user has moved on, keeps the prompt in the draft and says so in a
  snackbar). `new_session_draft.dart` is pure: `NewSessionTarget` (the
  host and folder "New session" preselected), `NewSessionDraft` (what
  was picked and typed), `withDraft`, `initialDirectoryText`,
  `StartingSession`, `StartOutcome` and `startingTitle`; the sessions
  screen keeps the drafts and starting sessions in memory and lists the
  open draft atop the sidebar.
  In a session, `message_settings.dart` is the bar above the follow-up
  box that picks the next message's model and options and changes
  `sessionMutable` settings; its `compactPicker` is the dropdown both
  use.
