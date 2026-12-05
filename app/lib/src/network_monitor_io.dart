/// Native (`dart:io`) network-change monitor using `NetworkInterface.list()`.
library;

import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';

import 'network_monitor.dart';

final _log = Logger('network_monitor');

/// Creates the native [NetworkChangeMonitor].
NetworkChangeMonitor createNetworkChangeMonitor() =>
    PollingNetworkChangeMonitor();

/// Polls local network interfaces on [interval] while started and emits on
/// [onChange] whenever [networkFingerprint] changes.
class PollingNetworkChangeMonitor implements NetworkChangeMonitor {
  /// Creates a [PollingNetworkChangeMonitor].
  PollingNetworkChangeMonitor({
    this.interval = const Duration(seconds: 3),
    Future<List<NetworkInterfaceSnapshot>> Function()? listInterfaces,
  }) : _listInterfaces = listInterfaces ?? _defaultListInterfaces;

  /// How often interfaces are sampled while [start] is active.
  final Duration interval;

  final Future<List<NetworkInterfaceSnapshot>> Function() _listInterfaces;
  final _changes = StreamController<void>.broadcast();
  Timer? _timer;
  String? _lastFingerprint;
  bool _checking = false;
  bool _disposed = false;

  static Future<List<NetworkInterfaceSnapshot>> _defaultListInterfaces() async {
    final list = await NetworkInterface.list(includeLoopback: false);
    return [
      for (final iface in list)
        (
          name: iface.name,
          addresses: [for (final addr in iface.addresses) addr.address],
        ),
    ];
  }

  @override
  Stream<void> get onChange => _changes.stream;

  @override
  void start() {
    if (_disposed || _timer != null) return;
    _lastFingerprint = null;
    unawaited(_poll());
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
  }

  @override
  void stop() {
    _timer?.cancel();
    _timer = null;
    _lastFingerprint = null;
  }

  Future<void> _poll() async {
    if (_checking || _disposed) return;
    _checking = true;
    try {
      final fingerprint = networkFingerprint(await _listInterfaces());
      if (_disposed || _timer == null) return;
      final previous = _lastFingerprint;
      _lastFingerprint = fingerprint;
      if (previous != null && previous != fingerprint) {
        _changes.add(null);
      }
    } on Object catch (error) {
      _log.fine('could not list network interfaces: $error');
    } finally {
      _checking = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    unawaited(_changes.close());
  }
}
