/// Tests for [ChatSwitcher] partitioning and the read-only sub-agents dropdown.
library;

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/session_detail/chat_switcher.dart';

const _mainChat = ChatSummary(
  resource: 'ahp-chat:/main',
  title: 'Main',
  status: SessionStatus.idle,
  modifiedAt: '2026-12-13T00:00:00Z',
);

const _forkChat = ChatSummary(
  resource: 'ahp-chat:/fork',
  title: 'Fork',
  status: SessionStatus.idle,
  modifiedAt: '2026-12-13T00:01:00Z',
  origin: ChatOriginFork(chat: 'ahp-chat:/main', turnId: 't1'),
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
    test('partitions interactive and read-only chats in catalogue order', () {
      final sub1 = _subagent(1);
      final sub2 = _subagent(2);
      final chats = [_mainChat, sub1, _forkChat, sub2];

      expect(isReadOnlyChat(_mainChat), isFalse);
      expect(isReadOnlyChat(sub1), isTrue);
      expect(interactiveChats(chats), [_mainChat, _forkChat]);
      expect(readOnlyChats(chats), [sub1, sub2]);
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
      expect(find.byType(ChoiceChip), findsNWidgets(2));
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
