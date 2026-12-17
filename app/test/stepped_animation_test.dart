import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/app.dart';
import 'package:shireitou/src/host_connection.dart';
import 'package:shireitou/src/hosts/open_hosts.dart';
import 'package:shireitou/src/hosts/saved_hosts.dart';
import 'package:shireitou/src/session_detail/timeline_parts.dart';
import 'package:shireitou/src/stepped_animation.dart';

import 'fake_connection.dart';
import 'fixtures.dart';

void main() {
  group('stepped animation math', () {
    test('steppedRadialSpokeOpacity highlights the leading spoke with a '
        'fading clockwise tail', () {
      expect(steppedRadialSpokeOpacity(0, 0), closeTo(1.0, 1e-9));
      expect(steppedRadialSpokeOpacity(1, 0), closeTo(0.18, 1e-9));
      expect(
        steppedRadialSpokeOpacity(7, 0),
        greaterThan(steppedRadialSpokeOpacity(6, 0)),
      );
      // Wraps cleanly across full revolutions and negative ticks.
      expect(
        steppedRadialSpokeOpacity(3, 3),
        closeTo(steppedRadialSpokeOpacity(3, 11), 1e-9),
      );
      expect(steppedRadialSpokeOpacity(7, -1), closeTo(1.0, 1e-9));
    });

    test('progressiveDotOpacity cycles 1 → 2 → 3 → 0 lit dots', () {
      List<bool> litAt(int tick) => [
        for (var i = 0; i < 3; i++) progressiveDotOpacity(i, tick) == 1.0,
      ];

      expect(litAt(0), [true, false, false]);
      expect(litAt(1), [true, true, false]);
      expect(litAt(2), [true, true, true]);
      expect(litAt(3), [false, false, false]);
      expect(litAt(4), [true, false, false]);
      expect(litAt(-1), [false, false, false]);
    });
  });

  group('SteppedClock', () {
    testWidgets('starts timer only while listeners are attached', (
      tester,
    ) async {
      final clock = SteppedClock(interval: const Duration(milliseconds: 100));
      addTearDown(clock.dispose);
      expect(clock.active, isFalse);

      var ticks = 0;
      void listener() => ticks++;
      clock.addListener(listener);
      expect(clock.active, isTrue);

      await tester.pump(const Duration(milliseconds: 250));
      expect(ticks, 2);
      expect(clock.tick, 2);

      clock.removeListener(listener);
      expect(clock.active, isFalse);

      await tester.pump(const Duration(milliseconds: 250));
      expect(ticks, 2);
    });

    testWidgets('SteppedSpinner detaches when TickerMode is disabled', (
      tester,
    ) async {
      final clock = SteppedClock(interval: const Duration(milliseconds: 100));
      addTearDown(clock.dispose);

      Widget tree({required bool tickersEnabled}) => MaterialApp(
        home: TickerMode(
          enabled: tickersEnabled,
          child: Scaffold(body: SteppedSpinner(clock: clock)),
        ),
      );

      await tester.pumpWidget(tree(tickersEnabled: true));
      expect(clock.active, isTrue);

      await tester.pump(const Duration(milliseconds: 150));
      final tickBeforePause = clock.tick;
      expect(tickBeforePause, greaterThan(0));

      await tester.pumpWidget(tree(tickersEnabled: false));
      expect(clock.active, isFalse);

      await tester.pump(const Duration(milliseconds: 300));
      expect(clock.tick, tickBeforePause);

      await tester.pumpWidget(tree(tickersEnabled: true));
      expect(clock.active, isTrue);
    });

    testWidgets('SteppedSpinner detaches when SteppedAnimationScope is '
        'disabled', (tester) async {
      final clock = SteppedClock(interval: const Duration(milliseconds: 100));
      addTearDown(clock.dispose);

      Widget tree({required bool enabled}) => MaterialApp(
        home: SteppedAnimationScope(
          enabled: enabled,
          child: Scaffold(body: SteppedSpinner(clock: clock)),
        ),
      );

      await tester.pumpWidget(tree(enabled: true));
      expect(clock.active, isTrue);

      await tester.pump(const Duration(milliseconds: 150));
      final tickBeforePause = clock.tick;
      expect(tickBeforePause, greaterThan(0));

      await tester.pumpWidget(tree(enabled: false));
      expect(clock.active, isFalse);

      await tester.pump(const Duration(milliseconds: 300));
      expect(clock.tick, tickBeforePause);

      await tester.pumpWidget(tree(enabled: true));
      expect(clock.active, isTrue);
    });

    testWidgets('ShireitouApp pauses stepped animations when unfocused but '
        'still refreshes when a turn ends', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      final activeChat = reduceChat(
        reduceChat(
          chatFixture(active: false),
          ChatTurnStartedAction(
            turnId: 'turn-2',
            startedAt: '2026-10-01T00:01:00Z',
            message: userMessage('Fix login'),
          ),
        ),
        const ChatResponsePartAction(
          turnId: 'turn-2',
          part: MarkdownResponsePart(id: 'p-1', content: 'Working on it...'),
        ),
      );
      final initialState = HostState(
        status: ConnectionStatus.connected,
        serverInfo: const Implementation(name: 'pi-agent-host-protocol'),
        sessions: catalogueFromSummaries([
          session(
            '1',
            directory: 'file:///src/app',
            title: 'Fix login',
            status: 24,
          ),
        ]),
        chatChannels: {'ahp-chat:/1': ChannelMirror.snapshot(activeChat)},
      );
      final connection = FakeHostConnection(initialState);

      await tester.pumpWidget(
        ProviderScope(
          overrides: hostOverrides(connection: connection),
          child: const ShireitouApp(),
        ),
      );
      await tester.pump();

      // Open the working session.
      await tester.tap(find.text('Fix login'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(WorkingIndicatorRow), findsOneWidget);
      expect(sharedSteppedClock.active, isTrue);

      // Unfocus the window: stepped animations pause to save CPU.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(sharedSteppedClock.active, isFalse);

      // End the turn while the window is still unfocused: the UI must refresh
      // without waiting for focus.
      final completedChat = reduceChat(
        reduceChat(
          activeChat,
          const ChatDeltaAction(
            turnId: 'turn-2',
            partId: 'p-1',
            content: ' All done!',
          ),
        ),
        const ChatTurnCompleteAction(turnId: 'turn-2', duration: 250),
      );
      connection.emit(
        initialState.copyWith(
          sessions: catalogueFromSummaries([
            session('1', directory: 'file:///src/app', title: 'Fix login'),
          ]),
          chatChannels: {'ahp-chat:/1': ChannelMirror.snapshot(completedChat)},
        ),
      );
      await tester.pump();

      expect(find.byType(WorkingIndicatorRow), findsNothing);
      expect(find.byType(SteppedSpinner), findsNothing);
      expect(find.textContaining('All done!'), findsOneWidget);
    });

    testWidgets('SteppedSpinner detaches under reduced motion', (tester) async {
      final clock = SteppedClock(interval: const Duration(milliseconds: 100));
      addTearDown(clock.dispose);
      reduceMotion(tester);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SteppedSpinner(clock: clock)),
        ),
      );
      expect(clock.active, isFalse);
    });
  });

  group('isCoalescableChatUpdate', () {
    const baseState = HostState(status: ConnectionStatus.connected);
    HostState withChat(HostState base, ChatState chat, {int? latencyMs}) =>
        base.copyWith(
          latencyMs: latencyMs ?? base.latencyMs,
          chatChannels: {
            chat.resource: ChannelMirror<ChatState>.snapshot(chat),
          },
        );

    test('true for mid-turn markdown streaming delta', () {
      final before = reduceChat(
        chatFixture(active: true),
        const ChatResponsePartAction(
          turnId: 'turn-2',
          part: MarkdownResponsePart(id: 'p-1', content: 'hello'),
        ),
      );
      final after = reduceChat(
        before,
        const ChatDeltaAction(
          turnId: 'turn-2',
          partId: 'p-1',
          content: ' more',
        ),
      );
      final s1 = withChat(baseState, before);
      final s2 = withChat(s1, after);
      expect(isCoalescableChatUpdate(s1, s2), isTrue);
    });

    test('false when a turn completes', () {
      final before = chatFixture(active: true);
      final after = reduceChat(
        before,
        const ChatTurnCompleteAction(turnId: 'turn-2', duration: 100),
      );
      final s1 = withChat(baseState, before);
      final s2 = withChat(s1, after);
      expect(isCoalescableChatUpdate(s1, s2), isFalse);
    });

    test('false when a new tool call starts or changes status', () {
      final before = chatFixture(active: true);
      final started = reduceChat(
        before,
        const ChatToolCallStartAction(
          turnId: 'turn-2',
          toolCallId: 'tc-1',
          toolName: 'bash',
          displayName: 'Bash',
        ),
      );
      final s1 = withChat(baseState, before);
      final s2 = withChat(s1, started);
      expect(isCoalescableChatUpdate(s1, s2), isFalse);

      final ready = reduceChat(
        started,
        ChatToolCallReadyAction(
          turnId: 'turn-2',
          toolCallId: 'tc-1',
          invocationMessage: StringOrMarkdown.fromJson('Running bash'),
          confirmed: ToolCallConfirmationReason.notNeeded,
        ),
      );
      final s3 = withChat(s2, ready);
      expect(isCoalescableChatUpdate(s2, s3), isFalse);
    });

    test('false when latency or connection status changes', () {
      final before = reduceChat(
        chatFixture(active: true),
        const ChatResponsePartAction(
          turnId: 'turn-2',
          part: MarkdownResponsePart(id: 'p-1', content: 'hello'),
        ),
      );
      final after = reduceChat(
        before,
        const ChatDeltaAction(
          turnId: 'turn-2',
          partId: 'p-1',
          content: ' more',
        ),
      );
      final s1 = withChat(baseState, before, latencyMs: 20);
      final s2 = withChat(s1, after, latencyMs: 40);
      expect(isCoalescableChatUpdate(s1, s2), isFalse);
    });
  });

  group('latencyMs rebuild isolation', () {
    test('normal-link latency jitter does not invalidate hostInfos or '
        'allSessions', () async {
      final initial = HostState(
        status: ConnectionStatus.connected,
        latencyMs: 20,
        sessions: catalogueFromSummaries([session('s1')]),
      );
      const host = SavedHost(url: 'ws://host:1', token: '');
      final conn = FakeHostConnection(initial, host: host.key);
      final container = ProviderContainer(
        overrides: [
          openHostsProvider.overrideWith(() => _FixedOpenHosts([host])),
          hostConnectionProvider.overrideWith2(
            (String key) =>
                key == host.key ? conn : FakeHostConnection(initial, host: key),
          ),
        ],
      );
      addTearDown(container.dispose);

      var hostInfoRebuilds = 0;
      var allSessionsRebuilds = 0;
      container.listen(hostInfosProvider, (_, _) => hostInfoRebuilds++);
      container.listen(allSessionsProvider, (_, _) => allSessionsRebuilds++);

      // Fluctuations under the 500 ms high-latency threshold should not rebuild.
      conn.emit(initial.copyWith(latencyMs: 35));
      conn.emit(initial.copyWith(latencyMs: 120));
      await Future<void>.delayed(Duration.zero);
      expect(hostInfoRebuilds, 0);
      expect(allSessionsRebuilds, 0);

      // Crossing into high latency updates hostInfos (for the Slow link chip)
      // but still does not rebuild allSessionsProvider.
      conn.emit(initial.copyWith(latencyMs: 650));
      await Future<void>.delayed(Duration.zero);
      expect(hostInfoRebuilds, 1);
      expect(allSessionsRebuilds, 0);
    });
  });
}

class _FixedOpenHosts extends OpenHosts {
  _FixedOpenHosts(this._hosts);
  final List<SavedHost> _hosts;

  @override
  List<SavedHost> build() => _hosts;
}
