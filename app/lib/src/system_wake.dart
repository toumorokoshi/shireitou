/// Listens for host OS sleep/wake notifications (currently macOS
/// `NSWorkspace.didWakeNotification` over [systemWakeChannel]) so the app can
/// probe half-open sockets immediately on wake instead of waiting for periodic
/// ping timeouts.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Platform channel over which native desktop runners notify Dart of system
/// wake events (`didWake`).
const systemWakeChannel = MethodChannel('dev.shireitou.shireitou/system_wake');

/// Emits an event whenever the host device wakes from sleep.
abstract class SystemWakeMonitor {
  /// Broadcast stream of system wake notifications.
  Stream<void> get onWake;

  /// Releases resources.
  void dispose();
}

/// [SystemWakeMonitor] backed by [MethodChannel] `didWake` calls from the
/// native runner (macOS `NSWorkspace.didWakeNotification`). On platforms that
/// never invoke the channel, the stream simply remains quiet.
class MethodChannelSystemWakeMonitor implements SystemWakeMonitor {
  /// Creates a monitor bound to [channel].
  MethodChannelSystemWakeMonitor({
    this.channel = systemWakeChannel,
    bool? attachChannel,
  }) : _attached =
           attachChannel ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
    if (_attached) {
      channel.setMethodCallHandler(_handleCall);
    }
  }

  /// Channel receiving native wake notifications.
  final MethodChannel channel;
  final bool _attached;
  final _wakes = StreamController<void>.broadcast();

  Future<Object?> _handleCall(MethodCall call) async {
    if (call.method == 'didWake' && !_wakes.isClosed) {
      _wakes.add(null);
    }
    return null;
  }

  @override
  Stream<void> get onWake => _wakes.stream;

  @override
  void dispose() {
    if (_attached) {
      channel.setMethodCallHandler(null);
    }
    unawaited(_wakes.close());
  }
}

/// App-wide [SystemWakeMonitor]; overridden in tests.
final systemWakeMonitorProvider = Provider<SystemWakeMonitor>((ref) {
  final monitor = MethodChannelSystemWakeMonitor();
  ref.onDispose(monitor.dispose);
  return monitor;
});
