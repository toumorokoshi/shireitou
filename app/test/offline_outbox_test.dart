import 'package:ahp_client/ahp_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/offline_outbox.dart';
import 'package:shireitou/src/prefs.dart';

import 'fake_connection.dart';

class _DroppingFakeConnection extends FakeHostConnection {
  _DroppingFakeConnection(super.initial, {required this.failAfter});

  final int failAfter;

  @override
  int dispatch(String channel, JsonMap action) {
    if (dispatched.length >= failAfter) {
      throw StateError('disconnected');
    }
    return super.dispatch(channel, action);
  }
}

void main() {
  group('pure offline outbox helpers', () {
    test('identifies retryable action types', () {
      expect(
        isRetryableOutboxAction(
          SessionIsArchivedChangedAction(isArchived: true).toJson(),
        ),
        isTrue,
      );
      expect(
        isRetryableOutboxAction(const {'type': 'chat/toolCallConfirmed'}),
        isTrue,
      );
      expect(
        isRetryableOutboxAction(const {'type': 'chat/draftChanged'}),
        isFalse,
      );
      expect(
        isRetryableOutboxAction(const {'type': 'chat/turnStarted'}),
        isFalse,
      );
    });

    test(
      'enqueueOutboxAction coalesces archive and read toggles per channel',
      () {
        var queue = <QueuedAction>[];
        queue = enqueueOutboxAction(
          queue,
          QueuedAction(
            id: '1',
            channel: 'pi:/1',
            action: SessionIsArchivedChangedAction(isArchived: true).toJson(),
          ),
        );
        queue = enqueueOutboxAction(
          queue,
          QueuedAction(
            id: '2',
            channel: 'pi:/1',
            action: SessionIsReadChangedAction(isRead: true).toJson(),
          ),
        );
        queue = enqueueOutboxAction(
          queue,
          QueuedAction(
            id: '3',
            channel: 'pi:/1',
            action: SessionIsArchivedChangedAction(isArchived: false).toJson(),
          ),
        );
        expect(queue.map((e) => e.id), ['2', '3']);
        expect(queue.last.action['isArchived'], isFalse);
      },
    );

    test('JSON encode/decode round-trips and drops invalid entries', () {
      final original = [
        QueuedAction(
          id: 'a1',
          channel: 'pi:/1',
          action: SessionIsArchivedChangedAction(isArchived: true).toJson(),
          attempts: 1,
        ),
      ];
      final decoded = decodeQueuedActions(encodeQueuedActions(original));
      expect(decoded, hasLength(1));
      expect(decoded.single.id, 'a1');
      expect(decoded.single.channel, 'pi:/1');
      expect(decoded.single.attempts, 1);
      expect(decodeQueuedActions('not json'), isEmpty);
    });
  });

  group('OfflineOutboxNotifier', () {
    test(
      'persists queued actions across restarts and flushes on connect',
      () async {
        final prefs = MemoryPrefsStore();
        final conn1 = FakeHostConnection(
          const HostState(status: ConnectionStatus.reconnecting),
        );
        final c1 = ProviderContainer(
          overrides: [
            ...hostOverrides(connection: conn1),
            prefsStoreProvider.overrideWithValue(prefs),
          ],
        );
        addTearDown(c1.dispose);

        final outbox1 = c1.read(offlineOutboxProvider(testHost.key).notifier);
        expect(
          outbox1.enqueueIfRetryable(
            'pi:/1',
            SessionIsArchivedChangedAction(isArchived: true).toJson(),
          ),
          isTrue,
        );
        expect(
          outbox1.enqueueIfRetryable('ahp-chat:/1', const {
            'type': 'chat/draftChanged',
            'draft': 'hi',
          }),
          isFalse,
        );
        await Future<void>.delayed(Duration.zero);
        c1.dispose();

        // New container hydrates from PrefsStore and flushes once connected.
        final conn2 = FakeHostConnection(
          const HostState(status: ConnectionStatus.reconnecting),
        );
        final c2 = ProviderContainer(
          overrides: [
            ...hostOverrides(connection: conn2),
            prefsStoreProvider.overrideWithValue(prefs),
          ],
        );
        addTearDown(c2.dispose);

        c2.read(offlineOutboxProvider(testHost.key));
        await Future<void>.delayed(Duration.zero);
        expect(c2.read(offlineOutboxProvider(testHost.key)), hasLength(1));

        conn2.emit(const HostState(status: ConnectionStatus.connected));
        expect(c2.read(offlineOutboxProvider(testHost.key)), isEmpty);
        expect(conn2.dispatched, hasLength(1));
        expect(conn2.dispatched.single.$2['type'], 'session/isArchivedChanged');
      },
    );

    test('re-queues retryable actions lost to connectionLost and flushes on connect', () async {
      final prefs = MemoryPrefsStore();
      final conn = FakeHostConnection(
        const HostState(status: ConnectionStatus.reconnecting),
      );
      final container = ProviderContainer(
        overrides: [
          ...hostOverrides(connection: conn),
          prefsStoreProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);

      container.read(offlineOutboxProvider(testHost.key));
      conn.failureController.add(
        ActionFailure(
          channel: 'ahp-chat:/1',
          clientSeq: 7,
          action: const {
            'type': 'chat/toolCallConfirmed',
            'turnId': 't1',
            'toolCallId': 'tc1',
            'confirmed': true,
          },
          kind: ActionFailureKind.connectionLost,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(container.read(offlineOutboxProvider(testHost.key)), hasLength(1));

      conn.emit(const HostState(status: ConnectionStatus.connected));
      expect(container.read(offlineOutboxProvider(testHost.key)), isEmpty);
      expect(conn.dispatched, hasLength(1));
      expect(conn.dispatched.single.$2['type'], 'chat/toolCallConfirmed');
    });

    test('keeps unsent actions if connection drops mid-flush', () {
      final prefs = MemoryPrefsStore();
      final conn = _DroppingFakeConnection(
        const HostState(status: ConnectionStatus.reconnecting),
        failAfter: 1,
      );
      final container = ProviderContainer(
        overrides: [
          ...hostOverrides(connection: conn),
          prefsStoreProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);

      final outbox = container.read(
        offlineOutboxProvider(testHost.key).notifier,
      );
      outbox.enqueueIfRetryable(
        'pi:/1',
        SessionIsArchivedChangedAction(isArchived: true).toJson(),
      );
      outbox.enqueueIfRetryable(
        'pi:/2',
        SessionTitleChangedAction(title: 'Renamed').toJson(),
      );

      conn.emit(const HostState(status: ConnectionStatus.connected));
      expect(conn.dispatched, hasLength(1));
      expect(
        container.read(offlineOutboxProvider(testHost.key)).single.channel,
        'pi:/2',
      );
    });
  });
}
