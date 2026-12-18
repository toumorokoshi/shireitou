/// The main screen: session list plus detail, laid out per tier (AV-003),
/// over every connected host (AV-012).
library;

import 'dart:async';

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../composer/directory_browser.dart';
import '../composer/new_session_draft.dart';
import '../composer/new_session_view.dart';
import '../connection_notices.dart';
import '../desktop/desktop_window.dart';
import '../dictation/dictation_model_menu.dart';
import '../host_connection.dart';
import '../hosts/open_hosts.dart';
import '../hosts/saved_hosts.dart';
import '../layout.dart';
import '../offline_outbox.dart';
import '../session_detail/editable_title.dart';
import '../session_detail/session_detail_view.dart';
import '../session_list/folder_grouping.dart';
import '../session_list/pinned_folders.dart';
import '../session_list/pinned_sessions.dart';
import '../session_list/pinned_store.dart';
import '../session_list/session_filter.dart';
import '../session_list/session_list_view.dart';
import '../session_list/session_query.dart';
import '../session_list/session_status_indicator.dart';
import '../session_list/session_tree.dart';
import '../session_list/sidebar_store.dart';
import '../session_list/folder_order.dart';
import '../session_title.dart';
import '../shortcuts.dart';
import '../editor/editor_store.dart';
import '../editor/editor_target.dart';
import '../editor/open_in_editor.dart';
import '../notifications/notification_menu.dart';
import '../notifications/notifications.dart';
import '../runs/compare_screen.dart';
import '../runs/run_group_store.dart';
import '../runs/run_groups.dart';
import '../review/changes_pane.dart';
import '../review/review_pane_store.dart';
import '../title_bar/session_history.dart';
import '../theme/app_colors.dart';
import '../theme/appearance.dart';
import '../title_bar/title_bar.dart';
import '../pane_resize_handle.dart';
import 'connect_screen.dart';
import 'host_storage_banner.dart';
import '../theme/app_icons.dart';

/// Full-screen session browser for the connected hosts: the sidebar
/// header (AV-092) with filters, search and sort (AV-022, AV-026,
/// AV-027) and the hosts' menu, row actions and multi-select (AV-024,
/// AV-029), and the list's keyboard shortcuts (AV-140).
class SessionsScreen extends ConsumerStatefulWidget {
  /// Creates the sessions screen.
  const SessionsScreen({super.key});

  @override
  ConsumerState<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends ConsumerState<SessionsScreen> {
  SessionRef? _selected;
  SessionFilter _filter = SessionFilter.active;
  SessionSort _sort = SessionSort.recent;
  LayoutTier _tier = LayoutTier.medium;
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'session search');

  /// Whether the search field is shown (the header's search icon or
  /// Cmd/Ctrl+K); it also shows while it holds a query.
  bool _searchOpen = false;

  /// The sessions opened, for the title bar's back and forward (AV-091).
  SessionHistory _history = emptySessionHistory;

  /// The sessions picked for a bulk action; null when not selecting.
  Set<SessionRef>? _selection;

  /// The host the list is narrowed to; null shows every host.
  String? _hostFilter;

  /// The shown folders, to reveal a selected session's folder.
  List<FolderGroup> _groups = const [];

  /// The shown pinned sessions, to reveal a selected pinned session.
  List<SessionRef> _pinned = const [];

  /// The shown sessions of the "Chats" section, to reveal one.
  List<SessionRef> _chats = const [];

  /// The shown sessions in list order, for next/previous (AV-140).
  List<SessionRef> _order = const [];

  /// The session (or new-session) page pushed on compact layouts, while
  /// open.
  Route<void>? _detailRoute;

  /// The new session being drafted (AV-040), shown in the session pane
  /// while [_selected] is null and listed atop the sidebar until it
  /// starts or is discarded.
  NewSessionTarget? _draft;

  /// What was typed in drafts, by where they were opened; kept in memory.
  var _drafts = <NewSessionTarget, NewSessionDraft>{};

  /// Why the open draft's last start failed, shown in it.
  String? _draftError;

  /// Counts [_openDraft] calls, so each opening builds the draft afresh
  /// from [_drafts] and [_draftError].
  var _draftOpenings = 0;

  /// Sessions sent but not yet created by their host, listed atop the
  /// sidebar, oldest first.
  var _starting = <StartingSession>[];
  var _nextStartId = 0;

  /// The [StartingSession.id] shown in the session pane while
  /// [_selected] is null; it wins over [_draft].
  int? _shownStart;

  StreamSubscription<AppCommand>? _commands;

  /// Sessions to open from notifications and the run comparison.
  StreamSubscription<SessionRef>? _openRequests;

  /// Actions dispatched from the list, by host, whose failures this
  /// screen reports, and the subscriptions to each host's failures.
  final _dispatched = <String, Set<int>>{};
  final _failureSubscriptions = <String, StreamSubscription<ActionFailure>>{};

  @override
  void initState() {
    super.initState();
    _commands = ref.read(appCommandsProvider).stream.listen(_onCommand);
    _openRequests = ref
        .read(openSessionRequestsProvider)
        .stream
        .listen(_openRequested);
  }

  /// Shows [session] (a clicked notification or "Open" in the run
  /// comparison), clearing a host filter that would hide it.
  void _openRequested(SessionRef session) {
    if (!mounted) return;
    if (_hostFilter != null && _hostFilter != session.host) {
      setState(() => _hostFilter = null);
    }
    _select(session);
  }

  /// Tells the notifications which session is on screen.
  void _syncVisible() {
    final visible =
        _tier == LayoutTier.compact && !(_detailRoute?.isActive ?? false)
        ? null
        : _selected;
    final notifier = ref.read(visibleSessionProvider.notifier);
    if (ref.read(visibleSessionProvider) != visible) notifier.show(visible);
  }

  Future<void> _compare(SessionRef session) async {
    final group = groupOf(ref.read(runGroupsProvider), session);
    if (group == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CompareRunsScreen(groupId: group.id),
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_commands?.cancel());
    unawaited(_openRequests?.cancel());
    for (final subscription in _failureSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  /// A session's page on compact layouts: the session header, with a
  /// back button, is its only bar.
  Widget _detailPage(SessionRef session) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: HostScope(
        host: session.host,
        child: SessionDetailView(
          key: ValueKey(session),
          session: session.session,
          showBackButton: true,
          onSessionDetached: (detached) =>
              _select((host: session.host, session: detached)),
        ),
      ),
    ),
  );

  Widget _draftView(NewSessionTarget target) => NewSessionView(
    key: ValueKey((target, _draftOpenings)),
    target: target,
    draft: _drafts[target],
    error: _draftError,
    onDraftChanged: (draft) => _drafts = withDraft(_drafts, target, draft),
    onStarting: (draft, message, outcome) =>
        _onStarting(target, draft, message, outcome),
  );

  /// Turns the draft for [target] into a [StartingSession] at once: it is
  /// listed and shown until [outcome] opens the session or puts the draft
  /// back.
  void _onStarting(
    NewSessionTarget target,
    NewSessionDraft draft,
    Message message,
    Future<StartOutcome> outcome,
  ) {
    final start = (
      id: _nextStartId++,
      target: target,
      draft: draft,
      message: message,
    );
    _discardDraft(target, closePage: false);
    setState(() => _starting = [..._starting, start]);
    _openStarting(start);
    unawaited(
      outcome
          .catchError(
            (Object error) =>
                (started: const <SessionRef>[], failures: ['$error']),
          )
          .then((result) => _onStarted(start, result)),
    );
  }

  /// The [StartingSession] the pane shows, if any.
  StartingSession? get _shownStarting =>
      _starting.where((s) => s.id == _shownStart).firstOrNull;

  /// Whether the session pane (or the compact layout's page) is on
  /// screen.
  bool get _paneVisible =>
      _tier != LayoutTier.compact || (_detailRoute?.isActive ?? false);

  /// Ends [start]: opens the first started session if [start] is still
  /// shown, else leaves the user where they are; when nothing started,
  /// puts the draft back with the error.
  void _onStarted(StartingSession start, StartOutcome outcome) {
    if (!mounted) return;
    final shown = _shownStart == start.id && _selected == null && _paneVisible;
    setState(() {
      _starting = [
        for (final s in _starting)
          if (s.id != start.id) s,
      ];
      if (_shownStart == start.id) _shownStart = null;
    });
    final (:started, :failures) = outcome;
    if (started.isEmpty) {
      final error = failures.join('\n');
      _drafts = withDraft(_drafts, start.target, start.draft);
      if (shown) {
        _openDraft(start.target, error: error);
      } else {
        _showMessage('$error\nThe prompt is kept in "New session".');
      }
      return;
    }
    if (failures.isNotEmpty) {
      _showMessage(
        '${started.length} of ${started.length + failures.length} runs '
        'started. ${failures.join('; ')}',
      );
    }
    if (shown) _select(started.first);
  }

  /// Shows [start] in the session pane, or as a page on compact layouts.
  void _openStarting(StartingSession start) {
    setState(() {
      _shownStart = start.id;
      _selected = null;
    });
    _showPage(
      (_) => Scaffold(
        appBar: AppBar(),
        body: StartingSessionView(message: start.message),
      ),
    );
  }

  /// Opens [session]; [record] adds it to the back and forward history
  /// (false when going back or forward).
  void _select(SessionRef session, {bool record = true}) {
    setState(() {
      _selected = session;
      _shownStart = null;
      if (record) _history = visitedSession(_history, session);
    });
    final groups = _groups;
    final pinned = _pinned;
    final chats = _chats;
    unawaited(
      ref
          .read(collapsedNodesProvider.notifier)
          .change(
            (ids) => revealSession(
              {...ids},
              groups,
              session,
              pinned: pinned,
              chats: chats,
            ),
          ),
    );
    _showPage((_) => _detailPage(session));
  }

  /// Opens the session [delta] entries away in the history (AV-091).
  void _goInHistory(int delta) {
    _history = steppedHistory(_history, delta);
    if (currentSession(_history) case final session?) {
      _select(session, record: false);
    }
  }

  /// Expands the sidebar if it is collapsed, then focuses and selects the
  /// search field (AV-027).
  Future<void> _focusSearch() async {
    if (ref.read(sidebarCollapsedProvider)) {
      await ref.read(sidebarCollapsedProvider.notifier).set(false);
    }
    if (!mounted) return;
    // The search field is built in the next frame when it was hidden.
    setState(() => _searchOpen = true);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    _searchFocus.requestFocus();
    _search.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _search.text.length,
    );
  }

  /// Clears and hides the search field.
  void _closeSearch() => setState(() {
    _search.clear();
    _searchOpen = false;
  });

  /// Shows the draft for [target] in the session pane, or as a page on
  /// compact layouts, with why its last start failed ([error]).
  void _openDraft(NewSessionTarget target, {String? error}) {
    setState(() {
      _draft = target;
      _draftError = error;
      _draftOpenings++;
      _selected = null;
      _shownStart = null;
    });
    _showPage((_) => Scaffold(appBar: AppBar(), body: _draftView(target)));
  }

  /// Forgets the draft for [target]; pops its page on compact layouts
  /// when [closePage].
  void _discardDraft(NewSessionTarget target, {bool closePage = true}) {
    _drafts = {
      for (final MapEntry(:key, :value) in _drafts.entries)
        if (key != target) key: value,
    };
    if (_draft != target) return;
    setState(() => _draft = null);
    if (closePage && (_detailRoute?.isCurrent ?? false)) {
      Navigator.of(context).pop();
    }
  }

  /// Pushes [page] on compact layouts, replacing the open session or
  /// draft page; the other layouts show it in the pane.
  void _showPage(WidgetBuilder page) {
    if (_tier != LayoutTier.compact) return;
    final route = MaterialPageRoute<void>(builder: page);
    final navigator = Navigator.of(context);
    final previous = _detailRoute;
    _detailRoute = route;
    unawaited(
      route.popped.then((_) {
        if (_detailRoute == route) _detailRoute = null;
        if (mounted) _syncVisible();
      }),
    );
    // Next/previous on a compact layout replaces the open session.
    if (previous != null && previous.isActive) {
      navigator.replace(oldRoute: previous, newRoute: route);
    } else {
      unawaited(navigator.push(route));
    }
  }

  void _onCommand(AppCommand command) {
    if (!mounted) return;
    final detailOnTop = _detailRoute?.isCurrent ?? false;
    if (!(ModalRoute.of(context)?.isCurrent ?? false) && !detailOnTop) return;
    switch (command) {
      case AppCommand.newSession:
        _newSession();
      case AppCommand.searchSessions:
        if (detailOnTop) Navigator.of(context).pop();
        unawaited(_focusSearch());
      case AppCommand.nextSession:
        _step(1);
      case AppCommand.previousSession:
        _step(-1);
      case AppCommand.stop ||
          AppCommand.focusComposer ||
          AppCommand.previousTurn ||
          AppCommand.nextTurn ||
          AppCommand.toggleReviewPane ||
          AppCommand.toggleTerminal ||
          AppCommand.increaseFontSize ||
          AppCommand.decreaseFontSize ||
          AppCommand.resetFontSize:
        // Handled by the open session view or the root app.
        break;
    }
  }

  /// Selects the session [delta] rows away from the selected one (the
  /// first or last when none is selected).
  void _step(int delta) {
    final next = steppedSession(_order, _selected, delta);
    if (next != null && next != _selected) _select(next);
  }

  /// Opens a new-session draft (AV-040) on [host] in [directory] (a
  /// folder's "+"), else on the filtered host.
  void _newSession({String? host, String? directory}) =>
      _openDraft((host: host ?? _hostFilter, directory: directory));

  Future<void> _addHost() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => const ConnectScreen(addingHost: true),
    ),
  );

  /// Calls [action] with the open host whose key is [key], if any.
  void _withOpenHost(String key, Future<void> Function(SavedHost) action) {
    final host = ref
        .read(openHostsProvider)
        .where((h) => h.key == key)
        .firstOrNull;
    if (host != null) unawaited(action(host));
  }

  Future<void> _disconnect(List<HostInfo> hosts) async {
    final hostFilter = _hostFilter;
    setState(() {
      if (hostFilter == null || _selected?.host == hostFilter) {
        _selected = null;
      }
      _hostFilter = null;
    });
    final open = ref.read(openHostsProvider.notifier);
    if (hostFilter == null) {
      await open.disconnectAll();
    } else {
      await open.disconnect(hostFilter);
    }
  }

  /// Dispatches a session [action] from the list; the host's rejection is
  /// reported here unless the session is open (its view reports it).
  void _dispatchToSession(SessionRef session, JsonMap action) {
    final hostState = ref.read(hostConnectionProvider(session.host));
    if (hostState.status != ConnectionStatus.connected) {
      final queued = ref
          .read(offlineOutboxProvider(session.host).notifier)
          .enqueueIfRetryable(session.session, action);
      if (queued) {
        if (action['type'] != 'session/isReadChanged') {
          _showMessage('Queued locally — will send when reconnected.');
        }
        return;
      }
    }
    final connection = ref.read(hostConnectionProvider(session.host).notifier);
    // Keep the offline outbox active so connectionLost failures are retried.
    ref.read(offlineOutboxProvider(session.host));
    _failureSubscriptions[session.host] ??= connection.failures.listen((
      failure,
    ) {
      final mine = _dispatched[session.host]?.remove(failure.clientSeq);
      if (mine != true || failure.channel == _selected?.session) return;
      _showMessage(
        describeActionFailure(
          failure,
          willRetry: isAutoRetriedFailure(failure),
        ),
      );
    });
    try {
      final seq = connection.dispatch(session.session, action);
      (_dispatched[session.host] ??= {}).add(seq);
    } on StateError catch (error) {
      final queued = ref
          .read(offlineOutboxProvider(session.host).notifier)
          .enqueueIfRetryable(session.session, action);
      if (queued) {
        if (action['type'] != 'session/isReadChanged') {
          _showMessage('Queued locally — will send when reconnected.');
        }
        return;
      }
      _showMessage('Could not send that: ${error.message}');
    }
  }

  /// Archives [session] from its row's "Mark as done" button (AV-093),
  /// with Undo on a snackbar.
  void _markDone(SessionRef session) {
    _setArchived([session], true);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: const Text('Marked as done'),
        // Flutter keeps a snackbar with an action open until dismissed.
        persist: false,
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _setArchived([session], false),
        ),
      ),
    );
  }

  void _setArchived(Iterable<SessionRef> sessions, bool archived) {
    for (final session in sessions) {
      _dispatchToSession(
        session,
        SessionIsArchivedChangedAction(isArchived: archived).toJson(),
      );
    }
  }

  void _setRead(Iterable<SessionRef> sessions, bool read) {
    for (final session in sessions) {
      _dispatchToSession(
        session,
        SessionIsReadChangedAction(isRead: read).toJson(),
      );
    }
  }

  /// Asks for a new title and renames [session] (AV-073).
  Future<void> _rename(SessionRef session) async {
    final current = ref
        .read(allSessionsProvider)
        .where((s) => s.ref == session)
        .firstOrNull
        ?.summary
        .title;
    if (current == null) return;
    final typed = await showRenameDialog(context, current);
    if (typed == null || !mounted) return;
    if (renameAction(current, typed) case final action?) {
      _dispatchToSession(session, action);
    }
  }

  /// Picks another folder on the host and moves [session]'s primary
  /// working directory there (`session/workingDirectoryReplaced`).
  Future<void> _moveToFolder(SessionRef session) async {
    final current = ref
        .read(allSessionsProvider)
        .where((s) => s.ref == session)
        .firstOrNull
        ?.summary
        .workingDirectories
        ?.firstOrNull;
    if (current == null) return;
    final chosen = await showDirectoryBrowser(
      context,
      host: session.host,
      initial: normalizeFolderKey(current),
    );
    if (chosen == null || !mounted) return;
    final action = replacePrimaryWorkingDirectoryAction([
      current,
    ], directoryUri(chosen));
    if (action != null) _dispatchToSession(session, action);
  }

  /// Picks a folder on [host] and pins it to the sidebar so it stays
  /// visible even with no active sessions.
  Future<void> _pinFolder(String host) async {
    final initial =
        recentFolders(
          ref.read(allSessionsProvider),
          host,
          max: 1,
        ).firstOrNull ??
        '/';
    final chosen = await showDirectoryBrowser(
      context,
      host: host,
      initial: initial,
    );
    if (chosen == null || !mounted) return;
    await ref
        .read(pinnedFoldersProvider.notifier)
        .change(
          (ids) =>
              withPinnedFolder(ids, folderId(host, chosen), isPinned: true),
        );
  }

  void _toggleSelected(SessionRef session) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(session)) selection.add(session);
    _selection = selection;
  });

  void _endSelection() => setState(() => _selection = null);

  @override
  Widget build(BuildContext context) {
    final hosts = ref.watch(hostInfosProvider);
    // Each host's agents, so hover cards name the agent ("Pi", not "pi").
    final agents = {
      for (final h in hosts)
        h.key: ref.watch(
          hostConnectionProvider(h.key)
              .select((s) => s.root?.agents ?? const <AgentInfo>[]),
        ),
    };
    // A host that went away clears the filter and the selection.
    if (_hostFilter case final filter?
        when !hosts.any((h) => h.key == filter)) {
      _hostFilter = null;
    }
    if (_selected case final selected?
        when !hosts.any((h) => h.key == selected.host && h.live)) {
      _selected = null;
    }
    // Only the catalogues and connection fields; chat streaming does not
    // rebuild the list.
    final sessions = ref.watch(allSessionsProvider);
    final hostFilter = _hostFilter;
    final labels = {for (final h in hosts) h.key: h.label};
    final query = parseSessionQuery(_search.text);
    final onHost = [
      for (final s in sessions)
        if (hostFilter == null || s.host == hostFilter) s,
    ];
    final shown = [
      for (final s in onHost)
        if (matchesFilter(s.summary.status, _filter) &&
            matchesQuery(s, query, hostLabel: labels[s.host]))
          s,
    ];
    final pinnedFolders = ref.watch(pinnedFoldersProvider);
    final (:pinned, :rest) = splitPinned(
      ref.watch(pinnedSessionsProvider),
      shown,
    );
    final chats = chatSessions(rest, sort: _sort);
    final grouped = groupHostSessions([
      for (final s in rest)
        if (folderKeyOf(s.summary) != null) s,
    ], sort: _sort);
    final withPinned = query.isEmpty
        ? withPinnedFolders(
            grouped,
            pinnedFolders,
            openHosts: {for (final h in hosts) h.key},
            hostFilter: hostFilter,
            allSessions: onHost,
          )
        : grouped;
    final groups = _groups = orderFolders(
      withPinned,
      ref.watch(folderOrderProvider),
    );
    _pinned = [for (final s in pinned) s.ref];
    _chats = [for (final s in chats) s.ref];
    _order = [
      ..._pinned,
      ..._chats,
      for (final g in groups)
        for (final s in g.sessions) (host: g.host, session: s.resource),
    ];
    // Picked sessions that are no longer shown are dropped.
    final selection = _selection?.where(_order.contains).toSet();
    final attention = attentionCount([for (final s in onHost) s.summary]);
    final notices = [
      for (final h in hosts)
        if (compatibilityNotice(h.protocolVersion) case final notice?)
          (host: h, notice: notice),
    ];
    final reconnecting = [
      for (final h in hosts)
        if (h.status == ConnectionStatus.reconnecting) h.label,
    ];
    final slowHosts = [
      for (final h in hosts)
        if (h.status == ConnectionStatus.connected &&
            isHighLatencyMs(h.latencyMs))
          h,
    ];
    final selected = _selected;
    final byRef = {for (final s in sessions) s.ref: s.summary};
    final runLabels = labelsOfRuns(ref.watch(runGroupsProvider));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncVisible();
    });
    final actions = <Widget>[
      for (final (:host, :notice) in notices)
        Tooltip(
          message: hosts.length > 1 ? '${host.label}: $notice' : notice,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.info_outline, size: 16),
                const SizedBox(width: 4),
                Text('AHP ${host.protocolVersion}'),
              ],
            ),
          ),
        ),
      if (reconnecting.isNotEmpty)
        Tooltip(
          message: 'Force reconnect now',
          child: TextButton.icon(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () {
              final open = ref.read(openHostsProvider.notifier);
              for (final h in hosts) {
                if (h.status == ConnectionStatus.reconnecting) {
                  unawaited(open.forceReconnect(h.key));
                }
              }
            },
            icon: const Icon(Icons.refresh, size: 16),
            label: Text(
              hosts.length > 1
                  ? 'Reconnecting ${reconnecting.join(', ')}…'
                  : 'Reconnecting…',
            ),
          ),
        ),
      if (reconnecting.isEmpty && slowHosts.isNotEmpty)
        Tooltip(
          message: 'High-latency connection — background pre-fetching paused',
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.network_check,
                  size: 16,
                  color: AppColors.of(context).statusColors.attention,
                ),
                const SizedBox(width: 4),
                Text(
                  slowHosts.length == 1 && hosts.length == 1
                      ? 'Slow link · ${slowHosts.first.latencyMs} ms'
                      : 'Slow link (${slowHosts.map((h) => '${h.label} ${h.latencyMs} ms').join(', ')})',
                ),
              ],
            ),
          ),
        ),
      if (ref.watch(notifierProvider) != null ||
          ref.watch(chimeProvider) != null)
        const NotificationsMenu(),
    ];
    final sidebarCollapsed = ref.watch(sidebarCollapsedProvider);
    final history = _history;
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final tier = _tier = layoutTierFor(constraints.maxWidth);
          // The session keeps at least the sidebar's minimum width.
          final sidebarWidth = clampedPaneWidth(
            ref.watch(sidebarWidthProvider),
            available: constraints.maxWidth - minPaneWidth,
          );
          final list = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const HostStorageBanner(),
              _SidebarHeader(
                filter: _filter,
                sort: _sort,
                attention: attention,
                onNewSession: () => _newSession(),
                onFilter: (filter) => setState(() => _filter = filter),
                onSort: (sort) => setState(() => _sort = sort),
                onSearch: () => unawaited(_focusSearch()),
                menu: _HostsMenu(
                  hosts: hosts,
                  hostFilter: hostFilter,
                  onSelect: () => setState(() => _selection = {}),
                  onAddHost: _addHost,
                  onReconnect: () {
                    final open = ref.read(openHostsProvider.notifier);
                    if (hostFilter == null) {
                      unawaited(open.forceReconnectAll());
                    } else {
                      unawaited(open.forceReconnect(hostFilter));
                    }
                  },
                  onDisconnect: () => _disconnect(hosts),
                  onShowOnly: (host) => setState(() => _hostFilter = host),
                  onReconnectHost: (host) =>
                      ref.read(openHostsProvider.notifier).forceReconnect(host),
                  onRetry: (host) =>
                      ref.read(openHostsProvider.notifier).retry(host),
                  onRemove: (host) =>
                      ref.read(openHostsProvider.notifier).disconnect(host),
                  onPinFolder: (host) => unawaited(_pinFolder(host)),
                  onEditorSettings: editorSupported
                      ? (key) => _withOpenHost(
                          key,
                          (host) => editEditorSettings(context, ref, host),
                        )
                      : null,
                ),
              ),
              if (_searchOpen || _search.text.isNotEmpty)
                _SearchField(
                  controller: _search,
                  focusNode: _searchFocus,
                  onChanged: () => setState(() {}),
                  onClose: _closeSearch,
                ),
              if (selection != null)
                _SelectionBar(
                  count: selection.length,
                  allArchived:
                      selection.isNotEmpty &&
                      selection.every(
                        (s) => byRef[s]?.status.isArchivedFlag ?? false,
                      ),
                  onSelectAll: () =>
                      setState(() => _selection = _order.toSet()),
                  onArchive: (archived) {
                    _setArchived(selection, archived);
                    _endSelection();
                  },
                  onMarkRead: (read) {
                    _setRead(selection, read);
                    _endSelection();
                  },
                  onDone: _endSelection,
                ),
              for (final start in _starting)
                _StartingRow(
                  key: ValueKey('starting-session-${start.id}'),
                  title: startingTitle(start.message.text),
                  selected:
                      selected == null &&
                      _shownStart == start.id &&
                      _paneVisible,
                  dense: tier != LayoutTier.compact,
                  onOpen: () => _openStarting(start),
                ),
              if (_draft case final draft?)
                _DraftRow(
                  selected:
                      selected == null &&
                      _shownStarting == null &&
                      _paneVisible,
                  dense: tier != LayoutTier.compact,
                  onOpen: () => _openDraft(draft),
                  onDiscard: () => _discardDraft(draft),
                ),
              Expanded(
                child: SessionListView(
                  pinned: pinned,
                  chats: chats,
                  folders: groups,
                  pinnedFolders: pinnedFolders.toSet(),
                  hostLabels: hostLabelsOf(hosts),
                  agents: agents,
                  emptyText: onHost.isEmpty ? noSessionsText : noMatchText,
                  collapsed: {...ref.watch(collapsedNodesProvider)},
                  onToggle: (id) => ref
                      .read(collapsedNodesProvider.notifier)
                      .change((ids) => toggledNode({...ids}, id)),
                  onMoveFolder: (folders, from, to) => ref
                      .read(folderOrderProvider.notifier)
                      .change((order) => movedFolder(order, folders, from, to)),
                  selected: _selected,
                  onSelect: _select,
                  onNewSession: (group) =>
                      _newSession(host: group.host, directory: group.key),
                  onPinFolder: (group, pin) => ref
                      .read(pinnedFoldersProvider.notifier)
                      .change(
                        (ids) => withPinnedFolder(ids, group.id, isPinned: pin),
                      ),
                  openInEditor: editorSupported
                      ? (
                          label: openInEditorLabel(
                            ref.watch(codeEditorProvider),
                          ),
                          open: (group, folder) => _withOpenHost(
                            group.host,
                            (host) => openInEditor(context, ref, host, folder),
                          ),
                        )
                      : null,
                  selection: selection,
                  runLabels: runLabels,
                  workingLeadingBuilder: (ref, session) =>
                      _LiveWorkingLeading(sessionRef: ref, summary: session),
                  dense: tier != LayoutTier.compact,
                  actions: SessionRowActions(
                    onArchive: (s, archived) => _setArchived([s], archived),
                    onMarkDone: _markDone,
                    onMarkRead: (s, read) => _setRead([s], read),
                    onSelect: _toggleSelected,
                    onPin: (s, pin) => ref
                        .read(pinnedSessionsProvider.notifier)
                        .setPinned(s, pinned: pin),
                    onCompare: _compare,
                    onRename: _rename,
                    onMoveToFolder: _moveToFolder,
                  ),
                ),
              ),
            ],
          );
          final workspace = workspaceTitle(
            selected == null ? null : byRef[selected],
          );
          return switch (tier) {
            LayoutTier.compact => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppBar(
                  title: Text(hostsTitle(hosts, hostFilter)),
                  actions: actions,
                ),
                Expanded(child: list),
              ],
            ),
            LayoutTier.medium || LayoutTier.wide => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ColoredBox(
                  color: AppColors.of(context).titleBarBackground,
                  child: SafeArea(
                    bottom: false,
                    child: TitleBar(
                      title: workspace ?? hostsTitle(hosts, hostFilter),
                      isWorkspace: workspace != null,
                      searchTooltip:
                          'Search sessions '
                          '(${shortcutLabel(AppCommand.searchSessions)})',
                      onSearch: () => unawaited(_focusSearch()),
                      sidebarCollapsed: sidebarCollapsed,
                      onToggleSidebar: () => unawaited(
                        ref.read(sidebarCollapsedProvider.notifier).toggle(),
                      ),
                      onBack: canGoBack(history)
                          ? () => _goInHistory(-1)
                          : null,
                      onForward: canGoForward(history)
                          ? () => _goInHistory(1)
                          : null,
                      leadingInset: drawsInWindowTitleBar
                          ? trafficLightsWidth
                          : 0,
                      draggable: drawsInWindowTitleBar,
                      actions: [
                        if (tier == LayoutTier.wide)
                          ReviewPaneToggle(
                            open: ref.watch(reviewPaneOpenProvider),
                            changes: byRef[selected]?.changes,
                            onToggle: () => unawaited(
                              ref
                                  .read(reviewPaneOpenProvider.notifier)
                                  .toggle(),
                            ),
                          ),
                        ...actions,
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: Stack(
                    children: [
                      Row(
                        children: [
                          if (!sidebarCollapsed) ...[
                            SizedBox(
                              width: sidebarWidth,
                              child: Material(
                                color: AppColors.of(context).sidebarBackground,
                                child: list,
                              ),
                            ),
                            const VerticalDivider(width: 1),
                          ],
                          Expanded(
                            child: selected == null
                                ? switch ((_shownStarting, _draft)) {
                                    (final start?, _) => StartingSessionView(
                                      key: ValueKey('starting-${start.id}'),
                                      message: start.message,
                                    ),
                                    (null, final draft?) => _draftView(draft),
                                    (null, null) => const Center(
                                      child: Text('Select a session'),
                                    ),
                                  }
                                : HostScope(
                                    host: selected.host,
                                    child: SessionDetailView(
                                      key: ValueKey(selected),
                                      session: selected.session,
                                      reviewAsPane: tier == LayoutTier.wide,
                                      onSessionDetached: (detached) => _select((
                                        host: selected.host,
                                        session: detached,
                                      )),
                                    ),
                                  ),
                          ),
                        ],
                      ),
                      // Over the divider, half on each side of it.
                      if (!sidebarCollapsed)
                        Positioned(
                          top: 0,
                          bottom: 0,
                          left: sidebarWidth - paneResizeHandleWidth / 2,
                          child: PaneResizeHandle(
                            label: 'Resize sidebar',
                            onDrag: (dx) => ref
                                .read(sidebarWidthProvider.notifier)
                                .resize(dx),
                            onDragEnd: () => unawaited(
                              ref.read(sidebarWidthProvider.notifier).save(),
                            ),
                            onReset: () => unawaited(
                              ref.read(sidebarWidthProvider.notifier).reset(),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          };
        },
      ),
    );
  }
}

/// The session [delta] places from [current] in [order]: the first (or,
/// going back, the last) when [current] is not in it, clamped at the
/// ends; null when [order] is empty.
SessionRef? steppedSession(
  List<SessionRef> order,
  SessionRef? current,
  int delta,
) {
  if (order.isEmpty) return null;
  final index = current == null ? -1 : order.indexOf(current);
  if (index < 0) return delta >= 0 ? order.first : order.last;
  return order[(index + delta).clamp(0, order.length - 1)];
}

/// The sidebar's header (AV-092): "Sessions", the "New" button, the
/// filter and sort menu (AV-022, AV-026; "Needs attention" carries the
/// attention count, AV-120), the search icon (AV-027) and [menu].
class _SidebarHeader extends StatelessWidget {
  const _SidebarHeader({
    required this.filter,
    required this.sort,
    required this.attention,
    required this.onNewSession,
    required this.onFilter,
    required this.onSort,
    required this.onSearch,
    required this.menu,
  });

  /// The chosen filter, checked in the menu.
  final SessionFilter filter;

  /// The chosen sort, checked in the menu.
  final SessionSort sort;

  /// Number of sessions that need attention.
  final int attention;

  /// Opens a new-session draft.
  final VoidCallback onNewSession;

  /// Picks a filter.
  final ValueChanged<SessionFilter> onFilter;

  /// Picks a sort.
  final ValueChanged<SessionSort> onSort;

  /// Shows the search field.
  final VoidCallback onSearch;

  /// The "…" menu ([_HostsMenu]).
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const compact = VisualDensity(horizontal: -4, vertical: -4);
    // Small icon buttons, as in the reference, so the header fits the
    // narrowest sidebar (minPaneWidth).
    return IconButtonTheme(
      data: IconButtonThemeData(
        style: (theme.iconButtonTheme.style ?? const ButtonStyle()).merge(
          IconButton.styleFrom(
            minimumSize: const Size(30, 30),
            padding: const EdgeInsets.all(6),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => _row(
          context,
          compact: compact,
          // The key cap is left out of a narrow sidebar; the tooltip
          // still names the shortcut.
          showShortcut: constraints.maxWidth >= 300,
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context, {
    required VisualDensity compact,
    required bool showShortcut,
  }) {
    final theme = Theme.of(context);
    final muted = AppColors.of(context).mutedText;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 4, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Sessions',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Tooltip(
            message: 'New session (${shortcutLabel(AppCommand.newSession)})',
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                visualDensity: compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: theme.colorScheme.onSurface,
                side: BorderSide(color: theme.colorScheme.outline),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              onPressed: onNewSession,
              // Named "New session" for screen readers rather than by its
              // short visible text and shortcut.
              child: Semantics(
                label: 'New session',
                excludeSemantics: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'New',
                      style: TextStyle(fontWeight: FontWeight.normal),
                    ),
                    // The shortcut as a key cap, as in the reference.
                    if (showShortcut) ...[
                      const SizedBox(width: 6),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: AppColors.of(context).bubbleFill,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          child: Text(
                            shortcutLabel(AppCommand.newSession),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: muted,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          PopupMenuButton<Object>(
            tooltip: 'Filter and sort',
            icon: Icon(
              filter == SessionFilter.active
                  ? AppIcons.filter
                  : AppIcons.filterActive,
              size: 18,
            ),
            onSelected: (choice) => switch (choice) {
              final SessionFilter f => onFilter(f),
              final SessionSort s => onSort(s),
              _ => null,
            },
            itemBuilder: (_) => [
              for (final f in SessionFilter.values)
                CheckedPopupMenuItem<Object>(
                  value: f,
                  checked: f == filter,
                  child: Text(
                    f == SessionFilter.attention && attention > 0
                        ? '${f.label} ($attention)'
                        : f.label,
                  ),
                ),
              const PopupMenuDivider(),
              for (final s in SessionSort.values)
                CheckedPopupMenuItem<Object>(
                  value: s,
                  checked: s == sort,
                  child: Text(s.label),
                ),
            ],
          ),
          IconButton(
            tooltip:
                'Search sessions (${shortcutLabel(AppCommand.searchSessions)})',
            icon: const Icon(AppIcons.search, size: 18),
            onPressed: onSearch,
          ),
          menu,
        ],
      ),
    );
  }
}

/// The sidebar header's "…" menu (AV-092): "Select" (AV-029), "Add
/// host…", "Reconnect", "Disconnect", "Appearance" (AV-097), "Dictation
/// model" (AV-047), and a submenu per open host with its status
/// (AV-011), "Show only this host" with several hosts, Reconnect (or
/// Retry and Remove when not connected), and its editor settings
/// (AV-015). The icon has a dot while a host is not connected.
class _HostsMenu extends StatelessWidget {
  const _HostsMenu({
    required this.hosts,
    required this.hostFilter,
    required this.onSelect,
    required this.onAddHost,
    required this.onReconnect,
    required this.onDisconnect,
    required this.onShowOnly,
    required this.onReconnectHost,
    required this.onRetry,
    required this.onRemove,
    required this.onPinFolder,
    this.onEditorSettings,
  });

  /// The open hosts.
  final List<HostInfo> hosts;

  /// The host the list is narrowed to; null for every host.
  final String? hostFilter;

  /// Starts multi-select.
  final VoidCallback onSelect;

  /// Opens the page that connects another host.
  final VoidCallback onAddHost;

  /// Force-reconnects [hostFilter], or every host when it is null.
  final VoidCallback onReconnect;

  /// Disconnects [hostFilter], or every host when it is null.
  final VoidCallback onDisconnect;

  /// Narrows the list to a host, or to every host (null).
  final ValueChanged<String?> onShowOnly;

  /// Force-reconnects a host, by key.
  final ValueChanged<String> onReconnectHost;

  /// Connects a failed host again, by key.
  final ValueChanged<String> onRetry;

  /// Closes a host that is not connected, by key.
  final ValueChanged<String> onRemove;

  /// Picks a folder on a host and pins it to the sidebar, by key.
  final ValueChanged<String> onPinFolder;

  /// Edits the editor a host's folders open in, by key; no item when
  /// null.
  final ValueChanged<String>? onEditorSettings;

  Widget _hostMenu(BuildContext context, HostInfo host) {
    final status = AppColors.of(context).statusColors;
    final idle =
        host.status == ConnectionStatus.failed ||
        host.status == ConnectionStatus.disconnected;
    final onEditorSettings = this.onEditorSettings;
    return SubmenuButton(
      leadingIcon: Icon(
        Icons.circle,
        size: 10,
        color: switch (host.status) {
          ConnectionStatus.connected => status.done,
          ConnectionStatus.failed => status.error,
          _ => status.idle,
        },
      ),
      menuChildren: [
        if (hosts.length > 1)
          CheckboxMenuButton(
            value: hostFilter == host.key,
            onChanged: (_) =>
                onShowOnly(hostFilter == host.key ? null : host.key),
            child: const Text('Show only this host'),
          ),
        if (!idle)
          MenuItemButton(
            leadingIcon: const Icon(Icons.refresh),
            onPressed: () => onReconnectHost(host.key),
            child: Text('Reconnect ${host.label}'),
          ),
        if (idle) ...[
          MenuItemButton(
            leadingIcon: const Icon(Icons.refresh),
            onPressed: () => onRetry(host.key),
            child: Text('Retry ${host.label}'),
          ),
          MenuItemButton(
            leadingIcon: const Icon(Icons.close),
            onPressed: () => onRemove(host.key),
            child: Text('Remove ${host.label}'),
          ),
        ],
        if (host.live)
          MenuItemButton(
            leadingIcon: const Icon(AppIcons.pin),
            onPressed: () => onPinFolder(host.key),
            child: const Text('Pin folder…'),
          ),
        if (onEditorSettings != null)
          MenuItemButton(
            leadingIcon: const Icon(AppIcons.vscode),
            onPressed: () => onEditorSettings(host.key),
            child: const Text(editorSettingsLabel),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280),
        child: Text(
          '${host.label} · ${hostStatusText(host)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final notConnected = hosts.any((h) => h.status == ConnectionStatus.failed);
    final narrowed = hosts.where((h) => h.key == hostFilter).firstOrNull;
    final pinTarget = narrowed != null
        ? (narrowed.live ? narrowed : null)
        : (hosts.length == 1 && hosts.first.live ? hosts.first : null);
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.checklist),
          onPressed: onSelect,
          child: const Text('Select'),
        ),
        if (pinTarget != null)
          MenuItemButton(
            leadingIcon: const Icon(AppIcons.pin),
            onPressed: () => onPinFolder(pinTarget.key),
            child: const Text('Pin folder…'),
          ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.add_link),
          onPressed: onAddHost,
          child: const Text('Add host…'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.refresh),
          onPressed: onReconnect,
          child: Text(
            narrowed == null || hosts.length == 1
                ? 'Reconnect'
                : 'Reconnect ${narrowed.label}',
          ),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.logout),
          onPressed: onDisconnect,
          child: Text(
            narrowed == null || hosts.length == 1
                ? 'Disconnect'
                : 'Disconnect ${narrowed.label}',
          ),
        ),
        const AppearanceMenu(),
        const DictationModelMenu(),
        if (hosts.isNotEmpty) const Divider(height: 8),
        for (final host in hosts) _hostMenu(context, host),
      ],
      builder: (context, controller, _) => IconButton(
        tooltip: notConnected
            ? 'More actions (a host is not connected)'
            : 'More actions',
        icon: Badge(
          isLabelVisible: notConnected,
          smallSize: 6,
          child: const Icon(AppIcons.more, size: 18),
        ),
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

/// The search field (AV-027), shown by the header's search icon and
/// Cmd/Ctrl+K; Escape or its close button clears and hides it.
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClose,
  });

  /// The query.
  final TextEditingController controller;

  /// Focused when the field opens.
  final FocusNode focusNode;

  /// Called when the query changes.
  final VoidCallback onChanged;

  /// Clears and hides the field.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
    child: CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: (_) => onChanged(),
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(AppIcons.search, size: 18),
          hintText:
              'Search (${shortcutLabel(AppCommand.searchSessions)}); '
              'agent: status: repo: host:',
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            tooltip: 'Close search',
            icon: const Icon(AppIcons.close, size: 18),
            onPressed: onClose,
          ),
        ),
      ),
    ),
  );
}

/// Bulk actions on the picked sessions (AV-029), under the sidebar header
/// while selecting.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.allArchived,
    required this.onSelectAll,
    required this.onArchive,
    required this.onMarkRead,
    required this.onDone,
  });

  final int count;

  /// Whether every picked session is archived (then the bar unarchives).
  final bool allArchived;
  final VoidCallback onSelectAll;
  final ValueChanged<bool> onArchive;
  final ValueChanged<bool> onMarkRead;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
    child: Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('$count selected'),
        TextButton(onPressed: onSelectAll, child: const Text('Select all')),
        TextButton(
          onPressed: count == 0 ? null : () => onArchive(!allArchived),
          child: Text(allArchived ? 'Unarchive' : 'Archive'),
        ),
        TextButton(
          onPressed: count == 0 ? null : () => onMarkRead(true),
          child: const Text('Mark read'),
        ),
        TextButton(
          onPressed: count == 0 ? null : () => onMarkRead(false),
          child: const Text('Mark unread'),
        ),
        IconButton(
          tooltip: 'Done selecting',
          icon: const Icon(AppIcons.close),
          onPressed: onDone,
        ),
      ],
    ),
  );
}

/// A session its host is still creating, atop the session list (AV-040):
/// the prompt's title, a working spinner and "Initializing…"; selected
/// while the session pane shows it.
class _StartingRow extends StatelessWidget {
  const _StartingRow({
    super.key,
    required this.title,
    required this.selected,
    required this.dense,
    required this.onOpen,
  });

  /// The prompt's [startingTitle].
  final String title;

  /// Whether the session pane shows it.
  final bool selected;

  /// Thin rows for desktop layouts.
  final bool dense;

  /// Shows it in the session pane.
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => ListTile(
    dense: dense,
    selected: selected,
    leading: SizedBox(
      width: 24,
      child: Center(
        child: SessionWorkingIcon(
          size: 12,
          color: AppColors.of(context).statusColors.running,
          semanticLabel: initializingLabel,
        ),
      ),
    ),
    title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: const Text(initializingLabel),
    onTap: onOpen,
  );
}

/// The new-session draft atop the session list (AV-040): selected while
/// the session pane shows it; it reopens the draft or discards it.
class _DraftRow extends StatelessWidget {
  const _DraftRow({
    required this.selected,
    required this.dense,
    required this.onOpen,
    required this.onDiscard,
  });

  /// Whether the session pane shows the draft.
  final bool selected;

  /// Thin rows for desktop layouts.
  final bool dense;

  /// Shows the draft.
  final VoidCallback onOpen;

  /// Forgets the draft and what was typed in it.
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) => ListTile(
    key: const ValueKey('new-session-draft'),
    dense: dense,
    selected: selected,
    leading: const Icon(Icons.edit_note),
    title: const Text(newSessionTitle),
    subtitle: const Text('Draft'),
    onTap: onOpen,
    trailing: IconButton(
      tooltip: 'Discard the draft',
      icon: const Icon(AppIcons.close),
      onPressed: onDiscard,
    ),
  );
}

/// Renders a working session's sidebar status spinner and resolves its live
/// activity tooltip only while hovered, avoiding per-delta selector evaluations
/// across the whole sidebar.
class _LiveWorkingLeading extends ConsumerStatefulWidget {
  const _LiveWorkingLeading({required this.sessionRef, required this.summary});

  final SessionRef sessionRef;
  final SessionSummary summary;

  @override
  ConsumerState<_LiveWorkingLeading> createState() =>
      _LiveWorkingLeadingState();
}

class _LiveWorkingLeadingState extends ConsumerState<_LiveWorkingLeading> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tooltip = _hovered
        ? ref.watch(
            hostConnectionProvider(widget.sessionRef.host).select(
              (hostState) =>
                  workingStatusTooltipForSession(hostState, widget.summary),
            ),
          )
        : null;
    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: SessionStatusLeading(
        status: widget.summary.status,
        workingTooltip: tooltip,
      ),
    );
  }
}
