/// Local chat title overrides and renaming forked/switchable chats via
/// double-click or right-click in [ChatSwitcher].
library;

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/app.dart';
import 'package:shireitou/src/prefs.dart';
import 'package:shireitou/src/session_detail/chat_switcher.dart';
import 'package:shireitou/src/session_detail/chat_titles.dart';

import 'fake_connection.dart';
import 'fixtures.dart';

const _chatA = ChatSummary(
  resource: 'ahp-chat:/1',
  title: 'Main',
  status: SessionStatus.idle,
  modifiedAt: '2026-10-16T00:00:00Z',
);

const _chatSide = ChatSummary(
  resource: 'ahp-chat:/side-1',
  title: 'Side chat',
  status: SessionStatus.idle,
  modifiedAt: '2026-10-16T00:00:30Z',
  origin: ChatOriginSideChat(chat: 'ahp-chat:/1', turnId: 't1'),
  movable: true,
);

const _chatFork = ChatSummary(
  resource: 'ahp-chat:/fork-1',
  title: 'Main (fork)',
  status: SessionStatus.idle,
  modifiedAt: '2026-10-16T00:01:00Z',
  origin: ChatOriginFork(chat: 'ahp-chat:/1', turnId: 't1'),
  movable: true,
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('chat_titles', () {
    test('displayChatTitle prefers override over host title', () {
      const ref = (host: 'h', chat: 'ahp-chat:/fork-1');
      expect(
        displayChatTitle(_chatFork, host: 'h', overrides: const {}),
        'Main (fork)',
      );
      expect(
        displayChatTitle(
          _chatFork,
          host: 'h',
          overrides: const {ref: 'Auth experiment'},
        ),
        'Auth experiment',
      );
    });

    test('normalizedChatTitle trims and ignores empty or unchanged', () {
      expect(normalizedChatTitle('Main (fork)', ''), isNull);
      expect(normalizedChatTitle('Main (fork)', '   '), isNull);
      expect(normalizedChatTitle('Main (fork)', ' Main (fork) '), isNull);
      expect(
        normalizedChatTitle('Main (fork)', ' Auth experiment '),
        'Auth experiment',
      );
    });

    test('withChatTitle sets, clears, and round-trips through storage', () {
      const ref = (host: 'h', chat: 'ahp-chat:/fork-1');
      final titles = withChatTitle(const {}, ref, '  Auth experiment  ');
      expect(titles, const {ref: 'Auth experiment'});
      expect(decodeChatTitles(encodeChatTitles(titles)), titles);
      expect(withChatTitle(titles, ref, null), isEmpty);
      expect(withChatTitle(titles, ref, '   '), isEmpty);
    });

    test('decodeChatTitles skips malformed entries', () {
      expect(decodeChatTitles(null), isEmpty);
      expect(decodeChatTitles('not json'), isEmpty);
      expect(decodeChatTitles('{}'), isEmpty);
      expect(
        decodeChatTitles(
          '[{"host": "h"}, {"host": "h", "chat": "c", "title": "  "}, '
          '{"host": "h", "chat": "c2", "title": "Renamed"}]',
        ),
        const {(host: 'h', chat: 'c2'): 'Renamed'},
      );
    });
  });

  group('ChatSwitcher gestures', () {
    testWidgets('single tap selects, double tap renames a chat chip', (
      tester,
    ) async {
      String? selected;
      (String, String)? renamed;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatSwitcher(
              chats: const [_chatA, _chatSide],
              selected: _chatA.resource,
              onSelect: (c) => selected = c,
              onRename: (c, title) => renamed = (c, title),
            ),
          ),
        ),
      );

      // Single tap selects.
      await tester.tap(find.text('Side chat'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(selected, _chatSide.resource);
      expect(renamed, isNull);

      // Double tap triggers rename.
      final center = tester.getCenter(find.text('Side chat'));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(renamed, (_chatSide.resource, 'Side chat'));
    });

    testWidgets('right-click opens menu with Rename… and move actions', (
      tester,
    ) async {
      (String, String)? renamed;
      (String, int)? moved;
      String? detached;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatSwitcher(
              chats: const [_chatA, _chatSide],
              selected: _chatA.resource,
              onSelect: (_) {},
              onRename: (c, title) => renamed = (c, title),
              onMove: (c, delta) => moved = (c, delta),
              onDetach: (c) => detached = c,
            ),
          ),
        ),
      );

      await tester.tap(find.text('Side chat'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      expect(find.text('Rename…'), findsOneWidget);
      expect(find.text('Move left'), findsOneWidget);
      expect(find.text('Detach to new session'), findsOneWidget);

      await tester.tap(find.text('Rename…'));
      await tester.pumpAndSettle();
      expect(renamed, (_chatSide.resource, 'Side chat'));
      expect(moved, isNull);
      expect(detached, isNull);
    });
  });

  testWidgets('renaming a fork via Chat actions and right-clicking the Forks '
      'dropdown in SessionDetailView persists to PrefsStore', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final prefs = MemoryPrefsStore();
    const sessionState = SessionState(
      provider: 'pi',
      title: 'Fix login',
      lifecycle: SessionLifecycle.ready,
      status: SessionStatus.idle,
      chats: [_chatA, _chatFork],
      defaultChat: 'ahp-chat:/1',
      activeClients: [],
    );
    final chatAState = ChatState(
      resource: _chatA.resource,
      title: 'Main',
      status: SessionStatus.idle,
      modifiedAt: '2026-10-16T00:00:00Z',
      turns: const [],
    );
    final forkChatState = ChatState(
      resource: _chatFork.resource,
      title: 'Main (fork)',
      status: SessionStatus.idle,
      modifiedAt: '2026-10-16T00:01:00Z',
      turns: const [],
      origin: _chatFork.origin,
      movable: true,
    );
    final connection = FakeHostConnection(
      HostState(
        status: ConnectionStatus.connected,
        protocolVersion: '1.0.0',
        sessions: catalogueFromSummaries([session('1', title: 'Fix login')]),
        sessionChannels: {'pi:/1': ChannelMirror.snapshot(sessionState)},
        chatChannels: {
          _chatA.resource: ChannelMirror.snapshot(chatAState),
          _chatFork.resource: ChannelMirror.snapshot(forkChatState),
        },
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...hostOverrides(connection: connection),
          prefsStoreProvider.overrideWithValue(prefs),
        ],
        child: const ShireitouApp(),
      ),
    );
    await tester.tap(find.text('Fix login').first);
    await tester.pumpAndSettle();

    expect(find.text('Forks (1)'), findsOneWidget);

    // Select the fork from the Forks dropdown.
    await tester.tap(find.byTooltip('Forks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Main (fork)'));
    await tester.pumpAndSettle();

    expect(find.text('Main (fork)'), findsOneWidget);

    // Rename the selected fork via Chat actions.
    await tester.tap(find.byTooltip('Chat actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename…'));
    await tester.pumpAndSettle();

    expect(find.text('Rename chat'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Try OAuth');
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();

    expect(find.text('Try OAuth'), findsOneWidget);
    expect(find.text('Main (fork)'), findsNothing);
    expect(decodeChatTitles(prefs.values[chatTitlesKey]), {
      (host: testHost.key, chat: _chatFork.resource): 'Try OAuth',
    });

    // Right-click the selected fork dropdown and rename it again.
    await tester.tap(find.text('Try OAuth'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename…'));
    await tester.pumpAndSettle();

    expect(find.text('Rename chat'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'OAuth v2');
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();

    expect(find.text('OAuth v2'), findsOneWidget);
    expect(decodeChatTitles(prefs.values[chatTitlesKey]), {
      (host: testHost.key, chat: _chatFork.resource): 'OAuth v2',
    });
  });
}
