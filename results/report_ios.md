Platform: iOS, display: 60 Hz, build mode: profile
CPU columns: CPU time per thread over the same window, as a share of one core. Dart runs on the platform thread, so Main CPU includes it.
Engine redraw frames never reach FrameTiming (Rasterizer::DrawLastLayerTrees doesn't report them), so that row's FrameTiming columns stay near 0. Its frame rate is the texture draw count under the table, and its cost is in the CPU columns.
Median of 3 runs. Each run: FrameTiming over 10 s per mode, after a 2 s warm-up.

| Mode | Frames/s | UI thread busy | Raster thread busy | Avg build (ms) | Avg raster (ms) | Main CPU | UI CPU | Raster CPU | Process CPU |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Static ring (baseline) | 0.0 | 0.0% | 0.0% | – | – | 0.1% | – | 0.0% | 3.9% |
| Stock CircularProgressIndicator | 59.5 | 5.7% | 5.0% | 0.96 | 0.84 | 12.5% | – | 5.6% | 28.2% |
| Stock + RepaintBoundary | 59.5 | 4.5% | 5.0% | 0.76 | 0.84 | 11.4% | – | 5.7% | 27.0% |
| Prototype: repaint-only | 59.5 | 4.4% | 4.8% | 0.74 | 0.81 | 11.3% | – | 5.5% | 26.4% |
| Prototype + RepaintBoundary | 60.2 | 3.2% | 5.0% | 0.54 | 0.84 | 9.9% | – | 5.7% | 24.4% |
| Engine redraw, no Dart (texture) | 0.0 | 0.0% | 0.0% | – | – | 6.4% | – | 6.3% | 19.4% |

Avg build (ms) in each run:

| Mode | Run 1 | Run 2 | Run 3 |
| --- | ---: | ---: | ---: |
| Static ring (baseline) | – | – | – |
| Stock CircularProgressIndicator | 1.00 | 0.96 | 0.95 |
| Stock + RepaintBoundary | 0.77 | 0.76 | 0.65 |
| Prototype: repaint-only | 0.79 | 0.74 | 0.62 |
| Prototype + RepaintBoundary | 0.54 | 0.55 | 0.46 |
| Engine redraw, no Dart (texture) | – | – | – |

Process CPU in each run:

| Mode | Run 1 | Run 2 | Run 3 |
| --- | ---: | ---: | ---: |
| Static ring (baseline) | 3.9% | 3.8% | 4.2% |
| Stock CircularProgressIndicator | 28.3% | 27.2% | 28.2% |
| Stock + RepaintBoundary | 27.5% | 27.0% | 24.9% |
| Prototype: repaint-only | 27.5% | 26.4% | 22.6% |
| Prototype + RepaintBoundary | 25.3% | 24.4% | 22.8% |
| Engine redraw, no Dart (texture) | 19.4% | 19.8% | 18.6% |

Notes and warnings from the runs:

Run 1: Note: Engine redraw, no Dart (texture): the engine drew the texture 600 times (60.0/s), watchdog restarts: 0.
Run 2: Note: Engine redraw, no Dart (texture): the engine drew the texture 600 times (60.0/s), watchdog restarts: 0.
Run 3: Note: Engine redraw, no Dart (texture): the engine drew the texture 600 times (60.0/s), watchdog restarts: 0.
