/// Tests for [ChatSwitcher] partitioning, fork sorting, and the forks and
/// read-only sub-agents dropdowns.
library;

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/session_detail/chat_switcher.dart';

const _mainChat = ChatSummary(
  resource: 'ahp-chat:/main',
  title: 'Main',
  status: SessionStatus.idle,
  modifiedAt: '2026-12-13T00:00:00Z',
);

const _sideChat = ChatSummary(
  resource: 'ahp-chat:/side',
  title: 'Side chat',
  status: SessionStatus.idle,
  modifiedAt: '2026-12-13T00:00:30Z',
  origin: ChatOriginSideChat(chat: 'ahp-chat:/main', turnId: 't1'),
);

const _forkChat = ChatSummary(
  resource: 'ahp-chat:/fork',
  title: 'Fork',
  status: SessionStatus.idle,
  modifiedAt: '2026-12-13T00:01:00Z',
  origin: ChatOriginFork(chat: 'ahp-chat:/main', turnId: 't1'),
);

ChatSummary _fork(
  int index, {
  String modifiedAt = '2026-12-13T00:01:00Z',
  SessionStatus status = SessionStatus.idle,
  bool movable = false,
}) => ChatSummary(
  resource: 'ahp-chat:/fork-$index',
  title: 'Fork $index',
  status: status,
  modifiedAt: modifiedAt,
  origin: const ChatOriginFork(chat: 'ahp-chat:/main', turnId: 't1'),
  movable: movable,
);

ChatSummary _subagent(int index, {SessionStatus status = SessionStatus.idle}) =>
    ChatSummary(
      resource: 'ahp-chat:/sub-$index',
      title: 'Delegate $index',
      status: status,
      modifiedAt: '2026-12-13T00:02:00Z',
      origin: ChatOriginTool(chat: 'ahp-chat:/main', toolCallId: 'tool-$index'),
      interactivity: ChatInteractivity.readOnly,
    );

void main() {
  group('ChatSwitcher helpers', () {
    test(
      'partitions primary interactive, fork, and read-only chats cleanly',
      () {
        final sub1 = _subagent(1);
        final sub2 = _subagent(2);
        const readOnlyFork = ChatSummary(
          resource: 'ahp-chat:/ro-fork',
          title: 'RO Fork',
          status: SessionStatus.idle,
          modifiedAt: '2026-12-13T00:03:00Z',
          origin: ChatOriginFork(chat: 'ahp-chat:/main', turnId: 't1'),
          interactivity: ChatInteractivity.readOnly,
        );
        final chats = [
          _mainChat,
          sub1,
          _forkChat,
          _sideChat,
          sub2,
          readOnlyFork,
        ];

        expect(isReadOnlyChat(_mainChat), isFalse);
        expect(isReadOnlyChat(sub1), isTrue);
        expect(isForkChat(_mainChat), isFalse);
        expect(isForkChat(_sideChat), isFalse);
        expect(isForkChat(_forkChat), isTrue);
        expect(isForkChat(readOnlyFork), isFalse);

        expect(interactiveChats(chats), [_mainChat, _sideChat]);
        expect(forkChats(chats), [_forkChat]);
        expect(readOnlyChats(chats), [sub1, sub2, readOnlyFork]);
      },
    );

    test('forkChats puts active forks first, then most recent modifiedAt, '
        'breaking ties by reverse catalogue order', () {
      final olderIdle = _fork(1, modifiedAt: '2026-12-13T00:01:00Z');
      final newerIdle = _fork(2, modifiedAt: '2026-12-13T00:05:00Z');
      final tiedIdleFirst = _fork(3, modifiedAt: '2026-12-13T00:05:00Z');
      final runningOlder = _fork(
        4,
        modifiedAt: '2026-12-13T00:00:10Z',
        status: SessionStatus.inProgress,
      );
      final runningNewer = _fork(
        5,
        modifiedAt: '2026-12-13T00:02:00Z',
        status: SessionStatus.inProgress,
      );
      final waiting = _fork(
        6,
        modifiedAt: '2026-12-13T00:00:01Z',
        status: SessionStatus.inputNeeded,
      );

      final ordered = forkChats([
        _mainChat,
        olderIdle,
        newerIdle,
        tiedIdleFirst,
        runningOlder,
        runningNewer,
        waiting,
      ]);

      expect(ordered, [
        waiting,
        runningNewer,
        runningOlder,
        tiedIdleFirst,
        newerIdle,
        olderIdle,
      ]);
    });

    test('forkDropdownLabel and Icon reflect selection and status', () {
      final idle = _fork(1);
      final running = _fork(2, status: SessionStatus.inProgress);
      final waiting = _fork(3, status: SessionStatus.inputNeeded);

      expect(forkDropdownLabel([idle, running], null), 'Forks (2)');
      expect(forkDropdownLabel([idle, running], idle), 'Fork 1');

      expect(forkDropdownIcon([idle], null), Icons.call_split);
      expect(forkDropdownIcon([idle, running], null), Icons.more_horiz);
      expect(
        forkDropdownIcon([idle, running, waiting], null),
        Icons.front_hand_outlined,
      );
      expect(forkDropdownIcon([idle, waiting], idle), Icons.call_split);
    });

    test('readOnlyDropdownLabel and Icon reflect selection and status', () {
      final idle = _subagent(1);
      final running = _subagent(2, status: SessionStatus.inProgress);
      final waiting = _subagent(3, status: SessionStatus.inputNeeded);

      expect(readOnlyDropdownLabel([idle, running], null), 'Sub-agents (2)');
      expect(
        readOnlyDropdownLabel([idle, running], idle),
        'Delegate 1 (read-only)',
      );

      expect(readOnlyDropdownIcon([idle], null), Icons.smart_toy_outlined);
      expect(readOnlyDropdownIcon([idle, running], null), Icons.more_horiz);
      expect(
        readOnlyDropdownIcon([idle, running, waiting], null),
        Icons.front_hand_outlined,
      );
      expect(
        readOnlyDropdownIcon([idle, waiting], idle),
        Icons.smart_toy_outlined,
      );
    });
  });

  group('ChatSwitcher forks dropdown', () {
    testWidgets(
      'groups forks into a dropdown with active and newest forks at the top',
      (tester) async {
        final oldest = _fork(1, modifiedAt: '2026-12-13T00:01:00Z');
        final newest = _fork(2, modifiedAt: '2026-12-13T00:05:00Z');
        final active = _fork(
          3,
          modifiedAt: '2026-12-13T00:00:30Z',
          status: SessionStatus.inProgress,
        );
        String? selected;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 360,
                child: ChatSwitcher(
                  chats: [_mainChat, oldest, newest, active],
                  selected: _mainChat.resource,
                  onSelect: (c) => selected = c,
                ),
              ),
            ),
          ),
        );

        expect(find.widgetWithText(ChoiceChip, 'Main'), findsOneWidget);
        expect(find.byType(ChoiceChip), findsOneWidget);
        expect(find.text('Forks (3)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byTooltip('Forks'));
        await tester.pumpAndSettle();

        final activeY = tester.getTopLeft(find.text('Fork 3')).dy;
        final newestY = tester.getTopLeft(find.text('Fork 2')).dy;
        final oldestY = tester.getTopLeft(find.text('Fork 1')).dy;
        expect(activeY, lessThan(newestY));
        expect(newestY, lessThan(oldestY));

        await tester.tap(find.text('Fork 2'));
        await tester.pumpAndSettle();

        expect(selected, newest.resource);
      },
    );

    testWidgets(
      'shows selected fork in dropdown and supports rename and detach actions',
      (tester) async {
        final fork = _fork(1, movable: true);
        (String, String)? renamed;
        String? detached;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ChatSwitcher(
                chats: [_mainChat, fork],
                selected: fork.resource,
                onSelect: (_) {},
                onRename: (c, title) => renamed = (c, title),
                onDetach: (c) => detached = c,
              ),
            ),
          ),
        );

        expect(find.text('Fork 1'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, 'Main'), findsOneWidget);
        expect(find.byTooltip('Chat actions'), findsOneWidget);

        // Right-clicking the selected fork dropdown opens the context menu.
        await tester.tap(find.text('Fork 1'), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        expect(find.text('Rename…'), findsOneWidget);
        expect(find.text('Detach to new session'), findsOneWidget);

        await tester.tap(find.text('Rename…'));
        await tester.pumpAndSettle();
        expect(renamed, (fork.resource, 'Fork 1'));
        expect(detached, isNull);
      },
    );

    testWidgets('hides forks dropdown when there are no forks', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatSwitcher(
              chats: const [_mainChat, _sideChat],
              selected: _mainChat.resource,
              onSelect: (_) {},
            ),
          ),
        ),
      );

      expect(find.byTooltip('Forks'), findsNothing);
      expect(find.byTooltip('Sub-agents'), findsNothing);
      expect(find.byType(ChoiceChip), findsNWidgets(2));
    });
  });

  group('ChatSwitcher read-only dropdown', () {
    testWidgets(
      'groups many read-only sub-agents into a dropdown without overflowing',
      (tester) async {
        final subagents = [for (var i = 1; i <= 12; i++) _subagent(i)];
        String? selected;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 360,
                child: ChatSwitcher(
                  chats: [_mainChat, ...subagents],
                  selected: _mainChat.resource,
                  onSelect: (c) => selected = c,
                ),
              ),
            ),
          ),
        );

        expect(find.widgetWithText(ChoiceChip, 'Main'), findsOneWidget);
        expect(find.byType(ChoiceChip), findsOneWidget);
        expect(find.text('Sub-agents (12)'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byTooltip('Sub-agents'));
        await tester.pumpAndSettle();

        expect(find.text('Delegate 1 (read-only)'), findsOneWidget);
        await tester.tap(find.text('Delegate 3 (read-only)'));
        await tester.pumpAndSettle();

        expect(selected, 'ahp-chat:/sub-3');
      },
    );

    testWidgets(
      'shows selected read-only sub-agent in dropdown while keeping interactive chips',
      (tester) async {
        final subagents = [_subagent(1), _subagent(2)];
        String? selected;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ChatSwitcher(
                chats: [_mainChat, ...subagents],
                selected: subagents[1].resource,
                onSelect: (c) => selected = c,
              ),
            ),
          ),
        );

        expect(find.text('Delegate 2 (read-only)'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, 'Main'), findsOneWidget);

        await tester.tap(find.widgetWithText(ChoiceChip, 'Main'));
        await tester.pumpAndSettle();
        expect(selected, _mainChat.resource);
      },
    );

    testWidgets('hides dropdown when there are no read-only chats', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatSwitcher(
              chats: const [_mainChat, _forkChat],
              selected: _mainChat.resource,
              onSelect: (_) {},
            ),
          ),
        ),
      );

      expect(find.byTooltip('Sub-agents'), findsNothing);
      expect(find.byTooltip('Forks'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsOneWidget);
    });

    testWidgets('renders only dropdown when all chats are read-only', (
      tester,
    ) async {
      final subagents = [_subagent(1), _subagent(2)];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatSwitcher(
              chats: subagents,
              selected: subagents[0].resource,
              onSelect: (_) {},
            ),
          ),
        ),
      );

      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('Delegate 1 (read-only)'), findsOneWidget);
    });
  });
}
