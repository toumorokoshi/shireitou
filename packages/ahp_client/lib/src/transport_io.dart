/// WebSocket transport for native platforms (`dart:io`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'link_health.dart';
import 'protocol.dart';

/// Native platforms can set handshake headers, so the token goes in both
/// the header and the query (AHP-002).
const defaultTokenTransport = TokenTransport.queryAndHeader;

/// Opens a WebSocket to [uri], sending [headers] in the upgrade request and
/// negotiating `permessage-deflate` compression when the host supports it.
WebSocketChannel openWebSocket(Uri uri, Map<String, String> headers) =>
    IOWebSocketChannel(
      WebSocket.connect(
        uri.toString(),
        headers: headers.isEmpty ? null : headers,
        compression: CompressionOptions.compressionDefault,
      ),
    );

/// Decodes an incoming JSON-RPC text frame, offloading frames at or above
/// [largeJsonFrameThreshold] to a worker isolate so multi-megabyte snapshots
/// do not stall UI rendering or liveness timers.
FutureOr<Object?> decodeJsonFrame(String frame) =>
    frame.length >= largeJsonFrameThreshold
    ? Isolate.run(() => jsonDecode(frame))
    : jsonDecode(frame);

/// Whether sockets are browser `WebSocket`s.
const isWebTransport = false;

/// The page the app was loaded from; null on native platforms.
Uri? pageUri() => null;
