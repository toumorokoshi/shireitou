import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/channels.dart';
import 'package:shireitou/src/host_connection.dart';
import 'package:shireitou/src/offline_outbox.dart';
import 'package:shireitou/src/prefs.dart';
import 'package:shireitou/src/screens/sessions_screen.dart';
import 'package:shireitou/src/session_cache.dart';
import 'package:shireitou/src/session_detail/session_detail_view.dart';
import 'package:shireitou/src/theme/app_theme.dart';

import 'fake_connection.dart';
import 'fixtures.dart';

class _FlakyOpenConnection extends FakeHostConnection {
  _FlakyOpenConnection(super.initial, {this.failOpen = true});

  bool failOpen;
  int openCalls = 0;

  @override
  Future<String?> openSession(String session) async {
    openCalls++;
    if (failOpen) throw StateError('not connected');
    return super.openSession(session);
  }
}

class _FlakySubscribeConnection extends FakeHostConnection {
  _FlakySubscribeConnection(super.initial, {this.failSubscribe = true});

  bool failSubscribe;

  @override
  Future<void> subscribe(
    String channel,
    ChannelKind kind, {
    SubscribeView? view,
  }) async {
    if (failSubscribe) throw StateError('offline');
    return super.subscribe(channel, kind, view: view);
  }
}

void main() {
  testWidgets(
    'SessionDetailView shows cached view + offline banner while offline and auto-retries openSession on reconnect',
    (tester) async {
      final initialState = HostState(
        status: ConnectionStatus.reconnecting,
        sessions: catalogueFromSummaries([session('1', title: 'Offline task')]),
      );
      final connection = _FlakyOpenConnection(initialState, failOpen: true);
      connection.sessionCache.remember(
        'pi:/1',
        CachedSession(
          session: const SessionState(
            provider: 'pi',
            title: 'Offline task',
            status: SessionStatus.idle,
            lifecycle: SessionLifecycle.ready,
            activeClients: [],
            defaultChat: 'ahp-chat:/1',
            chats: [
              ChatSummary(
                resource: 'ahp-chat:/1',
                title: 'Main',
                status: SessionStatus.idle,
                modifiedAt: '2026-12-01T00:00:00Z',
              ),
            ],
          ),
          defaultChat: 'ahp-chat:/1',
          chats: {'ahp-chat:/1': chatFixture(active: false)},
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...hostOverrides(connection: connection),
            prefsStoreProvider.overrideWithValue(MemoryPrefsStore()),
          ],
          child: MaterialApp(
            theme: buildTheme(defaultTheme(Brightness.dark)),
            home: HostScope(
              host: testHost.key,
              child: const Scaffold(body: SessionDetailView(session: 'pi:/1')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // First open failed while offline, yet cached content and banner show.
      expect(connection.openCalls, 1);
      expect(find.textContaining('Could not open'), findsNothing);
      expect(
        find.textContaining('Offline — showing cached view'),
        findsOneWidget,
      );

      // Reconnecting automatically triggers openSession again and clears banner.
      connection.failOpen = false;
      connection.emit(
        initialState.copyWith(
          status: ConnectionStatus.connected,
          sessionChannels: {
            'pi:/1': ChannelMirror.snapshot(
              connection.sessionCache.peek('pi:/1')!.session,
            ),
          },
          chatChannels: {
            'ahp-chat:/1': ChannelMirror.snapshot(chatFixture(active: false)),
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(connection.openCalls, 2);
      expect(
        find.textContaining('Offline — showing cached view'),
        findsNothing,
      );
    },
  );

  testWidgets('ChannelSubscriber retries subscribe when host reconnects', (
    tester,
  ) async {
    final conn = _FlakySubscribeConnection(
      const HostState(status: ConnectionStatus.reconnecting),
      failSubscribe: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: hostOverrides(connection: conn),
        child: MaterialApp(
          home: HostScope(
            host: testHost.key,
            child: ChannelSubscriber(
              channel: 'ahp-chat:/2',
              kind: ChannelKind.chat,
              builder: (_, failed) => Text(failed ? 'failed' : 'ok'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('failed'), findsOneWidget);
    expect(conn.subscribed, isEmpty);

    conn.failSubscribe = false;
    conn.emit(const HostState(status: ConnectionStatus.connected));
    await tester.pumpAndSettle();
    expect(find.text('ok'), findsOneWidget);
    expect(conn.subscribed, ['ahp-chat:/2']);
  });

  testWidgets(
    'SessionsScreen displays slow-link indicator only above threshold',
    (tester) async {
      final initialState = HostState(
        status: ConnectionStatus.connected,
        latencyMs: 750,
        sessions: catalogueFromSummaries([session('1', title: 'Check link')]),
      );
      final conn = FakeHostConnection(initialState);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...hostOverrides(connection: conn),
            prefsStoreProvider.overrideWithValue(MemoryPrefsStore()),
          ],
          child: MaterialApp(
            theme: buildTheme(defaultTheme(Brightness.dark)),
            home: const SessionsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Slow link · 750 ms'), findsOneWidget);

      conn.emit(initialState.copyWith(latencyMs: 120));
      await tester.pumpAndSettle();
      expect(find.textContaining('Slow link'), findsNothing);
    },
  );

  testWidgets(
    'Offline action dispatch queues in offlineOutboxProvider and flushes',
    (tester) async {
      final initialState = HostState(
        status: ConnectionStatus.reconnecting,
        sessions: catalogueFromSummaries([
          session('1', title: 'Queue archive'),
        ]),
        sessionChannels: {
          'pi:/1': const ChannelMirror.snapshot(
            SessionState(
              provider: 'pi',
              title: 'Queue archive',
              status: SessionStatus.idle,
              lifecycle: SessionLifecycle.ready,
              activeClients: [],
              defaultChat: 'ahp-chat:/1',
              chats: [
                ChatSummary(
                  resource: 'ahp-chat:/1',
                  title: 'Main',
                  status: SessionStatus.idle,
                  modifiedAt: '2026-12-01T00:00:00Z',
                ),
              ],
            ),
          ),
        },
        chatChannels: {'ahp-chat:/1': ChannelMirror.snapshot(chatFixture())},
      );
      final conn = FakeHostConnection(initialState);

      final container = ProviderContainer(
        overrides: [
          ...hostOverrides(connection: conn),
          prefsStoreProvider.overrideWithValue(MemoryPrefsStore()),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(defaultTheme(Brightness.dark)),
            home: HostScope(
              host: testHost.key,
              child: const Scaffold(body: SessionDetailView(session: 'pi:/1')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Stop while offline: queues chat/turnCancelled in offline outbox.
      await tester.tap(find.byTooltip('Stop'));
      await tester.pumpAndSettle();

      expect(conn.dispatched, isEmpty);
      expect(
        container
            .read(offlineOutboxProvider(testHost.key))
            .map((e) => e.action['type']),
        ['chat/turnCancelled'],
      );

      // Reconnect flushes the queued stop action.
      conn.emit(initialState.copyWith(status: ConnectionStatus.connected));
      await tester.pumpAndSettle();

      expect(container.read(offlineOutboxProvider(testHost.key)), isEmpty);
      expect(conn.types, contains('chat/turnCancelled'));
    },
  );
}
