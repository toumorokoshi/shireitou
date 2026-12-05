/// Cross-platform OS network-change detection used to wake reconnecting hosts
/// immediately when Wi-Fi, VPN, or Tailscale interfaces come back up.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network_monitor_web.dart'
    if (dart.library.io) 'network_monitor_io.dart';

/// A minimal description of one local network interface for fingerprinting.
typedef NetworkInterfaceSnapshot = ({String name, List<String> addresses});

/// Deterministic string fingerprint of the active network [interfaces], used
/// to detect when local connectivity or routing changes.
String networkFingerprint(Iterable<NetworkInterfaceSnapshot> interfaces) {
  final entries = <String>[];
  for (final iface in interfaces) {
    final addrs = [
      for (final a in iface.addresses)
        if (a.isNotEmpty) a,
    ]..sort();
    if (addrs.isEmpty) continue;
    entries.add('${iface.name}=${addrs.join(',')}');
  }
  entries.sort();
  return entries.join('|');
}

/// Emits an event whenever the host OS signals a network interface or online
/// state change while active.
abstract interface class NetworkChangeMonitor {
  /// Fires when network interfaces change or the browser returns online.
  Stream<void> get onChange;

  /// Begins watching for network changes (idempotent).
  void start();

  /// Stops watching for network changes (idempotent).
  void stop();

  /// Releases all resources.
  void dispose();
}

/// The platform [NetworkChangeMonitor].
final networkChangeMonitorProvider = Provider<NetworkChangeMonitor>((ref) {
  final monitor = createNetworkChangeMonitor();
  ref.onDispose(monitor.dispose);
  return monitor;
});
