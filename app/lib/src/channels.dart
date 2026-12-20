/// Widgets and providers that subscribe to extra channels (terminals,
/// changesets, canvases, other chats) while they are on screen, and read
/// `ContentRef` content.
library;

import 'dart:async';
import 'dart:convert';

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';

import 'host_connection.dart';

final _log = Logger('channels');

/// Builds with whether subscribing failed (the host does not know the
/// channel, or the connection dropped).
typedef SubscribedBuilder = Widget Function(BuildContext context, bool failed);

/// Keeps [channel] subscribed (mirrored as [kind]) while mounted, so
/// descendants can watch its state in [hostConnectionProvider] (for the
/// host of the enclosing [HostScope]).
class ChannelSubscriber extends ConsumerStatefulWidget {
  /// Creates a [ChannelSubscriber].
  const ChannelSubscriber({
    super.key,
    required this.channel,
    required this.kind,
    required this.builder,
  });

  /// The channel URI.
  final String channel;

  /// How the channel is mirrored.
  final ChannelKind kind;

  /// Builds the child.
  final SubscribedBuilder builder;

  @override
  ConsumerState<ChannelSubscriber> createState() => _ChannelSubscriberState();
}

class _ChannelSubscriberState extends ConsumerState<ChannelSubscriber> {
  late final HostConnection _connection;
  bool _failed = false;
  String? _subscribedChannel;

  @override
  void initState() {
    super.initState();
    _connection = ref.read(hostConnectionProvider(context.host).notifier);
    _subscribe(widget.channel, widget.kind);
  }

  void _releaseCurrent() {
    final current = _subscribedChannel;
    if (current == null) return;
    _subscribedChannel = null;
    _connection.unsubscribe(current);
  }

  void _subscribe(String channel, ChannelKind kind) {
    _failed = false;
    unawaited(
      Future(() => _connection.subscribe(channel, kind)).then(
        (_) {
          if (!mounted || widget.channel != channel) {
            _connection.unsubscribe(channel);
            return;
          }
          _subscribedChannel = channel;
        },
        onError: (Object error) {
          _log.info('could not subscribe to $channel: $error');
          if (mounted && widget.channel == channel) {
            setState(() => _failed = true);
          }
        },
      ),
    );
  }

  @override
  void didUpdateWidget(ChannelSubscriber old) {
    super.didUpdateWidget(old);
    if (old.channel != widget.channel || old.kind != widget.kind) {
      _releaseCurrent();
      _subscribe(widget.channel, widget.kind);
    }
  }

  @override
  void dispose() {
    _releaseCurrent();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(hostConnectionProvider(context.host).select((s) => s.status), (
      previous,
      next,
    ) {
      if (next == ConnectionStatus.connected &&
          _failed &&
          _subscribedChannel == null) {
        setState(() => _failed = false);
        _subscribe(widget.channel, widget.kind);
      }
    });
    return widget.builder(context, _failed);
  }
}

/// A `ContentRef` URI on a host.
typedef HostResource = ({String host, String uri});

/// The text behind a `ContentRef` URI on a host, read with `resourceRead`
/// while something watches it.
final resourceTextProvider = FutureProvider.autoDispose
    .family<String, HostResource>(
      (ref, resource) => readResourceText(ref, resource),
    );

/// Reads the text of [resource] with `resourceRead`.
Future<String> readResourceText(Ref ref, HostResource resource) async =>
    resourceTextOf(
      await ref
          .read(hostConnectionProvider(resource.host).notifier)
          .readResource(resource.uri),
    );

/// The text of a `resourceRead` [result], decoding base64 as UTF-8.
String resourceTextOf(ResourceReadResult result) => switch (result.encoding) {
  ContentEncoding.base64 => utf8.decode(
    base64.decode(result.data),
    allowMalformed: true,
  ),
  _ => result.data,
};
