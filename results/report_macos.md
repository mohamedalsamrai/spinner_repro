Platform: macOS, display: 60 Hz, build mode: profile
CPU columns: CPU time per thread over the same window, as a share of one core. Dart runs on the platform thread, so Main CPU includes it.
Engine redraw frames never reach FrameTiming (Rasterizer::DrawLastLayerTrees doesn't report them), so that row's FrameTiming columns stay near 0. Its frame rate is the texture draw count under the table, and its cost is in the CPU columns.
Median of 3 runs. Each run: FrameTiming over 10 s per mode, after a 2 s warm-up.

| Mode | Frames/s | UI thread busy | Raster thread busy | Avg build (ms) | Avg raster (ms) | Main CPU | UI CPU | Raster CPU | Process CPU |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Static ring (baseline) | 0.0 | 0.0% | 0.0% | – | – | 0.0% | – | 0.0% | 0.0% |
| Stock CircularProgressIndicator | 59.8 | 3.8% | 5.4% | 0.64 | 0.90 | 8.8% | – | 4.5% | 16.5% |
| Stock + RepaintBoundary | 59.8 | 2.6% | 4.9% | 0.44 | 0.82 | 7.1% | – | 4.1% | 13.7% |
| Prototype: repaint-only | 59.9 | 3.0% | 5.3% | 0.50 | 0.89 | 7.9% | – | 4.5% | 15.6% |
| Prototype + RepaintBoundary | 60.2 | 2.1% | 5.2% | 0.34 | 0.87 | 6.8% | – | 4.4% | 14.2% |
| Engine redraw, no Dart (texture) | 0.0 | 0.0% | 0.0% | – | – | 4.9% | – | 5.1% | 12.1% |

Avg build (ms) in each run:

| Mode | Run 1 | Run 2 | Run 3 |
| --- | ---: | ---: | ---: |
| Static ring (baseline) | – | – | – |
| Stock CircularProgressIndicator | 0.60 | 0.64 | 0.64 |
| Stock + RepaintBoundary | 0.44 | 0.44 | 0.44 |
| Prototype: repaint-only | 0.50 | 0.54 | 0.48 |
| Prototype + RepaintBoundary | 0.35 | 0.34 | 0.34 |
| Engine redraw, no Dart (texture) | – | – | – |

Process CPU in each run:

| Mode | Run 1 | Run 2 | Run 3 |
| --- | ---: | ---: | ---: |
| Static ring (baseline) | 0.0% | 0.0% | 0.0% |
| Stock CircularProgressIndicator | 15.4% | 16.5% | 16.5% |
| Stock + RepaintBoundary | 13.7% | 13.5% | 14.0% |
| Prototype: repaint-only | 15.6% | 16.9% | 14.7% |
| Prototype + RepaintBoundary | 15.2% | 13.9% | 14.2% |
| Engine redraw, no Dart (texture) | 10.7% | 13.4% | 12.1% |

Notes and warnings from the runs:

Run 1: Note: Engine redraw, no Dart (texture): the engine drew the texture 600 times (60.0/s), watchdog restarts: 0.
Run 2: Note: Engine redraw, no Dart (texture): the engine drew the texture 600 times (60.0/s), watchdog restarts: 0.
Run 3: Note: Engine redraw, no Dart (texture): the engine drew the texture 600 times (60.0/s), watchdog restarts: 0.
