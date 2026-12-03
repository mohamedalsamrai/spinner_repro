# spinner_repro

Repro for [flutter/flutter#17793](https://github.com/flutter/flutter/issues/17793):
how much an indeterminate `CircularProgressIndicator` costs per frame, and how
much of that a repaint-only implementation removes. On iOS and macOS it also
measures frames that run no Dart at all, as the floor for an engine-driven
animation ([flutter/flutter#118135](https://github.com/flutter/flutter/issues/118135)).

## Run everything with one command (macOS)

```sh
bash run_all.sh
```

It adds the platform folders, runs the widget test, then measures in profile
mode on macOS, a connected iPhone and a connected Android phone (each only if
it's there), with no taps needed. Logs and result tables end up in `logs/`.
`bash run_all.sh ios` measures only the iPhone.

On macOS the window has to stay visible, because macOS stops drawing a window
that is fully covered and the app then measures close to nothing. The app puts
its window in front before each mode and waits while it's hidden. Don't start
the script from a full-screen terminal, since the window then opens in another
space. The script keeps the Mac's display awake (`caffeinate`), and the app
keeps the iPhone from auto-locking while it measures. On Android, turn on
"Stay awake" in the developer options.

A mode is measured again (3 attempts in all) if the window was hidden during
it, or if an animated mode ran below 80% of the display's refresh rate. A row
that still failed gets a warning under the table, and the median report keeps
those warnings.

The iPhone needs signing once. Open `ios/Runner.xcworkspace` in Xcode, select
the Runner target, and pick your team under Signing & Capabilities. If Xcode
can't register `com.example.spinnerRepro`, change the bundle identifier there.
`flutter create` may also ask which certificate to use. The answer is saved,
and the names of your certificates end up in `logs/create.txt`, so leave that
file out when you share logs.

The native part (`packages/repro_native`) builds with CocoaPods, or with Swift
Package Manager if it's turned on in your Flutter config.

## Run by hand

```sh
flutter create --platforms=android,ios,macos .   # adds platform folders, keeps these files
flutter run --profile                            # profile mode needs a real device
```

Tap **Run all** and don't touch the screen for about a minute, or start it
without a tap: `flutter run --profile --dart-define=AUTORUN=true`. Each mode warms
up for 2 s and is measured for 10 s. The results are shown on screen and printed
to the console as a Markdown table.

## What it compares

| Mode | What it is |
| --- | --- |
| Static ring (baseline) | Same size and color, never changes. Should produce no frames. |
| Stock `CircularProgressIndicator` | The framework widget as is. |
| Stock + `RepaintBoundary` | The same widget in its own layer. |
| Prototype: repaint-only | Same arc, painted by a `CustomPainter(repaint: controller)`: built once, paint-only per tick. |
| Prototype + `RepaintBoundary` | The prototype in its own layer. |
| Engine redraw, no Dart (texture) | iOS and macOS only. The engine redraws the last frame on every vsync without calling into Dart. See below. |

Comparing the rows separates the costs:

- **Stock vs prototype:** the per-frame rebuild (theme lookups, new widgets and
  painter, ancestor walks in the `_controller` getter).
- **With vs without `RepaintBoundary`:** how much of the page gets repainted
  with the spinner. This page is small, so the effect is larger in real apps.
- **Prototype + `RepaintBoundary` vs engine redraw:** the Dart work that is
  left after the framework fix, which only an engine-driven animation can
  remove.
- **Raster column:** the rasterization and presentation cost, which none of
  these changes is expected to remove (see
  [#189535](https://github.com/flutter/flutter/issues/189535)).

## Columns

"UI thread busy" and "Raster thread busy" are the sums of
`FrameTiming.buildDuration` and `FrameTiming.rasterDuration` over the window,
as a share of the window. That is wall time, not CPU time.

"Main CPU", "UI CPU", "Raster CPU" and "Process CPU" are the CPU time each
thread used over the same window, as a share of one core. On iOS and macOS
`repro_native` reads it with `task_threads` and `thread_info`. On Android the
app reads `/proc/self/task`. Flutter runs Dart on the platform thread by
default, so "Main CPU" includes the Dart UI work and "UI CPU" shows a dash.
"Process CPU" counts every thread, so it's the closest number to battery cost.

## The engine redraw mode

`repro_native` registers an external texture, a static ring drawn once. Every
time the engine draws it (`copyPixelBuffer`, on the raster thread), the plugin
calls `textureFrameAvailable` on the platform thread. The engine handles that
with `ScheduleFrame(false)`, and at the next vsync
`Animator::DrawLastLayerTrees` draws the last layer tree again without calling
into the framework. So the window has a frame per vsync and no build, layout
or paint in Dart. `video_player_avfoundation` keeps its textures refreshing
the same way.

Under the table the report says how many times the engine drew the texture in
the window, and how many times the watchdog had to restart the loop. If the
loop works, the draws per second match the refresh rate and there are no
restarts.

To check that the frames take that path, record a timeline in DevTools (or
Instruments) during that mode. It should show `Animator::DrawLastLayerTrees`
on every frame and no `BeginFrame`.

What to keep in mind when reading that row:

- The engine doesn't report FrameTiming for these frames at all:
  `Rasterizer::DrawLastLayerTrees` draws them but never calls
  `OnFrameRasterized`. So that row's FrameTiming columns stay near 0. Take
  its frame rate from the texture draw count and its cost from the CPU
  columns.
- The texture never changes, so the GPU does a little less than it would for a
  moving arc. The engine still wraps and composites the texture every frame.
- The plugin adds one call to the platform thread per frame, plus a 4 Hz
  watchdog that restarts the loop if a frame is skipped. An engine-driven
  animation wouldn't need either, so "Main CPU" in that row is a bit high.
- On macOS each frame is committed to Core Animation on the platform thread,
  so "Main CPU" won't reach 0 there even with no Dart running.
- Android isn't implemented yet. It needs a Kotlin side that produces texture
  frames. The CPU columns still work there for the other rows.

## Test

```sh
flutter test
```

Counts the work done in 60 frames: the stock indicator rebuilds and creates a
new painter on every frame, the prototype does neither.

## When posting numbers

Include the device, OS version, `flutter --version`, and whether Impeller or
Skia was used.
