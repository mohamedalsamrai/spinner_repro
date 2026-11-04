#!/usr/bin/env bash
# Runs the flutter/flutter#17793 repro end to end on a Mac.
#
#   bash run_all.sh                # macOS, then the Android phone, 3 runs each
#   bash run_all.sh android        # only the Android phone
#   RUNS=5 bash run_all.sh macos   # only macOS, 5 runs
#
# It adds the platform folders, runs the widget test, then measures in profile
# mode RUNS times per target (AUTORUN, so no taps are needed) and writes the
# median of the runs to logs/report_<target>.md. Per-run tables and full logs
# stay in logs/. Keep the app window visible and the phone unlocked and
# untouched until it finishes.

set -u
cd "$(dirname "$0")" || exit 1
mkdir -p logs

RUNS=${RUNS:-3}
TARGETS=("$@")
if [ ${#TARGETS[@]} -eq 0 ]; then
  TARGETS=(macos android)
fi

step() { printf '\n== %s\n' "$*"; }

# Runs the app once in profile mode on device $1 and saves its table as $2.
measure_once() {
  local device=$1 out=$2
  local log="${out%.md}.log"
  flutter run --profile -d "$device" --dart-define=AUTORUN=true < /dev/null > "$log" 2>&1 &
  local pid=$!
  local waited=0
  until grep -q END_REPORT "$log" 2>/dev/null; do
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "The run stopped before the report, see $log"
      return 1
    fi
    if [ "$waited" -ge 1200 ]; then
      echo "Timed out after 20 minutes, see $log"
      kill "$pid" 2>/dev/null
      return 1
    fi
    sleep 5
    waited=$((waited + 5))
  done
  # Strip the "flutter: " (macOS/iOS) or "I/flutter (pid): " (Android) prefix.
  sed -n '/BEGIN_REPORT/,/END_REPORT/p' "$log" \
    | sed -E 's/^[^:]*flutter( \( *[0-9]+\))?: ?//' \
    | grep -v -e BEGIN_REPORT -e END_REPORT > "$out"
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 0
}

# Writes the median of the per-run tables (arguments 2 and on) to $1, plus the
# average build time of every run so the spread is visible.
write_median() {
  /usr/bin/python3 - "$@" <<'PY'
import statistics
import sys

out, paths = sys.argv[1], sys.argv[2:]
columns = ['Frames/s', 'UI thread busy', 'Raster thread busy',
           'Avg build (ms)', 'Avg raster (ms)']


def parse(path):
    rows = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line.startswith('| ') or line.startswith(('| Mode', '| ---')):
                continue
            cells = [c.strip() for c in line.strip('|').split('|')]
            rows[cells[0]] = [
                None if c in ('', '–', '-') else float(c.rstrip('%'))
                for c in cells[1:6]
            ]
    return rows


def fmt(value, column):
    if value is None:
        return '–'
    if column == 0:
        return f'{value:.1f}'
    if column in (1, 2):
        return f'{value:.1f}%'
    return f'{value:.2f}'


with open(paths[0]) as f:
    platform = next((line.strip() for line in f if line.strip()), '')
runs = [parse(p) for p in paths]
modes = list(runs[0])


def median(mode, column):
    values = [r.get(mode, [None] * 5)[column] for r in runs]
    present = [v for v in values if v is not None]
    # When most runs had no frames for this mode, an average is meaningless.
    if len(present) * 2 <= len(values):
        return None
    return statistics.median(present)


lines = [
    platform,
    f'Median of {len(runs)} runs. Each run: FrameTiming over 10 s per mode, '
    'after a 2 s warm-up.',
    '',
    '| Mode | ' + ' | '.join(columns) + ' |',
    '| --- |' + ' ---: |' * len(columns),
]
for mode in modes:
    lines.append(f'| {mode} | '
                 + ' | '.join(fmt(median(mode, c), c) for c in range(5)) + ' |')
lines += [
    '',
    'Avg build (ms) in each run:',
    '',
    '| Mode | ' + ' | '.join(f'Run {i + 1}' for i in range(len(runs))) + ' |',
    '| --- |' + ' ---: |' * len(runs),
]
for mode in modes:
    lines.append(f'| {mode} | '
                 + ' | '.join(fmt(r.get(mode, [None] * 5)[3], 3) for r in runs)
                 + ' |')
with open(out, 'w') as f:
    f.write('\n'.join(lines) + '\n')
PY
}

# Measures target $1 on device $2 RUNS times and saves the median report.
measure_target() {
  local target=$1 device=$2
  local reports=()
  local i out
  step "Measuring on $target, $RUNS runs. The first build can take a few minutes."
  for ((i = 1; i <= RUNS; i++)); do
    out="logs/report_${target}_run$i.md"
    echo "Run $i of $RUNS..."
    measure_once "$device" "$out" || return 1
    reports+=("$out")
    if [ "$target" = macos ]; then
      pkill -x spinner_repro 2>/dev/null
      sleep 2
    fi
  done
  write_median "logs/report_$target.md" "${reports[@]}"
  echo "Saved logs/report_$target.md:"
  cat "logs/report_$target.md"
}

# Prints the id of the first physical Android device, if any.
find_android() {
  flutter devices --machine 2>/dev/null | /usr/bin/python3 -c '
import json, sys
try:
    devices = json.load(sys.stdin)
except ValueError:
    devices = []
for d in devices:
    if str(d.get("targetPlatform", "")).startswith("android") and not d.get("emulator"):
        print(d["id"])
        break
'
}

# Prints the path of adb, if it can be found.
find_adb() {
  if command -v adb > /dev/null 2>&1; then
    command -v adb
  elif [ -n "${ANDROID_HOME:-}" ] && [ -x "$ANDROID_HOME/platform-tools/adb" ]; then
    echo "$ANDROID_HOME/platform-tools/adb"
  elif [ -x "$HOME/Library/Android/sdk/platform-tools/adb" ]; then
    echo "$HOME/Library/Android/sdk/platform-tools/adb"
  fi
}

measure_android() {
  local id adb previous=""
  id=$(find_android)
  if [ -z "$id" ]; then
    step "No Android phone found. Check the cable, USB debugging, and the \"Allow USB debugging\" prompt on the phone, then run: bash run_all.sh android"
    return 1
  fi
  adb=$(find_adb)
  if [ -n "$adb" ]; then
    # Keep the screen on while plugged in so it can't sleep mid-run, and put
    # the phone's previous setting back afterwards.
    previous=$("$adb" -s "$id" shell settings get global stay_on_while_plugged_in | tr -d '\r')
    "$adb" -s "$id" shell settings put global stay_on_while_plugged_in 7
    "$adb" -s "$id" shell input keyevent KEYCODE_WAKEUP
  else
    echo "adb wasn't found, so keep the phone screen on yourself during the runs."
  fi
  measure_target android "$id"
  local status=$?
  if [ -n "$adb" ]; then
    case "$previous" in
      '' | null) previous=0 ;;
    esac
    "$adb" -s "$id" shell settings put global stay_on_while_plugged_in "$previous"
  fi
  return "$status"
}

step "Flutter version"
flutter --version 2>&1 | tee logs/env.txt

step "Creating platform folders"
if ! flutter create --platforms=android,macos . > logs/create.txt 2>&1; then
  echo "flutter create failed, see logs/create.txt"
  exit 1
fi

step "Widget test"
flutter test 2>&1 | tee logs/test.txt

for target in "${TARGETS[@]}"; do
  case "$target" in
    macos) measure_target macos macos ;;
    android) measure_android ;;
    *) echo "Unknown target: $target (use macos or android)" ;;
  esac
done

step "Done. Logs are in $(pwd)/logs"
