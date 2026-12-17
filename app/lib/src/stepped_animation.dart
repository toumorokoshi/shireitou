/// Shared low-frequency stepped animations for activity indicators.
///
/// Indeterminate `CircularProgressIndicator` and vsync `AnimationController`
/// loops schedule a Flutter frame on every display refresh (60–120 Hz). Under
/// Impeller on desktop, any dirty frame re-dispatches the full visible layer
/// tree (including all text glyph vertex buffers). Stepping activity spinners
/// and pulsing dots on a single ref-counted timer at [steppedAnimationInterval]
/// (4 Hz) cuts continuous raster work by an order of magnitude, and detaching
/// whenever [TickerMode] or [SteppedAnimationScope] is disabled or reduced
/// motion is requested drops idle timer wakeups to zero.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// How often shared stepped activity indicators advance (4 Hz).
const steppedAnimationInterval = Duration(milliseconds: 250);

/// Number of spokes painted by [SteppedSpinner].
const steppedSpinnerSpokeCount = 8;

/// Opacity for radial [spoke] (`0` at 12 o'clock, advancing clockwise) at
/// [tick], with the leading spoke at `1.0` and a fading tail down to
/// [minOpacity].
double steppedRadialSpokeOpacity(
  int spoke,
  int tick, {
  int spokes = steppedSpinnerSpokeCount,
  double minOpacity = 0.18,
}) {
  final head = ((tick % spokes) + spokes) % spokes;
  final normalizedSpoke = ((spoke % spokes) + spokes) % spokes;
  final trail = (head - normalizedSpoke + spokes) % spokes;
  if (spokes <= 1) return 1;
  return minOpacity + (1 - minOpacity) * (1 - trail / (spokes - 1));
}

/// Opacity for [dot] (`0 .. dotCount - 1`) in a progressive-fill indicator
/// (`● ○ ○` → `● ● ○` → `● ● ●` → `○ ○ ○`) at [tick].
double progressiveDotOpacity(
  int dot,
  int tick, {
  int dotCount = 3,
  double inactiveOpacity = 0.25,
}) {
  final cycle = dotCount + 1;
  final step = ((tick % cycle) + cycle) % cycle;
  final litCount = (step + 1) % cycle;
  return dot < litCount ? 1 : inactiveOpacity;
}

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

/// Controls whether [SteppedAnimationBuilder] descendants advance their
/// [SteppedClock].
///
/// Use this instead of wrapping the app in [TickerMode] when pausing
/// animations for unfocused windows: Riverpod 3 observes [TickerMode] and
/// pauses `Consumer` provider subscriptions while it is disabled, which would
/// prevent unfocused visible windows from refreshing when turns update or end.
class SteppedAnimationScope extends InheritedWidget {
  /// Creates a [SteppedAnimationScope].
  const SteppedAnimationScope({
    super.key,
    required this.enabled,
    required super.child,
  });

  /// Whether stepped animations in this subtree should tick.
  final bool enabled;

  /// Whether stepped animations are enabled for [context] (defaults to true).
  static bool isEnabledOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SteppedAnimationScope>()
          ?.enabled ??
      true;

  @override
  bool updateShouldNotify(SteppedAnimationScope oldWidget) =>
      enabled != oldWidget.enabled;
}

/// Rebuilds with [clock]'s tick while [TickerMode] and [SteppedAnimationScope]
/// are enabled and reduced motion is off; detaches from [clock] otherwise so
/// no timer runs in the background.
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
        SteppedAnimationScope.isEnabledOf(context) &&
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

/// A lightweight 8-spoke radial activity spinner that steps clockwise on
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

  /// Width of each painted spoke.
  final double strokeWidth;

  /// Leading spoke color; defaults to `ColorScheme.primary`.
  final Color? color;

  /// Clock to follow; defaults to [sharedSteppedClock].
  final SteppedClock? clock;

  @override
  Widget build(BuildContext context) {
    final spokeColor = color ?? Theme.of(context).colorScheme.primary;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: size,
        child: SteppedAnimationBuilder(
          clock: clock,
          builder: (context, tick) => CustomPaint(
            painter: _SteppedSpinnerPainter(
              tick: tick % steppedSpinnerSpokeCount,
              color: spokeColor,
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
    required this.tick,
    required this.color,
    required this.strokeWidth,
  });

  final int tick;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = math.max(0.0, size.shortestSide / 2 - strokeWidth / 2);
    final innerRadius = outerRadius * 0.45;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    for (var i = 0; i < steppedSpinnerSpokeCount; i++) {
      final angle = -math.pi / 2 + 2 * math.pi * i / steppedSpinnerSpokeCount;
      final cosA = math.cos(angle);
      final sinA = math.sin(angle);
      paint.color = color.withValues(alpha: steppedRadialSpokeOpacity(i, tick));
      canvas.drawLine(
        Offset(center.dx + innerRadius * cosA, center.dy + innerRadius * sinA),
        Offset(center.dx + outerRadius * cosA, center.dy + outerRadius * sinA),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SteppedSpinnerPainter oldDelegate) =>
      tick != oldDelegate.tick ||
      color != oldDelegate.color ||
      strokeWidth != oldDelegate.strokeWidth;
}
