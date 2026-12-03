// Test-only native helpers for spinner_repro. iOS and macOS only.

import 'package:flutter/services.dart';

/// Calls into the native side of this package.
abstract final class ReproNative {
  static const MethodChannel _channel = MethodChannel('spinner_repro/native');

  /// Registers an external texture that asks the engine for a new frame each
  /// time it is drawn, and returns its id for a [Texture] widget.
  ///
  /// The engine serves those requests by drawing the last layer tree again,
  /// without calling into Dart, so the frames have no build, layout or paint.
  static Future<int> startEngineRedraw() async {
    final int? id = await _channel.invokeMethod<int>('startEngineRedraw');
    if (id == null) {
      throw PlatformException(
        code: 'no_texture',
        message: 'The native side returned no texture id.',
      );
    }
    return id;
  }

  /// Stops the frame requests and unregisters the texture.
  static Future<void> stopEngineRedraw() async {
    await _channel.invokeMethod<void>('stopEngineRedraw');
  }

  /// Totals since launch: `draws` (times the engine drew the texture) and
  /// `watchdogKicks` (times the loop had to be restarted). Read them before
  /// and after a window; draws per second should match the refresh rate.
  static Future<Map<Object?, Object?>> engineRedrawStats() async {
    return await _channel.invokeMapMethod<Object?, Object?>('engineRedrawStats') ??
        <Object?, Object?>{};
  }

  /// Keeps the screen on while [on] is true: no auto-lock on iOS, no display
  /// sleep on macOS. A locked phone or a sleeping display hides the app.
  static Future<void> keepAwake(bool on) async {
    await _channel.invokeMethod<void>('keepAwake', on);
  }

  /// macOS: puts the app window in front of other windows without taking
  /// focus, because macOS stops drawing a window that is fully covered. Does
  /// nothing on iOS.
  static Future<void> bringWindowToFront() async {
    await _channel.invokeMethod<void>('bringWindowToFront');
  }

  /// The CPU time used so far by each thread of this process.
  ///
  /// Each entry has `id` (int), `name` (String), `platform` (bool, true for
  /// the platform thread) and `cpuMicros` (int, user plus system time).
  static Future<List<Map<Object?, Object?>>> threadTimes() async {
    final List<Object?> raw =
        await _channel.invokeListMethod<Object?>('threadTimes') ?? <Object?>[];
    return raw.whereType<Map<Object?, Object?>>().toList();
  }
}
