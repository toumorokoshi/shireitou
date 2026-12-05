/// Web network-change monitor backed by the browser `window` `online` event.
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'network_monitor.dart';

/// Creates the web [NetworkChangeMonitor].
NetworkChangeMonitor createNetworkChangeMonitor() => WebNetworkChangeMonitor();

/// Listens to the browser's `online` event while started.
class WebNetworkChangeMonitor implements NetworkChangeMonitor {
  final _changes = StreamController<void>.broadcast();
  JSFunction? _listener;
  bool _disposed = false;

  @override
  Stream<void> get onChange => _changes.stream;

  @override
  void start() {
    if (_disposed || _listener != null) return;
    final fn = ((web.Event _) {
      if (!_disposed) _changes.add(null);
    }).toJS;
    _listener = fn;
    web.window.addEventListener('online', fn);
  }

  @override
  void stop() {
    final fn = _listener;
    if (fn == null) return;
    web.window.removeEventListener('online', fn);
    _listener = null;
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    unawaited(_changes.close());
  }
}
