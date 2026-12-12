/// Shared low-frequency stepped animations for activity indicators.
///
/// Indeterminate `CircularProgressIndicator` and vsync `AnimationController`
/// loops schedule a Flutter frame on every display refresh (60–120 Hz). Under
/// Impeller on desktop, any dirty frame re-dispatches the full visible layer
/// tree (including all text glyph vertex buffers). Stepping activity spinners
/// and pulsing dots on a single ref-counted timer at [steppedAnimationInterval]
/// (4 Hz) cuts continuous raster work by an order of magnitude, and detaching
/// whenever [TickerMode] is disabled or reduced motion is requested drops idle
/// timer wakeups to zero.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// How often shared stepped activity indicators advance (4 Hz).
const steppedAnimationInterval = Duration(milliseconds: 250);

/// Discrete rotation angle in radians for [tick] across [steps] stops.
double steppedSpinnerAngle(int tick, {int steps = 8}) =>
    2 * math.pi * ((tick % steps + steps) % steps) / steps;

/// Normalized `[0, 1)` progress for [tick] across [steps] stops.
double steppedPulseProgress(int tick, {int steps = 6}) =>
    ((tick % steps + steps) % steps) / steps;

/// A reference-counted shared clock that ticks at [interval] only while at
/// least one listener is attached.
class SteppedClock extends ChangeNotifier {
  /// Creates a [SteppedClock] ticking at [interval].
  SteppedClock({this.interval = steppedAnimationInterval});

  /// Interval between ticks while listeners are attached.
  final Duration interval;

  Timer? _timer;
  int _tick = 0;

  /// The current monotonic tick count.
  int get tick => _tick;

  /// Whether the underlying periodic timer is currently running.
  bool get active => _timer != null;

  @override
  void addListener(VoidCallback listener) {
    final wasEmpty = !hasListeners;
    super.addListener(listener);
    if (wasEmpty && hasListeners) {
      _timer = Timer.periodic(interval, (_) {
        _tick++;
        notifyListeners();
      });
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}

/// The app-wide shared [SteppedClock] for activity spinners and typing dots.
final sharedSteppedClock = SteppedClock();

/// Rebuilds with [clock]'s tick while [TickerMode] is enabled and reduced
/// motion is off; detaches from [clock] otherwise so no timer runs in the
/// background.
class SteppedAnimationBuilder extends StatefulWidget {
  /// Creates a [SteppedAnimationBuilder].
  const SteppedAnimationBuilder({super.key, required this.builder, this.clock});

  /// Builds the animated widget for the current tick.
  final Widget Function(BuildContext context, int tick) builder;

  /// Clock to follow; defaults to [sharedSteppedClock].
  final SteppedClock? clock;

  @override
  State<SteppedAnimationBuilder> createState() =>
      _SteppedAnimationBuilderState();
}

class _SteppedAnimationBuilderState extends State<SteppedAnimationBuilder> {
  SteppedClock get _clock => widget.clock ?? sharedSteppedClock;
  bool _listening = false;

  void _onTick() {
    if (mounted) setState(() {});
  }

  void _syncListening({required bool shouldListen}) {
    if (shouldListen == _listening) return;
    if (shouldListen) {
      _clock.addListener(_onTick);
      _listening = true;
    } else {
      _clock.removeListener(_onTick);
      _listening = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    _syncListening(shouldListen: enabled);
  }

  @override
  void didUpdateWidget(SteppedAnimationBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.clock ?? sharedSteppedClock) != _clock && _listening) {
      (oldWidget.clock ?? sharedSteppedClock).removeListener(_onTick);
      _clock.addListener(_onTick);
    }
  }

  @override
  void dispose() {
    _syncListening(shouldListen: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _clock.tick);
}

/// A lightweight circular activity spinner that advances in discrete steps on
/// [sharedSteppedClock] instead of scheduling 60–120 FPS frames.
class SteppedSpinner extends StatelessWidget {
  /// Creates a [SteppedSpinner].
  const SteppedSpinner({
    super.key,
    this.size = 16,
    this.strokeWidth = 2,
    this.color,
    this.clock,
  });

  /// Diameter of the spinner.
  final double size;

  /// Width of the painted arc.
  final double strokeWidth;

  /// Arc color; defaults to `ColorScheme.primary`.
  final Color? color;

  /// Clock to follow; defaults to [sharedSteppedClock].
  final SteppedClock? clock;

  @override
  Widget build(BuildContext context) {
    final arcColor = color ?? Theme.of(context).colorScheme.primary;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: size,
        child: SteppedAnimationBuilder(
          clock: clock,
          builder: (context, tick) => CustomPaint(
            painter: _SteppedSpinnerPainter(
              angle: steppedSpinnerAngle(tick),
              color: arcColor,
              strokeWidth: strokeWidth,
            ),
          ),
        ),
      ),
    );
  }
}

class _SteppedSpinnerPainter extends CustomPainter {
  const _SteppedSpinnerPainter({
    required this.angle,
    required this.color,
    required this.strokeWidth,
  });

  final double angle;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    final inset = strokeWidth / 2;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      math.max(0, size.width - strokeWidth),
      math.max(0, size.height - strokeWidth),
    );
    canvas.drawArc(rect, angle, 1.5 * math.pi, false, paint);
  }

  @override
  bool shouldRepaint(_SteppedSpinnerPainter oldDelegate) =>
      angle != oldDelegate.angle ||
      color != oldDelegate.color ||
      strokeWidth != oldDelegate.strokeWidth;
}
