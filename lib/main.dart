// Repro for https://github.com/flutter/flutter/issues/17793
//
// Measures how much UI-thread and raster-thread time an indeterminate
// CircularProgressIndicator costs, compared with:
//   * a static ring of the same size (baseline: no frames at all),
//   * the same indicator wrapped in a RepaintBoundary,
//   * a prototype that paints the same arc but never rebuilds per frame:
//     its painter listens to the AnimationController (CustomPainter.repaint)
//     and evaluates the tweens inside paint().
//
// Run on a real device in profile mode:
//   flutter run --profile
// then tap "Run all". Each mode warms up for 2 s and is measured for 10 s.
// The results are shown on screen and printed to the console as a Markdown
// table, ready to paste into the issue.

import 'dart:math' as math;
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

void main() => runApp(const ReproApp());

/// The modes compared by the repro, in the order they are measured.
enum Mode {
  staticRing('Static ring (baseline)'),
  stock('Stock CircularProgressIndicator'),
  stockBoundary('Stock + RepaintBoundary'),
  repaintOnly('Prototype: repaint-only'),
  repaintOnlyBoundary('Prototype + RepaintBoundary');

  const Mode(this.label);

  final String label;
}

Widget subjectFor(Mode mode) {
  return switch (mode) {
    Mode.staticRing => const StaticRing(),
    Mode.stock => const CircularProgressIndicator(),
    Mode.stockBoundary => const RepaintBoundary(child: CircularProgressIndicator()),
    Mode.repaintOnly => const RepaintOnlyProgressIndicator(),
    Mode.repaintOnlyBoundary => const RepaintBoundary(child: RepaintOnlyProgressIndicator()),
  };
}

class ReproApp extends StatelessWidget {
  const ReproApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: ReproPage(),
    );
  }
}

class ReproPage extends StatefulWidget {
  const ReproPage({super.key});

  @override
  State<ReproPage> createState() => _ReproPageState();
}

class _ReproPageState extends State<ReproPage> {
  static const Duration _warmUp = Duration(seconds: 2);
  static const Duration _window = Duration(seconds: 10);

  // `--dart-define=AUTORUN=true` starts the run without a tap, so it can be
  // driven entirely from a terminal.
  static const bool _autoRun = bool.fromEnvironment('AUTORUN');

  Mode _mode = Mode.staticRing;
  bool _running = false;
  String _status = kProfileMode
      ? 'Tap "Run all". Keep the screen untouched while it runs (~1 min).'
      : 'Not in profile mode, so the numbers are not meaningful.\n'
            'Run with: flutter run --profile';
  String _report = '';

  // Non-null only while a measurement window is open.
  _Accumulator? _accumulator;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    if (_autoRun) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _runAll());
    }
  }

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  void _onTimings(List<FrameTiming> timings) {
    final _Accumulator? accumulator = _accumulator;
    if (accumulator == null) {
      return;
    }
    timings.forEach(accumulator.add);
  }

  Future<void> _runAll() async {
    setState(() {
      _running = true;
      _report = '';
    });
    final Map<Mode, _Result> results = <Mode, _Result>{};
    for (final Mode mode in Mode.values) {
      // The page itself is rebuilt only here, before the warm-up, so that
      // nothing but the subject produces frames while a window is measured.
      setState(() {
        _mode = mode;
        _status = 'Measuring: ${mode.label}…';
      });
      await Future<void>.delayed(_warmUp);
      if (!mounted) {
        return;
      }
      final _Accumulator accumulator = _Accumulator();
      _accumulator = accumulator;
      await Future<void>.delayed(_window);
      _accumulator = null;
      if (!mounted) {
        return;
      }
      results[mode] = accumulator.result();
    }
    final String report = _buildReport(results);
    // Markers make the table easy to pull out of `flutter run` logs.
    debugPrint('BEGIN_REPORT\n$report\nEND_REPORT');
    setState(() {
      _mode = Mode.staticRing;
      _running = false;
      _status = 'Done. The table is also printed to the console.';
      _report = report;
    });
  }

  String _buildReport(Map<Mode, _Result> results) {
    final double refreshRate = View.of(context).display.refreshRate;
    final String buildMode = kProfileMode
        ? 'profile'
        : kReleaseMode
        ? 'release'
        : 'debug';
    final StringBuffer out = StringBuffer()
      ..writeln(
        'Platform: ${defaultTargetPlatform.name}, '
        'display: ${refreshRate.toStringAsFixed(0)} Hz, '
        'build mode: $buildMode',
      )
      ..writeln(
        'FrameTiming over ${_window.inSeconds} s per mode, '
        'after a ${_warmUp.inSeconds} s warm-up.',
      )
      ..writeln()
      ..writeln(
        '| Mode | Frames/s | UI thread busy | Raster thread busy '
        '| Avg build (ms) | Avg raster (ms) |',
      )
      ..writeln('| --- | ---: | ---: | ---: | ---: | ---: |');
    for (final MapEntry<Mode, _Result> entry in results.entries) {
      final _Result r = entry.value;
      out.writeln(
        '| ${entry.key.label} '
        '| ${r.framesPerSecond.toStringAsFixed(1)} '
        '| ${r.uiBusyPercent.toStringAsFixed(1)}% '
        '| ${r.rasterBusyPercent.toStringAsFixed(1)}% '
        '| ${r.averageBuildMs} '
        '| ${r.averageRasterMs} |',
      );
    }
    return out.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('#17793 spinner repro')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(_status),
            SizedBox(
              height: 120,
              child: Center(child: subjectFor(_mode)),
            ),
            FilledButton(
              onPressed: _running ? null : _runAll,
              child: const Text('Run all'),
            ),
            const SizedBox(height: 16),
            Expanded(
              child: SingleChildScrollView(
                child: Text(
                  _report,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Accumulator {
  final Stopwatch _stopwatch = Stopwatch()..start();
  int _frames = 0;
  int _buildMicros = 0;
  int _rasterMicros = 0;

  void add(FrameTiming timing) {
    _frames += 1;
    _buildMicros += timing.buildDuration.inMicroseconds;
    _rasterMicros += timing.rasterDuration.inMicroseconds;
  }

  _Result result() {
    _stopwatch.stop();
    return _Result(
      frames: _frames,
      seconds: _stopwatch.elapsedMicroseconds / Duration.microsecondsPerSecond,
      buildMicros: _buildMicros,
      rasterMicros: _rasterMicros,
    );
  }
}

class _Result {
  const _Result({
    required this.frames,
    required this.seconds,
    required this.buildMicros,
    required this.rasterMicros,
  });

  final int frames;
  final double seconds;
  final int buildMicros;
  final int rasterMicros;

  double get framesPerSecond => frames / seconds;

  /// Share of the window the UI thread spent producing frames.
  double get uiBusyPercent => buildMicros / (seconds * 1e6) * 100;

  /// Share of the window the raster thread spent rasterizing frames.
  double get rasterBusyPercent => rasterMicros / (seconds * 1e6) * 100;

  String get averageBuildMs =>
      frames == 0 ? '–' : (buildMicros / frames / 1000).toStringAsFixed(2);

  String get averageRasterMs =>
      frames == 0 ? '–' : (rasterMicros / frames / 1000).toStringAsFixed(2);
}

/// Baseline: a ring with the same size and color that never changes.
class StaticRing extends StatelessWidget {
  const StaticRing({super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 36,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: CircleBorder(
            side: BorderSide(
              width: 4,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
      ),
    );
  }
}

// Same value as the framework's _kIndeterminateCircularDuration.
const Duration _kIndeterminateDuration = Duration(milliseconds: 1333 * 2222);

/// Prototype of the proposed change.
///
/// Paints the same arc as the default indeterminate [CircularProgressIndicator]
/// (Material 3, `year2023` style: no track, square cap, stroke width 4, 36x36),
/// but the widget is built once. Each tick only repaints, because the painter
/// listens to the controller and evaluates the tweens in [CustomPainter.paint].
class RepaintOnlyProgressIndicator extends StatefulWidget {
  const RepaintOnlyProgressIndicator({super.key});

  @override
  State<RepaintOnlyProgressIndicator> createState() =>
      _RepaintOnlyProgressIndicatorState();
}

class _RepaintOnlyProgressIndicatorState
    extends State<RepaintOnlyProgressIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: _kIndeterminateDuration,
      vsync: this,
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      child: CustomPaint(
        painter: _RepaintOnlyPainter(
          animation: _controller,
          valueColor: Theme.of(context).colorScheme.primary,
          strokeWidth: 4,
        ),
      ),
    );
  }
}

class _RepaintOnlyPainter extends CustomPainter {
  _RepaintOnlyPainter({
    required this.animation,
    required this.valueColor,
    required this.strokeWidth,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final Color valueColor;
  final double strokeWidth;

  // The tweens and constants below are copied from the framework's
  // _CircularProgressIndicatorState and _CircularProgressIndicatorPainter.
  static const int _kIndeterminateCircularDuration = 1333 * 2222;
  static const int _pathCount = _kIndeterminateCircularDuration ~/ 1333;
  static const int _rotationCount = _kIndeterminateCircularDuration ~/ 2222;

  static final Animatable<double> _strokeHeadTween = CurveTween(
    curve: const Interval(0.0, 0.5, curve: Curves.fastOutSlowIn),
  ).chain(CurveTween(curve: const SawTooth(_pathCount)));
  static final Animatable<double> _strokeTailTween = CurveTween(
    curve: const Interval(0.5, 1.0, curve: Curves.fastOutSlowIn),
  ).chain(CurveTween(curve: const SawTooth(_pathCount)));
  static final Animatable<double> _offsetTween = CurveTween(
    curve: const SawTooth(_pathCount),
  );
  static final Animatable<double> _rotationTween = CurveTween(
    curve: const SawTooth(_rotationCount),
  );

  static const double _epsilon = .001;
  static const double _startAngle = -math.pi / 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final double t = animation.value;
    final double headValue = _strokeHeadTween.transform(t);
    final double tailValue = _strokeTailTween.transform(t);
    final double offsetValue = _offsetTween.transform(t);
    final double rotationValue = _rotationTween.transform(t);

    final double arcStart =
        _startAngle +
        tailValue * 3 / 2 * math.pi +
        rotationValue * math.pi * 2.0 +
        offsetValue * 0.5 * math.pi;
    final double arcSweep = math.max(
      headValue * 3 / 2 * math.pi - tailValue * 3 / 2 * math.pi,
      _epsilon,
    );

    final Paint paint = Paint()
      ..color = valueColor
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      // year2023 + indeterminate + no explicit strokeCap => square.
      ..strokeCap = StrokeCap.square;

    // strokeAlign is "center" by default, so the arc uses the full size.
    canvas.drawArc(Offset.zero & size, arcStart, arcSweep, false, paint);
  }

  // Animation ticks repaint through `repaint`; only real config changes
  // need a new painter to trigger a repaint or a semantics update.
  @override
  bool shouldRepaint(_RepaintOnlyPainter oldDelegate) {
    return oldDelegate.animation != animation ||
        oldDelegate.valueColor != valueColor ||
        oldDelegate.strokeWidth != strokeWidth;
  }

  @override
  bool shouldRebuildSemantics(_RepaintOnlyPainter oldDelegate) => false;
}
