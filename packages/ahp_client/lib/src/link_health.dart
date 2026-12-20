/// Pure link-quality and adaptive-timeout helpers for high-RTT and flaky
/// connections (AHP-004, AHP-005).
library;

import 'dart:math' as math;

import 'protocol.dart';

/// Round-trip latency above which the connection is treated as degraded /
/// high-latency (for example satellite inflight Wi-Fi or congested mobile).
const defaultHighLatencyThreshold = Duration(milliseconds: 500);

/// Upper bound for adaptive liveness `ping` timeouts.
const defaultMaxPingTimeout = Duration(seconds: 45);

/// Upper bound for fast liveness `ping` probes (for example on system wake).
const defaultWakePingTimeout = Duration(seconds: 5);

/// Upper bound for adaptive write-ahead pending-action timeouts.
const defaultMaxPendingActionTimeout = Duration(seconds: 90);

/// Upper bound for adaptive handshake timeouts.
const defaultMaxHandshakeTimeout = Duration(seconds: 60);

/// JSON text frames at or above this character length are decoded off the
/// UI/main isolate on native platforms so large snapshots do not starve
/// liveness timers or UI frames.
const largeJsonFrameThreshold = 256 * 1024;

/// Advances an exponentially weighted moving average of observed round-trip
/// latency with [sample].
Duration updateSmoothedRtt(
  Duration? current,
  Duration sample, {
  double alpha = 0.25,
}) {
  final clampedSample = sample < Duration.zero ? Duration.zero : sample;
  if (current == null) return clampedSample;
  final ms =
      current.inMicroseconds * (1 - alpha) +
      clampedSample.inMicroseconds * alpha;
  return Duration(microseconds: ms.round());
}

/// Adaptive timeout for a liveness `ping`: adds headroom proportional to
/// [smoothedRtt] while staying between [base] and `max(base, max)`.
Duration effectivePingTimeout({
  required Duration base,
  Duration? smoothedRtt,
  Duration max = defaultMaxPingTimeout,
}) {
  if (base <= Duration.zero || smoothedRtt == null) return base;
  final scaled = base + smoothedRtt * 10;
  final cap = base > max ? base : max;
  return scaled > cap ? cap : scaled;
}

/// Timeout for a fast liveness probe (for example right after system wake):
/// never waits longer than [max], while respecting a shorter [base] (such as
/// in tests).
Duration effectiveWakePingTimeout({
  required Duration base,
  Duration max = defaultWakePingTimeout,
}) {
  if (base <= Duration.zero) return base;
  return base < max ? base : max;
}

/// Filters an observed RTT [sample] so anomalous values (such as a ping that
/// straddled host sleep) do not poison the smoothed RTT estimate.
Duration? validRttSample(Duration sample, {required Duration max}) {
  if (sample < Duration.zero || sample > max) return null;
  return sample;
}

/// Adaptive timeout for write-ahead pending actions before rollback.
Duration effectivePendingActionTimeout({
  required Duration base,
  Duration? smoothedRtt,
  Duration max = defaultMaxPendingActionTimeout,
}) {
  if (base <= Duration.zero || smoothedRtt == null) return base;
  final scaled = base + smoothedRtt * 10;
  final cap = base > max ? base : max;
  return scaled > cap ? cap : scaled;
}

/// Adaptive timeout for socket open and handshake requests (`initialize`,
/// `reconnect`, `listSessions`).
Duration effectiveHandshakeTimeout({
  required Duration base,
  Duration? smoothedRtt,
  Duration max = defaultMaxHandshakeTimeout,
}) {
  if (base <= Duration.zero || smoothedRtt == null) return base;
  final scaled = base + smoothedRtt * 10;
  final cap = base > max ? base : max;
  return scaled > cap ? cap : scaled;
}

/// Whether [rtt] indicates a high-latency link.
bool isHighLatency(
  Duration? rtt, {
  Duration threshold = defaultHighLatencyThreshold,
}) => rtt != null && rtt >= threshold;

/// Whether [latencyMs] indicates a high-latency link.
bool isHighLatencyMs(
  int? latencyMs, {
  Duration threshold = defaultHighLatencyThreshold,
}) => latencyMs != null && latencyMs >= threshold.inMilliseconds;

/// Whether any inbound frame arrived at or after [since], proving the socket
/// was actively delivering data even if a liveness `ping` timed out behind
/// head-of-line traffic.
bool isInboundFresh({
  required DateTime? lastInbound,
  required DateTime since,
}) => lastInbound != null && !lastInbound.isBefore(since);

/// Whether [nextMs] differs enough from [previousMs] to publish a new
/// `HostState.latencyMs` without causing noisy rebuilds.
bool shouldPublishLatencyMs(
  int? previousMs,
  int nextMs, {
  int minDeltaMs = 10,
}) =>
    previousMs == null ||
    isHighLatencyMs(previousMs) != isHighLatencyMs(nextMs) ||
    (previousMs - nextMs).abs() >= minDeltaMs;

/// Exponential reconnect backoff with ±[jitter] randomization (`randomFactor`
/// in `[0, 1]`, defaulting to `0.5` for deterministic callers).
Duration jitteredReconnectDelay(
  int attempt, {
  Duration base = const Duration(milliseconds: 500),
  Duration max = const Duration(seconds: 30),
  double jitter = 0.25,
  double randomFactor = 0.5,
}) {
  final raw = reconnectDelay(attempt, base: base, max: max);
  if (jitter <= 0) return raw;
  final clamped = math.max(0.0, math.min(1.0, randomFactor));
  final multiplier = 1.0 + (clamped * 2.0 - 1.0) * jitter;
  final micros = (raw.inMicroseconds * multiplier).round();
  return Duration(microseconds: math.max(0, micros));
}
