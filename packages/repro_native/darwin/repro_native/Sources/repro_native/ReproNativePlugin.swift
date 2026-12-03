// Test-only native helpers for spinner_repro (iOS and macOS). Not for apps.
//
// 1. Engine redraw: an external texture that asks the engine for a new frame
//    every time the engine draws it. The engine serves those requests with
//    Animator::DrawLastLayerTrees, which draws the last layer tree again
//    without calling into Dart. That is roughly the per-frame cost of an
//    animation the engine drives on its own (flutter/flutter#118135), with no
//    build, layout or paint in Dart. video_player_avfoundation keeps its
//    texture refreshing the same way (TextureBasedVideoPlayer.copyPixelBuffer).
//
// 2. Thread times: the CPU time of every thread in this process, so the repro
//    can report CPU per thread instead of FrameTiming wall time.

import CoreGraphics
import CoreVideo
import Darwin
import Foundation

#if os(iOS)
  import Flutter
  import UIKit
#elseif os(macOS)
  import AppKit
  import FlutterMacOS
#else
  #error("Unsupported platform.")
#endif

public final class ReproNativePlugin: NSObject, FlutterPlugin {
  private let textureRegistry: FlutterTextureRegistry

  private var texture: RedrawTexture?
  private var textureId: Int64 = 0
  private var running = false
  private var lastDraw: TimeInterval = 0
  private var watchdog: Timer?

  // Totals since launch, read before and after a window to check the loop.
  private var drawCount = 0
  private var watchdogKicks = 0

  #if os(macOS)
    private var awakeActivity: NSObjectProtocol?
  #endif

  init(textureRegistry: FlutterTextureRegistry) {
    self.textureRegistry = textureRegistry
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
      let textures = registrar.textures()
    #else
      let messenger = registrar.messenger
      let textures = registrar.textures
    #endif
    let channel = FlutterMethodChannel(
      name: "spinner_repro/native", binaryMessenger: messenger)
    let instance = ReproNativePlugin(textureRegistry: textures)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startEngineRedraw":
      if let id = startEngineRedraw() {
        result(NSNumber(value: id))
      } else {
        result(
          FlutterError(
            code: "no_texture",
            message: "Could not create the pixel buffer for the texture.",
            details: nil))
      }
    case "stopEngineRedraw":
      stopEngineRedraw()
      result(nil)
    case "engineRedrawStats":
      result(["draws": drawCount, "watchdogKicks": watchdogKicks])
    case "bringWindowToFront":
      bringWindowToFront()
      result(nil)
    case "keepAwake":
      keepAwake((call.arguments as? Bool) ?? false)
      result(nil)
    case "threadTimes":
      // Method calls arrive on the platform thread, so this is its port.
      let platformThread = pthread_mach_thread_np(pthread_self())
      result(ThreadTimes.snapshot(platformThread: platformThread))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: Engine redraw

  private func startEngineRedraw() -> Int64? {
    if texture == nil {
      guard let pixelBuffer = Self.makeRingPixelBuffer(size: 108) else { return nil }
      let newTexture = RedrawTexture(pixelBuffer: pixelBuffer) { [weak self] in
        // Called on the raster thread. Textures are driven from the platform thread.
        DispatchQueue.main.async { self?.textureWasDrawn() }
      }
      // No failure value to check here: iOS numbers textures from 0, so the
      // first texture there is id 0. macOS uses the texture's address.
      texture = newTexture
      textureId = textureRegistry.register(newTexture)
    }
    running = true
    lastDraw = ProcessInfo.processInfo.systemUptime
    textureRegistry.textureFrameAvailable(textureId)
    startWatchdog()
    return textureId
  }

  private func stopEngineRedraw() {
    running = false
    watchdog?.invalidate()
    watchdog = nil
    if texture != nil {
      textureRegistry.unregisterTexture(textureId)
      texture = nil
      textureId = 0
    }
  }

  /// The engine drew the texture, so ask for the next frame. The request is
  /// served at the next vsync, which keeps the loop at the display's rate.
  private func textureWasDrawn() {
    lastDraw = ProcessInfo.processInfo.systemUptime
    drawCount += 1
    if running {
      textureRegistry.textureFrameAvailable(textureId)
    }
  }

  /// Restarts the loop if a frame was skipped, for example before the Texture
  /// widget is on screen or while the window is hidden.
  private func startWatchdog() {
    watchdog?.invalidate()
    watchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      guard let plugin = self, plugin.running else { return }
      if ProcessInfo.processInfo.systemUptime - plugin.lastDraw > 0.25 {
        plugin.watchdogKicks += 1
        plugin.textureRegistry.textureFrameAvailable(plugin.textureId)
      }
    }
  }

  /// Keeps the screen on while measuring. A locked iPhone or a sleeping Mac
  /// display hides the app, and its windows then measure nothing.
  private func keepAwake(_ on: Bool) {
    #if os(iOS)
      UIApplication.shared.isIdleTimerDisabled = on
    #else
      if on, awakeActivity == nil {
        awakeActivity = ProcessInfo.processInfo.beginActivity(
          options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
          reason: "spinner_repro is measuring")
      } else if !on, let activity = awakeActivity {
        ProcessInfo.processInfo.endActivity(activity)
        awakeActivity = nil
      }
    #endif
  }

  /// macOS stops drawing a window that is fully covered, so a run started
  /// from a terminal can end up measuring nothing. This puts the window in
  /// front without taking focus from the terminal. iOS has nothing to do.
  private func bringWindowToFront() {
    #if os(macOS)
      let windows = NSApplication.shared.windows
      let window = windows.first { $0.isVisible } ?? windows.first
      window?.orderFrontRegardless()
    #endif
  }

  /// A ring like the static baseline, drawn once. The engine gets this same
  /// buffer on every frame.
  private static func makeRingPixelBuffer(size: Int) -> CVPixelBuffer? {
    let attributes: [String: Any] = [
      kCVPixelBufferMetalCompatibilityKey as String: true,
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA,
      attributes as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard
      let base = CVPixelBufferGetBaseAddress(buffer),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: base,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue),
      // The default Material 3 primary color, 0xFF6750A4.
      let color = CGColor(colorSpace: colorSpace, components: [0.404, 0.314, 0.643, 1.0])
    else { return nil }

    let side = CGFloat(size)
    // Same proportions as the spinner: a 4 px stroke in a 36 px box.
    let lineWidth = side * 4 / 36
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    context.clear(bounds)
    context.setStrokeColor(color)
    context.setLineWidth(lineWidth)
    context.strokeEllipse(in: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
    return buffer
  }
}

/// Hands the engine the same pixel buffer on every frame and reports each
/// draw. The engine calls copyPixelBuffer on the raster thread.
final class RedrawTexture: NSObject, FlutterTexture {
  private let pixelBuffer: CVPixelBuffer
  private let onDraw: () -> Void

  init(pixelBuffer: CVPixelBuffer, onDraw: @escaping () -> Void) {
    self.pixelBuffer = pixelBuffer
    self.onDraw = onDraw
    super.init()
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    onDraw()
    // The engine takes ownership of the returned reference.
    return Unmanaged.passRetained(pixelBuffer)
  }
}

/// CPU time used so far by each thread of this process.
enum ThreadTimes {
  static func snapshot(platformThread: mach_port_t) -> [[String: Any]] {
    let task = mach_task_self_
    var threadList: thread_act_array_t?
    var threadCount: mach_msg_type_number_t = 0
    guard task_threads(task, &threadList, &threadCount) == KERN_SUCCESS,
      let threads = threadList
    else { return [] }
    defer {
      let size = vm_size_t(Int(threadCount) * MemoryLayout<thread_act_t>.stride)
      vm_deallocate(task, vm_address_t(UInt(bitPattern: threads)), size)
    }

    var samples: [[String: Any]] = []
    for index in 0..<Int(threadCount) {
      let thread = threads[index]
      defer { mach_port_deallocate(task, thread) }

      var info = thread_basic_info()
      var infoCount = mach_msg_type_number_t(
        MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
      let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) {
          thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &infoCount)
        }
      }
      guard status == KERN_SUCCESS else { continue }

      let seconds = Int(info.user_time.seconds) + Int(info.system_time.seconds)
      let micros = Int(info.user_time.microseconds) + Int(info.system_time.microseconds)
      samples.append([
        "id": Int(thread),
        "name": threadName(thread),
        "platform": thread == platformThread,
        "cpuMicros": seconds * 1_000_000 + micros,
      ])
    }
    return samples
  }

  private static func threadName(_ thread: thread_act_t) -> String {
    let handle: pthread_t? = pthread_from_mach_thread_np(thread)
    guard let pthread = handle else { return "" }
    let capacity = 64
    var buffer = [CChar](repeating: 0, count: capacity)
    guard pthread_getname_np(pthread, &buffer, capacity) == 0 else { return "" }
    return String(cString: buffer)
  }
}
