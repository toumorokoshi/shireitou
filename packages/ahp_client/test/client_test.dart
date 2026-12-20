import 'dart:async';

import 'package:ahp_client/ahp_client.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

const _summaryJson = <String, Object?>{
  'resource': 'pi:/a',
  'provider': 'pi',
  'title': 'first',
  'status': 33,
  'createdAt': '2026-01-01T00:00:00Z',
  'modifiedAt': '2026-01-01T00:00:00Z',
};

const _initializeResult = <String, Object?>{
  'protocolVersion': '1.0.0',
  'serverSeq': 5,
  'serverInfo': {'name': 'fake-host'},
  'snapshots': [
    {
      'resource': 'ahp-root://',
      'state': {'agents': <Object?>[], 'activeSessions': 0},
      'fromSeq': 5,
    },
  ],
};

const _sessionState = <String, Object?>{
  'provider': 'pi',
  'title': 'first',
  'status': 1,
  'lifecycle': 'ready',
  'activeClients': <Object?>[],
  'chats': [
    {
      'resource': 'ahp-chat:/a',
      'title': 'first',
      'status': 1,
      'modifiedAt': '2026-01-01T00:00:00Z',
    },
  ],
};

const _chatState = <String, Object?>{
  'resource': 'ahp-chat:/a',
  'title': 'first',
  'status': 33,
  'modifiedAt': '2026-01-01T00:00:00Z',
  'turns': <Object?>[],
};

const _snapshots = <String, Object?>{
  'pi:/a': {'resource': 'pi:/a', 'state': _sessionState, 'fromSeq': 5},
  'ahp-chat:/a': {'resource': 'ahp-chat:/a', 'state': _chatState, 'fromSeq': 5},
};

/// An in-memory AHP host. Each connection gets a fresh host-side [Peer].
class FakeHost {
  /// Requests received, as (method, params).
  final requests = <(String, JsonMap)>[];

  /// Host-side peers, one per connection.
  final peers = <Peer>[];

  /// Overrides the `initialize` handler.
  Object? Function(JsonMap params)? onInitialize;

  /// Overrides the `reconnect` handler.
  Object? Function(JsonMap params)? onReconnect;

  /// Overrides the `ping` handler; return a never-completing future to
  /// simulate a dead socket.
  Object? Function()? onPing;

  /// Overrides the `subscribe` snapshot per channel.
  Object? Function(String channel)? onSubscribe;

  /// Handles `fetchTurns` requests.
  Object? Function(JsonMap params)? onFetchTurns;

  /// While set, connections are refused as if nothing listened.
  bool down = false;

  /// While set, opening a connection never completes.
  bool hangOnOpen = false;

  /// Connections attempted, including refused and hung ones.
  var opens = 0;

  Future<StreamChannel<String>> connect(Uri uri) async {
    opens++;
    if (down) {
      throw const ConnectionProblem(
        'Nothing is listening',
        'Connection refused',
      );
    }
    if (hangOnOpen) return Completer<StreamChannel<String>>().future;
    final controller = StreamChannelController<String>(sync: true);
    final peer = Peer(controller.foreign);
    const methods = [
      'initialize',
      'reconnect',
      'listSessions',
      'ping',
      'subscribe',
      'fetchTurns',
      'createSession',
      'dispatchAction',
      'unsubscribe',
    ];
    for (final method in methods) {
      peer.registerMethod(method, (Parameters p) {
        final params = p.value as JsonMap;
        requests.add((method, params));
        return switch (method) {
          'initialize' => (onInitialize ?? (_) => _initializeResult)(params),
          'ping' => onPing?.call(),
          'reconnect' when onReconnect != null => onReconnect!(params),
          'reconnect' => {
            'type': 'replay',
            'actions': [
              {
                'channel': 'ahp-root://',
                'action': {
                  'type': 'root/activeSessionsChanged',
                  'activeSessions': 4,
                },
                'serverSeq': 9,
              },
            ],
            'missing': <Object?>[],
          },
          'listSessions' =>
            params['cursor'] == null
                ? {
                    'items': [_summaryJson],
                    'nextCursor': '1',
                  }
                : {
                    'items': [
                      {..._summaryJson, 'resource': 'pi:/b', 'title': 'second'},
                    ],
                  },
          'subscribe' => {
            'snapshot':
                onSubscribe?.call(params['channel']! as String) ??
                _snapshots[params['channel']],
          },
          'fetchTurns' => onFetchTurns?.call(params) ?? <String, Object?>{},
          'createSession' => () {
            // Older hosts list `ahp-session:/<id>` as `pi:/<id>`. Current
            // pi keeps the sent scheme; this still covers the alias.
            final id = (params['channel']! as String).split('/').last;
            Timer.run(
              () => peer.sendNotification('root/sessionAdded', {
                'channel': rootChannel,
                'summary': {..._summaryJson, 'resource': 'pi:/$id'},
              }),
            );
            return null;
          }(),
          _ => null,
        };
      });
    }
    unawaited(peer.listen());
    peers.add(peer);
    return controller.local;
  }
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

JsonMap _turnStarted(String id) => ChatTurnStartedAction(
  turnId: id,
  startedAt: '2026-01-01T00:00:00.000Z',
  message: userMessage('hi'),
).toJson();

void main() {
  late FakeHost host;
  late AhpClient client;

  AhpClient newClient({
    Duration pingInterval = Duration.zero,
    Duration pingTimeout = const Duration(seconds: 1),
    int pingMaxMisses = 2,
    Duration pendingActionTimeout = Duration.zero,
    Duration handshakeTimeout = const Duration(seconds: 5),
  }) => AhpClient(
    uri: Uri.parse('ws://fake'),
    clientId: 'test-client',
    connector: host.connect,
    pingInterval: pingInterval,
    pingTimeout: pingTimeout,
    pingMaxMisses: pingMaxMisses,
    pendingActionTimeout: pendingActionTimeout,
    handshakeTimeout: handshakeTimeout,
  );

  Future<HostState> next(ConnectionStatus status) =>
      client.states.firstWhere((s) => s.status == status);

  setUp(() {
    host = FakeHost();
    client = newClient();
  });

  tearDown(() => client.close());

  test('initialize offers versions and loads every catalogue page', () async {
    await client.connect();
    expect(client.state.status, ConnectionStatus.connected);
    final (method, params) = host.requests.first;
    expect(method, 'initialize');
    expect(params['protocolVersions'], offeredProtocolVersions);
    expect(params['clientId'], 'test-client');
    expect(params['initialSubscriptions'], [rootChannel]);
    expect(client.state.serverSeq, 5);
    expect(client.state.serverInfo?.name, 'fake-host');
    expect(client.state.sessions.keys, ['pi:/a', 'pi:/b']);
  });

  test('applies root notifications and actions', () async {
    await client.connect();
    final peer = host.peers.single;
    peer.sendNotification('root/sessionSummaryChanged', {
      'channel': rootChannel,
      'session': 'pi:/a',
      'changes': {'title': 'renamed'},
    });
    peer.sendNotification('action', {
      'channel': rootChannel,
      'action': {'type': 'root/activeSessionsChanged', 'activeSessions': 1},
      'serverSeq': 6,
    });
    peer.sendNotification('root/sessionRemoved', {
      'channel': rootChannel,
      'session': 'pi:/b',
    });
    await _settle();
    expect(client.state.sessions['pi:/a']!.title, 'renamed');
    expect(client.state.sessions.keys, ['pi:/a']);
    expect(client.state.root!.activeSessions, 1);
    expect(client.state.serverSeq, 6);
  });

  test('answers host ping requests', () async {
    await client.connect();
    expect(await host.peers.single.sendRequest('ping', {}), isNull);
  });

  test('reports an unsupported protocol version as failed', () async {
    host.onInitialize = (_) => throw RpcException(
      AhpErrorCodes.unsupportedProtocolVersion,
      'Unsupported protocol version',
      data: {
        'supportedVersions': ['2.0.0'],
      },
    );
    await client.connect();
    expect(client.state.status, ConnectionStatus.failed);
    expect(client.state.error, contains('host supports 2.0.0'));
  });

  test('reconnects with lastSeenServerSeq and applies the replay', () async {
    await client.connect();
    final reconnected = client.states.firstWhere(
      (s) => s.status == ConnectionStatus.connected,
    );
    await host.peers.single.close();
    await _settle();
    expect(client.state.status, ConnectionStatus.reconnecting);
    await reconnected;
    final (_, params) = host.requests.firstWhere((r) => r.$1 == 'reconnect');
    expect(params['lastSeenServerSeq'], 5);
    expect(params['subscriptions'], [rootChannel]);
    expect(client.state.root!.activeSessions, 4);
    expect(client.state.serverSeq, 9);
  });

  test('openSession subscribes to the session and its default chat', () async {
    await client.connect();
    final chat = await client.openSession('pi:/a');
    expect(chat, 'ahp-chat:/a');
    final subscribes = host.requests
        .where((r) => r.$1 == 'subscribe')
        .map((r) => r.$2)
        .toList();
    expect(subscribes.map((p) => p['channel']), ['pi:/a', 'ahp-chat:/a']);
    expect(subscribes[0].containsKey('view'), isFalse);
    expect(subscribes[1]['view'], {'turns': defaultChatTurnWindow});
    expect(client.state.sessionChannels['pi:/a']!.state.title, 'first');
    expect(client.state.chatChannels['ahp-chat:/a']!.state.turns, isEmpty);

    client.closeSession('pi:/a', chat);
    await _settle();
    expect(client.state.chatChannels, isEmpty);
    expect(client.state.sessionChannels, isEmpty);
    expect(host.requests.where((r) => r.$1 == 'unsubscribe'), hasLength(2));
  });

  test('loadAllTurns pages through every cursor until cleared', () async {
    host.onSubscribe = (channel) {
      if (channel != 'ahp-chat:/a') return null;
      return {
        'resource': channel,
        'state': {
          ..._chatState,
          'turns': [
            {
              'id': 't3',
              'state': 'complete',
              'message': {
                'text': 'three',
                'origin': {'kind': 'user'},
              },
            },
          ],
          'turnsNextCursor': 'c2',
        },
        'fromSeq': 1,
      };
    };
    final fetchCursors = <String?>[];
    host.onFetchTurns = (params) {
      final cursor = params['cursor'] as String?;
      fetchCursors.add(cursor);
      final peer = host.peers.single;
      if (cursor == 'c2') {
        peer.sendNotification('action', {
          'channel': 'ahp-chat:/a',
          'action': {
            'type': 'chat/turnsLoaded',
            'turns': [
              {
                'id': 't2',
                'state': 'complete',
                'message': {
                  'text': 'two',
                  'origin': {'kind': 'user'},
                },
              },
            ],
            'turnsNextCursor': 'c1',
          },
          'serverSeq': 2,
        });
      } else if (cursor == 'c1') {
        peer.sendNotification('action', {
          'channel': 'ahp-chat:/a',
          'action': {
            'type': 'chat/turnsLoaded',
            'turns': [
              {
                'id': 't1',
                'state': 'complete',
                'message': {
                  'text': 'one',
                  'origin': {'kind': 'user'},
                },
              },
            ],
          },
          'serverSeq': 3,
        });
      }
      return {};
    };

    await client.connect();
    await client.openSession('pi:/a');
    await client.loadAllTurns('ahp-chat:/a');

    expect(fetchCursors, ['c2', 'c1']);
    final chat = client.state.chatChannels['ahp-chat:/a']!.state;
    expect(chat.turns.map((t) => t.id), ['t1', 't2', 't3']);
    expect(chat.turnsNextCursor, isNull);
  });

  test(
    'closeSession holds a chat with background work until it ends',
    () async {
      await client.connect();
      final chat = await client.openSession('pi:/a');
      final peer = host.peers.single;
      peer.sendNotification('action', {
        'channel': 'ahp-chat:/a',
        'action': {
          'type': 'chat/backgroundWorkSet',
          'work': {
            'kind': 'shell',
            'id': 'w1',
            'label': 'npm test',
            'startedAt': '2026-01-01T00:00:00.000Z',
            'command': 'npm test',
          },
        },
        'serverSeq': 6,
      });
      await _settle();
      expect(sessionsWithBackgroundWork(client.state), {'pi:/a'});

      client.closeSession('pi:/a', chat);
      await _settle();
      expect(host.requests.where((r) => r.$1 == 'unsubscribe'), isEmpty);
      expect(sessionsWithBackgroundWork(client.state), {'pi:/a'});

      // Reopening and closing again does not hold a second subscription.
      await client.openSession('pi:/a');
      client.closeSession('pi:/a', chat);
      await _settle();
      expect(host.requests.where((r) => r.$1 == 'unsubscribe'), isEmpty);

      peer.sendNotification('action', {
        'channel': 'ahp-chat:/a',
        'action': {'type': 'chat/backgroundWorkRemoved', 'id': 'w1'},
        'serverSeq': 7,
      });
      await _settle();
      expect(
        host.requests
            .where((r) => r.$1 == 'unsubscribe')
            .map((r) => r.$2['channel']),
        unorderedEquals(['pi:/a', 'ahp-chat:/a']),
      );
      expect(client.state.chatChannels, isEmpty);
      expect(client.state.sessionChannels, isEmpty);
      expect(sessionsWithBackgroundWork(client.state), isEmpty);
    },
  );

  test('dispatch applies optimistically and the echo confirms it', () async {
    await client.connect();
    await client.openSession('pi:/a');
    final action = ChatTurnStartedAction(
      turnId: 't1',
      startedAt: '2026-01-01T00:00:00.000Z',
      message: userMessage('hi'),
    ).toJson();
    final seq = client.dispatch('ahp-chat:/a', action);
    final mirror = client.state.chatChannels['ahp-chat:/a']!;
    expect(mirror.state.activeTurn?.message.text, 'hi');
    expect(mirror.pending.single.clientSeq, seq);

    await _settle();
    final (_, params) = host.requests.lastWhere(
      (r) => r.$1 == 'dispatchAction',
    );
    expect(params['clientSeq'], seq);
    expect((params['action']! as JsonMap)['type'], 'chat/turnStarted');

    host.peers.single.sendNotification('action', {
      'channel': 'ahp-chat:/a',
      'action': action,
      'serverSeq': 6,
      'origin': {'clientId': 'test-client', 'clientSeq': seq},
    });
    await _settle();
    final confirmed = client.state.chatChannels['ahp-chat:/a']!;
    expect(confirmed.pending, isEmpty);
    expect(confirmed.confirmed.activeTurn?.id, 't1');
  });

  test('createSession returns the URI the host lists', () async {
    await client.connect();
    final session = await client.createSession(provider: 'pi');
    expect(session, startsWith('pi:/'));
    final (_, params) = host.requests.lastWhere((r) => r.$1 == 'createSession');
    expect(params['channel'], 'ahp-session:/${session.substring(4)}');
  });

  Future<void> dropAndReconnect() async {
    final reconnected = client.states.firstWhere(
      (s) => s.status == ConnectionStatus.connected,
    );
    await host.peers.last.close();
    await _settle();
    await reconnected;
  }

  test('a ping timeout drops the socket and reconnects', () async {
    client = newClient(
      pingInterval: const Duration(milliseconds: 10),
      pingTimeout: const Duration(milliseconds: 10),
    );
    await client.connect();
    host.onPing = () => Completer<void>().future;
    final reconnecting = client.states.firstWhere(
      (s) => s.status == ConnectionStatus.reconnecting,
    );
    await reconnecting;
    host.onPing = null;
    await client.states.firstWhere(
      (s) => s.status == ConnectionStatus.connected,
    );
    expect(host.requests.map((r) => r.$1), contains('reconnect'));
  });

  test('a reconnect the host never answers is abandoned and retried', () async {
    client = newClient(handshakeTimeout: const Duration(milliseconds: 50));
    await client.connect();
    host.onReconnect = (_) => Completer<void>().future;
    final reconnected = next(ConnectionStatus.connected);
    await host.peers.last.close();
    await client.states.firstWhere((s) => s.error != null);
    expect(client.state.status, ConnectionStatus.reconnecting);
    expect(client.state.error, contains('reconnect'));
    host.onReconnect = null;
    await reconnected;
    expect(host.requests.where((r) => r.$1 == 'reconnect'), hasLength(2));
  });

  test('a socket that never opens is abandoned and retried', () async {
    client = newClient(handshakeTimeout: const Duration(milliseconds: 50));
    await client.connect();
    host.hangOnOpen = true;
    final reconnected = next(ConnectionStatus.connected);
    await host.peers.last.close();
    await client.states.firstWhere((s) => s.error != null);
    expect(client.state.error, contains('opening the connection'));
    host.hangOnOpen = false;
    await reconnected;
    expect(host.opens, 3);
  });

  test('connect without retry fails when the host is down', () async {
    host.down = true;
    await client.connect();
    expect(client.state.status, ConnectionStatus.failed);
    expect(client.state.error, 'Nothing is listening');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(host.opens, 1);
  });

  test('connect with retry keeps trying until the host is up', () async {
    host.down = true;
    await client.connect(retry: true);
    expect(client.state.status, ConnectionStatus.reconnecting);
    expect(client.state.error, 'Nothing is listening');
    host.down = false;
    await next(ConnectionStatus.connected);
    expect(client.state.error, isNull);
    // It never initialized, so it initializes instead of resuming.
    expect(host.requests.map((r) => r.$1), contains('initialize'));
    expect(host.requests.map((r) => r.$1), isNot(contains('reconnect')));
    expect(client.state.sessions.keys, ['pi:/a', 'pi:/b']);
  });

  test('connect with retry stops on an error retrying cannot fix', () async {
    host.onInitialize = (_) => throw RpcException(
      AhpErrorCodes.unsupportedProtocolVersion,
      'Unsupported protocol version',
      data: {
        'supportedVersions': ['2.0.0'],
      },
    );
    await client.connect(retry: true);
    expect(client.state.status, ConnectionStatus.failed);
    await client.close();

    // Also when the host comes up mid-retry and answers with one.
    client = newClient();
    host.down = true;
    await client.connect(retry: true);
    host.down = false;
    await next(ConnectionStatus.failed);
    expect(client.state.error, contains('host supports 2.0.0'));
  });

  test('checkConnection skips the reconnect backoff', () async {
    host.down = true;
    await client.connect(retry: true);
    host.down = false;
    client.checkConnection();
    await next(ConnectionStatus.connected)
        .timeout(const Duration(milliseconds: 300));
  });

  test(
    'forceReconnect skips reconnect backoff and reconnects immediately',
    () async {
      host.down = true;
      await client.connect(retry: true);
      host.down = false;
      client.forceReconnect();
      await next(ConnectionStatus.connected)
          .timeout(const Duration(milliseconds: 300));
    },
  );

  test(
    'forceReconnect drops a connected socket and resumes with reconnect',
    () async {
      await client.connect();
      expect(client.state.status, ConnectionStatus.connected);
      client.forceReconnect();
      await next(ConnectionStatus.connected)
          .timeout(const Duration(milliseconds: 300));
      expect(host.requests.map((r) => r.$1), contains('reconnect'));
    },
  );

  test('close stops a connect retry', () async {
    host.down = true;
    await client.connect(retry: true);
    await client.close();
    expect(client.state.status, ConnectionStatus.disconnected);
    host.down = false;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(host.opens, 1);
    expect(client.state.status, ConnectionStatus.disconnected);
  });

  test('answered pings, even with an error, keep the connection', () async {
    client = newClient(
      pingInterval: const Duration(milliseconds: 5),
      pingTimeout: const Duration(milliseconds: 50),
    );
    await client.connect();
    host.onPing = () => throw RpcException.methodNotFound('ping');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(client.state.status, ConnectionStatus.connected);
    expect(host.requests.where((r) => r.$1 == 'ping'), isNotEmpty);
    expect(host.requests.map((r) => r.$1), isNot(contains('reconnect')));
  });

  test('missing channels are dropped and reported', () async {
    await client.connect();
    await client.openSession('pi:/a');
    host.onReconnect = (_) => {
      'type': 'replay',
      'actions': <Object?>[],
      'missing': ['pi:/a', 'ahp-chat:/a'],
    };
    await dropAndReconnect();
    expect(client.state.missingChannels, {'pi:/a', 'ahp-chat:/a'});
    expect(client.state.sessionChannels, isEmpty);
    expect(client.state.chatChannels, isEmpty);

    // Releasing a missing channel sends nothing; subscribing again clears
    // it.
    client.closeSession('pi:/a', 'ahp-chat:/a');
    await _settle();
    expect(host.requests.where((r) => r.$1 == 'unsubscribe'), isEmpty);
    await client.openSession('pi:/a');
    expect(client.state.missingChannels, isEmpty);

    // The next reconnect no longer asks for channels it dropped... until
    // they were subscribed again.
    host.onReconnect = null;
    await dropAndReconnect();
    final (_, params) = host.requests.lastWhere((r) => r.$1 == 'reconnect');
    expect(params['subscriptions'], [rootChannel, 'pi:/a', 'ahp-chat:/a']);
  });

  test(
    'after a host restart, channels it has no snapshot for are missing',
    () async {
      await client.connect();
      await client.openSession('pi:/a');
      host.onReconnect = (_) =>
          throw RpcException(AhpErrorCodes.notFound, 'unknown client');
      await dropAndReconnect();
      expect(host.requests.where((r) => r.$1 == 'initialize'), hasLength(2));
      expect(client.state.missingChannels, {'pi:/a', 'ahp-chat:/a'});
      expect(client.state.sessionChannels, isEmpty);
    },
  );

  test('an unknown reconnect result kind falls back to initialize', () async {
    await client.connect();
    await client.openSession('pi:/a');
    host.onReconnect = (_) => {'type': 'somethingNew'};
    await dropAndReconnect();
    expect(host.requests.where((r) => r.$1 == 'initialize'), hasLength(2));
    expect(client.state.status, ConnectionStatus.connected);
  });

  test('a reconnect replay rolls back actions the host never got', () async {
    await client.connect();
    await client.openSession('pi:/a');
    final failures = <ActionFailure>[];
    client.failures.listen(failures.add);
    final echoed = client.dispatch('ahp-chat:/a', _turnStarted('t1'));
    final lost = client.dispatch(
      'pi:/a',
      SessionIsArchivedChangedAction(isArchived: true).toJson(),
    );
    host.onReconnect = (_) => {
      'type': 'replay',
      'actions': [
        {
          'channel': 'ahp-chat:/a',
          'action': _turnStarted('t1'),
          'serverSeq': 6,
          'origin': {'clientId': 'test-client', 'clientSeq': echoed},
        },
      ],
    };
    await dropAndReconnect();
    await _settle();
    expect(
      client.state.chatChannels['ahp-chat:/a']!.confirmed.activeTurn?.id,
      't1',
    );
    expect(client.state.sessionChannels['pi:/a']!.pending, isEmpty);
    expect(
      client.state.sessionChannels['pi:/a']!.state.status.isArchivedFlag,
      isFalse,
    );
    expect(failures.single.clientSeq, lost);
    expect(failures.single.kind, ActionFailureKind.connectionLost);
  });

  test('a reconnect snapshot reports pending actions it replaces', () async {
    await client.connect();
    await client.openSession('pi:/a');
    final failures = <ActionFailure>[];
    client.failures.listen(failures.add);
    client.dispatch('ahp-chat:/a', _turnStarted('t1'));
    host.onReconnect = (_) => {
      'type': 'snapshot',
      'snapshots': [_snapshots['ahp-chat:/a'], _snapshots['pi:/a']],
    };
    await dropAndReconnect();
    await _settle();
    final chat = client.state.chatChannels['ahp-chat:/a']!;
    expect(chat.pending, isEmpty);
    expect(chat.state.activeTurn, isNull);
    expect(failures.single.kind, ActionFailureKind.connectionLost);
  });

  test('an action the host never echoes times out and rolls back', () async {
    client = newClient(pendingActionTimeout: const Duration(milliseconds: 10));
    await client.connect();
    await client.openSession('pi:/a');
    final failure = client.failures.first;
    final seq = client.dispatch('ahp-chat:/a', _turnStarted('t1'));
    expect(
      client.state.chatChannels['ahp-chat:/a']!.state.activeTurn,
      isNotNull,
    );
    final failed = await failure;
    expect(failed.clientSeq, seq);
    expect(failed.kind, ActionFailureKind.timedOut);
    final chat = client.state.chatChannels['ahp-chat:/a']!;
    expect(chat.pending, isEmpty);
    expect(chat.state.activeTurn, isNull);
  });

  test('host rejections are reported as failures', () async {
    await client.connect();
    await client.openSession('pi:/a');
    final failure = client.failures.first;
    final seq = client.dispatch('ahp-chat:/a', _turnStarted('t1'));
    host.peers.single.sendNotification('action', {
      'channel': 'ahp-chat:/a',
      'action': _turnStarted('t1'),
      'serverSeq': 6,
      'origin': {'clientId': 'test-client', 'clientSeq': seq},
      'rejectionReason': 'busy',
    });
    final failed = await failure;
    expect(failed.kind, ActionFailureKind.rejected);
    expect(failed.reason, 'busy');
  });

  group('protocol 0.9.0', () {
    setUp(() {
      host.onInitialize = (_) => {
        ..._initializeResult,
        'protocolVersion': '0.9.0',
      };
    });

    test('dispatch refuses actions 0.9.0 does not know', () async {
      await client.connect();
      await client.openSession('pi:/a');
      expect(client.state.protocolVersion, '0.9.0');
      expect(
        () => client.dispatch('ahp-chat:/a', {
          'type': 'chat/isArchivedChanged',
          'isArchived': true,
        }),
        throwsA(isA<UnsupportedActionError>()),
      );
      expect(client.state.chatChannels['ahp-chat:/a']!.pending, isEmpty);
      client.dispatch('ahp-chat:/a', _turnStarted('t1'));
    });

    test('actions 0.9.0 does not know are ignored', () async {
      await client.connect();
      await client.openSession('pi:/a');
      final before = client.state.chatChannels['ahp-chat:/a'];
      host.peers.single.sendNotification('action', {
        'channel': 'ahp-chat:/a',
        'action': {'type': 'chat/movableChanged', 'movable': true},
        'serverSeq': 7,
      });
      await _settle();
      expect(client.state.chatChannels['ahp-chat:/a'], same(before));
      expect(client.state.serverSeq, 7);
    });
  });

  group('link health and liveness', () {
    test(
      'a ping timeout does not drop the socket while inbound traffic arrives',
      () async {
        client = newClient(
          pingInterval: const Duration(milliseconds: 25),
          pingTimeout: const Duration(milliseconds: 25),
          pingMaxMisses: 1,
        );
        var pingCount = 0;
        host.onPing = () {
          pingCount++;
          // Simulate inbound streaming traffic arriving while the ping
          // response is head-of-line blocked.
          Timer(const Duration(milliseconds: 5), () {
            if (host.peers.isNotEmpty) {
              host.peers.last.sendNotification('action', {
                'channel': rootChannel,
                'action': RootActiveSessionsChangedAction(
                  activeSessions: pingCount,
                ).toJson(),
                'serverSeq': 5 + pingCount,
              });
            }
          });
          return Completer<void>().future;
        };
        await client.connect();
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(pingCount, greaterThanOrEqualTo(2));
        expect(client.state.status, ConnectionStatus.connected);
        expect(host.opens, 1);
      },
    );

    test(
      'requires pingMaxMisses consecutive silent timeouts before reconnecting',
      () async {
        client = newClient(
          pingInterval: const Duration(milliseconds: 20),
          pingTimeout: const Duration(milliseconds: 15),
          pingMaxMisses: 2,
        );
        var pingCount = 0;
        host.onPing = () {
          pingCount++;
          // First ping times out silently, second succeeds.
          if (pingCount == 1) return Completer<void>().future;
          return null;
        };
        await client.connect();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(pingCount, greaterThanOrEqualTo(2));
        expect(client.state.status, ConnectionStatus.connected);
        expect(host.opens, 1);
      },
    );

    test(
      'measures smoothed RTT into HostState.latencyMs and clears on close',
      () async {
        client = newClient(
          pingInterval: const Duration(milliseconds: 20),
          pingTimeout: const Duration(seconds: 1),
        );
        host.onPing = () =>
            Future<void>.delayed(const Duration(milliseconds: 30));
        await client.connect();
        final withLatency = await client.states.firstWhere(
          (s) => s.latencyMs != null,
        );
        expect(withLatency.latencyMs, greaterThanOrEqualTo(15));
        await client.close();
        expect(client.state.latencyMs, isNull);
      },
    );

    test(
      'decodes large inbound frames off-isolate while preserving message order',
      () async {
        await client.connect();
        final bigTitle = 'x' * (largeJsonFrameThreshold + 1024);
        host.onSubscribe = (channel) => {
          'resource': channel,
          'state': channel == 'pi:/a'
              ? {..._sessionState, 'title': bigTitle}
              : _chatState,
          'fromSeq': 5,
        };
        await client.openSession('pi:/a');
        expect(client.state.sessionChannels['pi:/a']!.state.title, bigTitle);
      },
    );

    test('subscribe while disconnected does not leak refcounts and recovers after connect', () async {
      await expectLater(
        client.openSession('pi:/a'),
        throwsA(isA<StateError>()),
      );
      await client.connect();
      final chat = await client.openSession('pi:/a');
      expect(chat, 'ahp-chat:/a');
      expect(client.state.sessionChannels['pi:/a'], isNotNull);
      expect(client.state.chatChannels['ahp-chat:/a'], isNotNull);
    });

    test('failed subscribe and partial openSession roll back refcounts so retry succeeds', () async {
      await client.connect();
      var failChat = true;
      host.onSubscribe = (channel) {
        if (channel == 'ahp-chat:/a' && failChat) {
          throw RpcException(-32000, 'transient failure');
        }
        return _snapshots[channel];
      };

      await expectLater(
        client.openSession('pi:/a'),
        throwsA(isA<RpcException>()),
      );
      // Session refcount was rolled back when chat subscribe failed.
      expect(client.state.sessionChannels.containsKey('pi:/a'), isFalse);
      expect(client.state.chatChannels.containsKey('ahp-chat:/a'), isFalse);

      failChat = false;
      final chat = await client.openSession('pi:/a');
      expect(chat, 'ahp-chat:/a');
      expect(client.state.sessionChannels['pi:/a'], isNotNull);
      expect(client.state.chatChannels['ahp-chat:/a'], isNotNull);

      // Live action envelopes now update the mirrored chat.
      host.peers.single.sendNotification('action', {
        'channel': 'ahp-chat:/a',
        'action': _turnStarted('t-after-retry'),
        'serverSeq': 10,
      });
      await _settle();
      expect(
        client.state.chatChannels['ahp-chat:/a']!.state.activeTurn?.id,
        't-after-retry',
      );
    });

    test('applyReconnectResult mirrors snapshots using channelKinds when unmirrored', () {
      const initial = HostState(status: ConnectionStatus.reconnecting);
      final next = applyReconnectResult(
        initial,
        ReconnectSnapshotResult(
          snapshots: [
            Snapshot.fromJson(_snapshots['pi:/a']! as Map<String, Object?>),
            Snapshot.fromJson(
              _snapshots['ahp-chat:/a']! as Map<String, Object?>,
            ),
          ],
        ),
        clientId: 'test-client',
        channelKinds: const {
          'pi:/a': ChannelKind.session,
          'ahp-chat:/a': ChannelKind.chat,
        },
      );
      expect(next.sessionChannels['pi:/a'], isNotNull);
      expect(next.chatChannels['ahp-chat:/a'], isNotNull);
    });

    test('checkConnection(fast: true) reconnects on a single missed ping even with a slow ping in flight', () async {
      client = newClient(
        pingInterval: const Duration(milliseconds: 25),
        pingTimeout: const Duration(milliseconds: 40),
        pingMaxMisses: 2,
      );
      var dropPings = false;
      host.onPing = () => dropPings ? Completer<void>().future : null;
      await client.connect();
      expect(host.opens, 1);

      // Start a hung regular ping, then trigger a fast wake probe.
      dropPings = true;
      client.checkConnection();
      client.checkConnection(fast: true);

      // Fast wake probe reconnects on a single miss without waiting for
      // pingMaxMisses (2).
      dropPings = false;
      await client.states.firstWhere(
        (s) => s.status == ConnectionStatus.reconnecting,
      );
      await client.states.firstWhere(
        (s) => s.status == ConnectionStatus.connected,
      );
      expect(host.opens, 2);
    });
  });
}
