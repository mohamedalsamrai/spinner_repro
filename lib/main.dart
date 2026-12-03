// Repro for https://github.com/flutter/flutter/issues/17793
//
// Measures how much UI-thread and raster-thread time an indeterminate
// CircularProgressIndicator costs, compared with:
//   * a static ring of the same size (baseline: no frames at all),
//   * the same indicator wrapped in a RepaintBoundary,
//   * a prototype that paints the same arc but never rebuilds per frame:
//     its painter listens to the AnimationController (CustomPainter.repaint)
//     and evaluates the tweens inside paint(),
//   * on iOS and macOS, frames that run no Dart at all: a texture that the
//     engine redraws on every vsync without calling into the framework. That
//     is the floor for an engine-driven animation (flutter/flutter#118135).
//
// Run on a real device in profile mode:
//   flutter run --profile
// then tap "Run all". Each mode warms up for 2 s and is measured for 10 s.
// The results are shown on screen and printed to the console as a Markdown
// table, ready to paste into the issue.

import 'dart:async' show unawaited;
import 'dart:math' as math;
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:repro_native/repro_native.dart';

import 'thread_cpu.dart';

void main() => runApp(const ReproApp());

/// The modes compared by the repro, in the order they are measured.
enum Mode {
  staticRing('Static ring (baseline)'),
  stock('Stock CircularProgressIndicator'),
  stockBoundary('Stock + RepaintBoundary'),
  repaintOnly('Prototype: repaint-only'),
  repaintOnlyBoundary('Prototype + RepaintBoundary'),
  engineRedraw('Engine redraw, no Dart (texture)');

  const Mode(this.label);

  final String label;
}

/// The engine redraw mode needs the repro_native plugin, which has iOS and
/// macOS implementations only.
bool get engineRedrawSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);

Widget subjectFor(Mode mode) {
  return switch (mode) {
    Mode.staticRing => const StaticRing(),
    Mode.stock => const CircularProgressIndicator(),
    Mode.stockBoundary => const RepaintBoundary(child: CircularProgressIndicator()),
    Mode.repaintOnly => const RepaintOnlyProgressIndicator(),
    Mode.repaintOnlyBoundary => const RepaintBoundary(child: RepaintOnlyProgressIndicator()),
    Mode.engineRedraw => const EngineRedrawSubject(),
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

  // A mode is measured again, up to this many times in all, when its window
  // was hidden or its frame rate shows it was throttled.
  static const int _maxAttempts = 3;

  // `--dart-define=AUTORUN=true` starts the run without a tap, so it can be
  // driven entirely from a terminal.
  static const bool _autoRun = bool.fromEnvironment('AUTORUN');

  // macOS stops drawing a window that is fully covered, and iOS and Android
  // stop drawing in the background. Either one makes a window meaningless.
  late final AppLifecycleListener _lifecycle;
  AppLifecycleState? _lifecycleState;
  bool _wasHidden = false;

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
    _lifecycleState = SchedulerBinding.instance.lifecycleState;
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChange);
    if (_autoRun) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _runAll());
    }
  }

  @override
  void dispose() {
    if (_running) {
      unawaited(_keepAwake(false));
    }
    _lifecycle.dispose();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  void _onLifecycleChange(AppLifecycleState state) {
    _lifecycleState = state;
    if (!_isVisible(state)) {
      _wasHidden = true;
    }
  }

  // Inactive still draws: on macOS it means visible but not focused. An
  // unknown state counts as visible so a platform that never reports one
  // doesn't block the run. The frame rate check still catches throttling.
  static bool _isVisible(AppLifecycleState? state) {
    return state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
  }

  Future<void> _waitUntilVisible() async {
    if (!mounted || _isVisible(_lifecycleState)) {
      return;
    }
    debugPrint('Waiting for the app window to be visible…');
    setState(() {
      _status = 'Waiting for this window to be visible…';
    });
    while (mounted && !_isVisible(_lifecycleState)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// Why a window can't be trusted, or null if it can.
  String? _problemWith(Mode mode, _Result result) {
    if (_wasHidden) {
      return 'the window was hidden while it was measured';
    }
    if (mode == Mode.staticRing) {
      return null;
    }
    // The engine doesn't report FrameTiming for frames it redraws on its own
    // (Rasterizer::DrawLastLayerTrees), so that mode counts texture draws.
    final _RedrawCounts? redraws = result.redraws;
    final double? framesPerSecond = mode == Mode.engineRedraw
        ? (redraws == null ? null : redraws.draws / result.seconds)
        : result.framesPerSecond;
    if (framesPerSecond == null) {
      return null;
    }
    final double refreshRate = View.of(context).display.refreshRate;
    if (framesPerSecond < refreshRate * 0.8) {
      return 'only ${framesPerSecond.toStringAsFixed(1)} frames/s on a '
          '${refreshRate.toStringAsFixed(0)} Hz display';
    }
    return null;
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
    await _keepAwake(true);
    final Map<Mode, _Result> results = <Mode, _Result>{};
    final Iterable<Mode> modes = Mode.values.where(
      (Mode mode) => mode != Mode.engineRedraw || engineRedrawSupported,
    );
    for (final Mode mode in modes) {
      for (int attempt = 1; attempt <= _maxAttempts; attempt += 1) {
        await _bringWindowToFront();
        await _waitUntilVisible();
        if (!mounted) {
          return;
        }
        _wasHidden = false;
        // The page itself is rebuilt only here, before the warm-up, so that
        // nothing but the subject produces frames while a window is measured.
        setState(() {
          _mode = mode;
          _status = attempt == 1
              ? 'Measuring: ${mode.label}…'
              : 'Measuring: ${mode.label} (attempt $attempt)…';
        });
        await Future<void>.delayed(_warmUp);
        if (!mounted) {
          return;
        }
        final bool countDraws = mode == Mode.engineRedraw;
        final List<ThreadSample>? cpuBefore = await sampleThreads();
        final _RedrawCounts? drawsBefore = countDraws ? await _redrawCounts() : null;
        final _Accumulator accumulator = _Accumulator();
        _accumulator = accumulator;
        await Future<void>.delayed(_window);
        _accumulator = null;
        final _RedrawCounts? drawsAfter = countDraws ? await _redrawCounts() : null;
        final List<ThreadSample>? cpuAfter = await sampleThreads();
        if (!mounted) {
          return;
        }
        final _Result measured = accumulator.result(
          attempts: attempt,
          cpu: cpuBefore == null || cpuAfter == null
              ? null
              : ThreadCpu.between(cpuBefore, cpuAfter),
          redraws: drawsBefore == null || drawsAfter == null
              ? null
              : drawsAfter - drawsBefore,
        );
        final String? problem = _problemWith(mode, measured);
        results[mode] = problem == null ? measured : measured.withProblem(problem);
        if (problem == null) {
          break;
        }
        debugPrint('${mode.label}, attempt $attempt: $problem.');
      }
    }
    await _keepAwake(false);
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

  /// iOS and macOS, see [ReproNative.keepAwake].
  Future<void> _keepAwake(bool on) async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.macOS)) {
      return;
    }
    try {
      await ReproNative.keepAwake(on);
    } on PlatformException catch (error) {
      debugPrint('Could not keep the screen awake: ${error.message ?? error.code}');
    } on MissingPluginException {
      // No native side, for example in a widget test.
    }
  }

  /// macOS only, see [ReproNative.bringWindowToFront].
  Future<void> _bringWindowToFront() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) {
      return;
    }
    try {
      await ReproNative.bringWindowToFront();
    } on PlatformException catch (error) {
      debugPrint('Could not bring the window to the front: ${error.message ?? error.code}');
    } on MissingPluginException {
      // No native side, for example in a widget test.
    }
  }

  Future<_RedrawCounts?> _redrawCounts() async {
    try {
      final Map<Object?, Object?> stats = await ReproNative.engineRedrawStats();
      final Object? draws = stats['draws'];
      final Object? kicks = stats['watchdogKicks'];
      if (draws is int && kicks is int) {
        return _RedrawCounts(draws: draws, watchdogKicks: kicks);
      }
    } on PlatformException catch (error) {
      debugPrint('Could not read the redraw counts: ${error.message ?? error.code}');
    } on MissingPluginException {
      // No native side.
    }
    return null;
  }

  String _buildReport(Map<Mode, _Result> results) {
    final double refreshRate = View.of(context).display.refreshRate;
    final String buildMode = kProfileMode
        ? 'profile'
        : kReleaseMode
        ? 'release'
        : 'debug';
    final bool hasCpu = results.values.any((_Result r) => r.cpu != null);
    final bool separateUiThread = results.values.any(
      (_Result r) => r.cpu?.uiMicros != null,
    );
    final StringBuffer out = StringBuffer()
      ..writeln(
        'Platform: ${defaultTargetPlatform.name}, '
        'display: ${refreshRate.toStringAsFixed(0)} Hz, '
        'build mode: $buildMode',
      )
      ..writeln(
        'FrameTiming over ${_window.inSeconds} s per mode, '
        'after a ${_warmUp.inSeconds} s warm-up.',
      );
    if (hasCpu) {
      out.writeln(
        'CPU columns: CPU time per thread over the same window, as a share '
        'of one core. ${separateUiThread ? 'Dart runs on its own UI thread.' : 'Dart runs on the platform thread, so Main CPU includes it.'}',
      );
    }
    if (results.containsKey(Mode.engineRedraw)) {
      out.writeln(
        'Engine redraw frames never reach FrameTiming '
        "(Rasterizer::DrawLastLayerTrees doesn't report them), so that row's "
        'FrameTiming columns stay near 0. Its frame rate is the texture draw '
        'count under the table, and its cost is in the CPU columns.',
      );
    }
    out
      ..writeln()
      ..writeln(
        '| Mode | Frames/s | UI thread busy | Raster thread busy '
        '| Avg build (ms) | Avg raster (ms) '
        '| Main CPU | UI CPU | Raster CPU | Process CPU |',
      )
      ..writeln('| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |');
    for (final MapEntry<Mode, _Result> entry in results.entries) {
      final _Result r = entry.value;
      final ThreadCpu? cpu = r.cpu;
      out.writeln(
        '| ${entry.key.label} '
        '| ${r.framesPerSecond.toStringAsFixed(1)} '
        '| ${r.uiBusyPercent.toStringAsFixed(1)}% '
        '| ${r.rasterBusyPercent.toStringAsFixed(1)}% '
        '| ${r.averageBuildMs} '
        '| ${r.averageRasterMs} '
        '| ${r.cpuShare(cpu?.mainMicros)} '
        '| ${r.cpuShare(cpu?.uiMicros)} '
        '| ${r.cpuShare(cpu?.rasterMicros)} '
        '| ${r.cpuShare(cpu?.processMicros)} |',
      );
    }
    // Notes go under the table; run_all.sh carries them into the median.
    final List<String> notes = <String>[];
    for (final MapEntry<Mode, _Result> entry in results.entries) {
      final _Result r = entry.value;
      final _RedrawCounts? redraws = r.redraws;
      if (redraws != null) {
        notes.add(
          'Note: ${entry.key.label}: the engine drew the texture '
          '${redraws.draws} times (${(redraws.draws / r.seconds).toStringAsFixed(1)}/s), '
          'watchdog restarts: ${redraws.watchdogKicks}.',
        );
      }
      final String? problem = r.problem;
      if (problem != null) {
        notes.add(
          'Warning: ${entry.key.label}: $problem, after ${r.attempts} attempts. '
          'Treat this row as unreliable.',
        );
      } else if (r.attempts > 1) {
        notes.add('Note: ${entry.key.label}: measured again, valid on attempt ${r.attempts}.');
      }
    }
    if (notes.isNotEmpty) {
      out.writeln();
      notes.forEach(out.writeln);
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

  _Result result({required int attempts, ThreadCpu? cpu, _RedrawCounts? redraws}) {
    _stopwatch.stop();
    return _Result(
      frames: _frames,
      seconds: _stopwatch.elapsedMicroseconds / Duration.microsecondsPerSecond,
      buildMicros: _buildMicros,
      rasterMicros: _rasterMicros,
      attempts: attempts,
      cpu: cpu,
      redraws: redraws,
    );
  }
}

/// How often the engine drew the redraw texture, and how often the native
/// watchdog had to restart the loop.
@immutable
class _RedrawCounts {
  const _RedrawCounts({required this.draws, required this.watchdogKicks});

  final int draws;
  final int watchdogKicks;

  _RedrawCounts operator -(_RedrawCounts other) {
    return _RedrawCounts(
      draws: draws - other.draws,
      watchdogKicks: watchdogKicks - other.watchdogKicks,
    );
  }
}

class _Result {
  const _Result({
    required this.frames,
    required this.seconds,
    required this.buildMicros,
    required this.rasterMicros,
    required this.attempts,
    this.cpu,
    this.redraws,
    this.problem,
  });

  final int frames;
  final double seconds;
  final int buildMicros;
  final int rasterMicros;

  /// Which attempt this window came from.
  final int attempts;

  /// Per-thread CPU time over the window, where it could be read.
  final ThreadCpu? cpu;

  /// Engine redraw mode only: texture draws and watchdog restarts.
  final _RedrawCounts? redraws;

  /// Why this window can't be trusted, if every attempt failed.
  final String? problem;

  _Result withProblem(String problem) {
    return _Result(
      frames: frames,
      seconds: seconds,
      buildMicros: buildMicros,
      rasterMicros: rasterMicros,
      attempts: attempts,
      cpu: cpu,
      redraws: redraws,
      problem: problem,
    );
  }

  /// CPU time as a share of one core over the window, or a dash if unknown.
  String cpuShare(int? micros) => micros == null
      ? '–'
      : '${(micros / (seconds * 1e6) * 100).toStringAsFixed(1)}%';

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

/// Stand-in for an animation the engine drives on its own (#118135).
///
/// Shows an external texture that the native side marks as changed every time
/// the engine draws it. The engine serves those frames with
/// `Animator::DrawLastLayerTrees`: it draws the last layer tree again without
/// calling into the framework, so no Dart runs per frame. The texture is a
/// static ring, so this measures what a frame costs when Dart does nothing,
/// not what a finished feature would cost.
class EngineRedrawSubject extends StatefulWidget {
  const EngineRedrawSubject({super.key});

  @override
  State<EngineRedrawSubject> createState() => _EngineRedrawSubjectState();
}

class _EngineRedrawSubjectState extends State<EngineRedrawSubject> {
  int? _textureId;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final int id = await ReproNative.startEngineRedraw();
      if (!mounted) {
        await ReproNative.stopEngineRedraw();
        return;
      }
      setState(() {
        _textureId = id;
      });
    } on PlatformException catch (error) {
      debugPrint('Engine redraw did not start: ${error.message ?? error.code}');
    } on MissingPluginException {
      debugPrint('Engine redraw is not available on this platform.');
    }
  }

  @override
  void dispose() {
    if (_textureId != null) {
      unawaited(ReproNative.stopEngineRedraw());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final int? textureId = _textureId;
    return SizedBox.square(
      dimension: 36,
      child: textureId == null ? null : Texture(textureId: textureId),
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
