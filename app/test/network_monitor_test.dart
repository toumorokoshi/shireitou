import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/network_monitor.dart';
import 'package:shireitou/src/network_monitor_io.dart';

void main() {
  test('networkFingerprint is deterministic and ignores ordering', () {
    final a = networkFingerprint(const [
      (name: 'utun4', addresses: ['100.64.0.1']),
      (name: 'en0', addresses: ['192.168.1.10', 'fe80::1']),
    ]);
    final b = networkFingerprint(const [
      (name: 'en0', addresses: ['fe80::1', '192.168.1.10']),
      (name: 'utun4', addresses: ['100.64.0.1']),
    ]);
    final c = networkFingerprint(const [
      (name: 'en0', addresses: ['172.20.222.5']),
      (name: 'utun4', addresses: ['100.64.0.1']),
    ]);
    expect(a, b);
    expect(a, isNot(c));
  });

  test(
    'PollingNetworkChangeMonitor emits only when interfaces change',
    () async {
      var snapshot = <NetworkInterfaceSnapshot>[
        const (name: 'en0', addresses: ['10.0.0.2']),
      ];
      final monitor = PollingNetworkChangeMonitor(
        interval: const Duration(milliseconds: 20),
        listInterfaces: () async => snapshot,
      );
      addTearDown(monitor.dispose);

      var events = 0;
      final sub = monitor.onChange.listen((_) => events++);
      addTearDown(sub.cancel);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(events, 0);

      // Changing IP triggers exactly one change event.
      snapshot = const [
        (name: 'en0', addresses: ['10.0.0.9']),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(events, 1);

      // Stopping suppresses further events.
      monitor.stop();
      snapshot = const [
        (name: 'en0', addresses: ['10.0.0.42']),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(events, 1);
    },
  );
}
