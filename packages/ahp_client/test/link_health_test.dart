import 'package:ahp_client/ahp_client.dart';
import 'package:test/test.dart';

void main() {
  group('updateSmoothedRtt', () {
    test('seeds directly from the first sample', () {
      expect(
        updateSmoothedRtt(null, const Duration(milliseconds: 750)),
        const Duration(milliseconds: 750),
      );
    });

    test('applies exponential smoothing with alpha=0.25', () {
      expect(
        updateSmoothedRtt(
          const Duration(milliseconds: 800),
          const Duration(milliseconds: 400),
        ),
        const Duration(milliseconds: 700),
      );
    });

    test('clamps negative samples to zero', () {
      expect(
        updateSmoothedRtt(null, const Duration(milliseconds: -10)),
        Duration.zero,
      );
    });
  });

  group('adaptive timeouts', () {
    test('effectivePingTimeout returns base when RTT is null', () {
      const base = Duration(seconds: 10);
      expect(effectivePingTimeout(base: base), base);
    });

    test('effectivePingTimeout scales up with RTT and clamps at max', () {
      const base = Duration(seconds: 10);
      expect(
        effectivePingTimeout(
          base: base,
          smoothedRtt: const Duration(milliseconds: 750),
        ),
        const Duration(milliseconds: 17500),
      );
      expect(
        effectivePingTimeout(
          base: base,
          smoothedRtt: const Duration(seconds: 10),
        ),
        defaultMaxPingTimeout,
      );
    });

    test('effectivePendingActionTimeout scales and respects zero', () {
      expect(
        effectivePendingActionTimeout(
          base: Duration.zero,
          smoothedRtt: const Duration(seconds: 2),
        ),
        Duration.zero,
      );
      expect(
        effectivePendingActionTimeout(
          base: const Duration(seconds: 15),
          smoothedRtt: const Duration(seconds: 2),
        ),
        const Duration(seconds: 35),
      );
      expect(
        effectivePendingActionTimeout(
          base: const Duration(seconds: 15),
          smoothedRtt: const Duration(seconds: 20),
        ),
        defaultMaxPendingActionTimeout,
      );
    });

    test('effectiveHandshakeTimeout scales and clamps at max', () {
      expect(
        effectiveHandshakeTimeout(
          base: const Duration(seconds: 30),
          smoothedRtt: const Duration(seconds: 1),
        ),
        const Duration(seconds: 40),
      );
      expect(
        effectiveHandshakeTimeout(
          base: const Duration(seconds: 30),
          smoothedRtt: const Duration(seconds: 10),
        ),
        defaultMaxHandshakeTimeout,
      );
    });

    test('effectiveWakePingTimeout caps at defaultWakePingTimeout', () {
      expect(effectiveWakePingTimeout(base: Duration.zero), Duration.zero);
      expect(
        effectiveWakePingTimeout(base: const Duration(seconds: 2)),
        const Duration(seconds: 2),
      );
      expect(
        effectiveWakePingTimeout(base: const Duration(seconds: 10)),
        defaultWakePingTimeout,
      );
    });

    test('validRttSample rejects negative and sleep-inflated samples', () {
      expect(
        validRttSample(
          const Duration(milliseconds: -5),
          max: const Duration(seconds: 10),
        ),
        isNull,
      );
      expect(
        validRttSample(
          const Duration(milliseconds: 250),
          max: const Duration(seconds: 10),
        ),
        const Duration(milliseconds: 250),
      );
      expect(
        validRttSample(
          const Duration(minutes: 15),
          max: const Duration(seconds: 10),
        ),
        isNull,
      );
    });
  });

  group('link health predicates', () {
    test('isHighLatency and isHighLatencyMs match threshold', () {
      expect(isHighLatency(null), isFalse);
      expect(isHighLatency(const Duration(milliseconds: 499)), isFalse);
      expect(isHighLatency(const Duration(milliseconds: 500)), isTrue);
      expect(isHighLatencyMs(null), isFalse);
      expect(isHighLatencyMs(499), isFalse);
      expect(isHighLatencyMs(500), isTrue);
    });

    test('isInboundFresh checks whether traffic arrived at or after since', () {
      final t0 = DateTime.utc(2026, 12, 4, 12, 0, 0);
      final before = t0.subtract(const Duration(milliseconds: 1));
      final after = t0.add(const Duration(milliseconds: 10));
      expect(isInboundFresh(lastInbound: null, since: t0), isFalse);
      expect(isInboundFresh(lastInbound: before, since: t0), isFalse);
      expect(isInboundFresh(lastInbound: t0, since: t0), isTrue);
      expect(isInboundFresh(lastInbound: after, since: t0), isTrue);
    });

    test('shouldPublishLatencyMs filters small fluctuations within band', () {
      expect(shouldPublishLatencyMs(null, 100), isTrue);
      expect(shouldPublishLatencyMs(100, 105), isFalse);
      expect(shouldPublishLatencyMs(100, 120), isTrue);
      // Crossing the high-latency threshold always publishes.
      expect(shouldPublishLatencyMs(496, 502), isTrue);
      expect(shouldPublishLatencyMs(502, 496), isTrue);
    });

    test('jitteredReconnectDelay applies +/-25% bounded jitter', () {
      expect(
        jitteredReconnectDelay(3, randomFactor: 0.0),
        const Duration(milliseconds: 3000),
      );
      expect(
        jitteredReconnectDelay(3, randomFactor: 0.5),
        const Duration(milliseconds: 4000),
      );
      expect(
        jitteredReconnectDelay(3, randomFactor: 1.0),
        const Duration(milliseconds: 5000),
      );
    });
  });
}
