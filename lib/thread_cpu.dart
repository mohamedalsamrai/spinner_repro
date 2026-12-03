// Per-thread CPU time, so the repro can report CPU per thread instead of
// FrameTiming wall time.
//
// iOS and macOS read it through the repro_native plugin (task_threads and
// thread_info). Android reads /proc/self/task, so it needs no native code.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:repro_native/repro_native.dart';

/// The CPU time one thread had used when it was sampled.
@immutable
class ThreadSample {
  const ThreadSample({
    required this.id,
    required this.name,
    required this.isPlatform,
    required this.cpuMicros,
  });

  final int id;
  final String name;

  /// Whether this is the platform (main) thread.
  final bool isPlatform;

  /// User plus system CPU time, in microseconds.
  final int cpuMicros;
}

/// CPU time used by the threads of this process between two samples.
@immutable
class ThreadCpu {
  const ThreadCpu({
    required this.mainMicros,
    required this.uiMicros,
    required this.rasterMicros,
    required this.processMicros,
  });

  factory ThreadCpu.between(List<ThreadSample> before, List<ThreadSample> after) {
    final Map<int, int> start = <int, int>{
      for (final ThreadSample sample in before) sample.id: sample.cpuMicros,
    };
    int main = 0;
    int? ui;
    int raster = 0;
    int process = 0;
    for (final ThreadSample sample in after) {
      // Threads that started during the window count in full. Threads that
      // ended during it are missing from `after`, which only loses a little.
      final int used = math.max(0, sample.cpuMicros - (start[sample.id] ?? 0));
      process += used;
      if (sample.isPlatform) {
        main += used;
      } else if (sample.name.endsWith('.raster')) {
        raster += used;
      } else if (sample.name.endsWith('.ui')) {
        ui = (ui ?? 0) + used;
      }
    }
    return ThreadCpu(
      mainMicros: main,
      uiMicros: ui,
      rasterMicros: raster,
      processMicros: process,
    );
  }

  /// The platform thread. Flutter runs Dart on it by default on iOS, Android
  /// and macOS, so this includes the Dart UI work too.
  final int mainMicros;

  /// A separate Dart UI thread (named `*.ui`), or null when there is none
  /// because Dart runs on the platform thread.
  final int? uiMicros;

  /// The raster thread (named `*.raster`).
  final int rasterMicros;

  /// Every thread in the process, the ones above included.
  final int processMicros;
}

/// Samples the CPU time of every thread in this process, or returns null
/// where that isn't supported.
Future<List<ThreadSample>?> sampleThreads() async {
  if (kIsWeb) {
    return null;
  }
  try {
    if (Platform.isIOS || Platform.isMacOS) {
      final List<Map<Object?, Object?>> raw = await ReproNative.threadTimes();
      return raw.map(_sampleFromNative).whereType<ThreadSample>().toList();
    }
    if (Platform.isAndroid) {
      return _sampleProcSelfTask();
    }
  } on PlatformException catch (error) {
    debugPrint('Could not read thread CPU times: ${error.message ?? error.code}');
  } on MissingPluginException {
    debugPrint('Thread CPU times are not available on this platform.');
  } on FileSystemException catch (error) {
    debugPrint('Could not read /proc/self/task: ${error.message}');
  }
  return null;
}

ThreadSample? _sampleFromNative(Map<Object?, Object?> entry) {
  final Object? id = entry['id'];
  final Object? name = entry['name'];
  final Object? isPlatform = entry['platform'];
  final Object? cpuMicros = entry['cpuMicros'];
  if (id is! int || name is! String || isPlatform is! bool || cpuMicros is! int) {
    return null;
  }
  return ThreadSample(
    id: id,
    name: name,
    isPlatform: isPlatform,
    cpuMicros: cpuMicros,
  );
}

/// Android: `/proc/self/task/<tid>/stat` has the thread name and its user and
/// system time in clock ticks. USER_HZ is 100 on Android, so a tick is 10 ms.
List<ThreadSample> _sampleProcSelfTask() {
  const int microsPerTick = 10000;
  final List<ThreadSample> samples = <ThreadSample>[];
  for (final FileSystemEntity entry in Directory('/proc/self/task').listSync()) {
    final int? tid = int.tryParse(entry.path.split('/').last);
    final String? stat = _readOrNull('${entry.path}/stat');
    if (tid == null || stat == null) {
      continue;
    }
    // Field 2 is the name in parentheses and can contain spaces, so the other
    // fields are read from after the last ')'.
    final int open = stat.indexOf('(');
    final int close = stat.lastIndexOf(')');
    if (open < 0 || close < open || close + 2 > stat.length) {
      continue;
    }
    // fields[0] is field 3 (state), so utime (14) and stime (15) are at 11 and 12.
    final List<String> fields = stat.substring(close + 2).split(' ');
    if (fields.length < 13) {
      continue;
    }
    final int? utime = int.tryParse(fields[11]);
    final int? stime = int.tryParse(fields[12]);
    if (utime == null || stime == null) {
      continue;
    }
    samples.add(
      ThreadSample(
        id: tid,
        name: stat.substring(open + 1, close),
        isPlatform: tid == pid,
        cpuMicros: (utime + stime) * microsPerTick,
      ),
    );
  }
  return samples;
}

/// Reads a file, or returns null if it's gone (a thread can end mid-listing).
String? _readOrNull(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return null;
  }
}
