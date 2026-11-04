# spinner_repro

Repro for [flutter/flutter#17793](https://github.com/flutter/flutter/issues/17793):
how much an indeterminate `CircularProgressIndicator` costs per frame, and how
much of that a repaint-only implementation removes.

## Run everything with one command (macOS)

```sh
bash run_all.sh
```

It adds the platform folders, runs the widget test, then measures in profile
mode on macOS and on a connected Android phone (if any), with no taps needed.
Logs and result tables end up in `logs/`.

## Run by hand

```sh
flutter create --platforms=android,ios .   # adds platform folders, keeps these files
flutter run --profile                      # profile mode needs a real device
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

"UI thread busy" and "Raster thread busy" are the sums of
`FrameTiming.buildDuration` and `FrameTiming.rasterDuration` over the window,
as a share of the window.

Comparing the rows separates three costs:

- **Stock vs prototype:** the per-frame rebuild (theme lookups, new widgets and
  painter, ancestor walks in the `_controller` getter).
- **With vs without `RepaintBoundary`:** how much of the page gets repainted
  with the spinner. This page is small, so the effect is larger in real apps.
- **Raster column:** the rasterization and presentation cost, which neither
  change is expected to remove (see
  [#189535](https://github.com/flutter/flutter/issues/189535)).

## Per-thread CPU on Android (optional)

```sh
adb shell top -H -d 1 -p $(adb shell pidof com.example.spinner_repro)
```

Watch the `1.ui` and `1.raster` threads while each mode is measured.

## Test

```sh
flutter test
```

Counts the work done in 60 frames: the stock indicator rebuilds and creates a
new painter on every frame, the prototype does neither.

## When posting numbers

Include the device, OS version, `flutter --version`, and whether Impeller or
Skia was used.
