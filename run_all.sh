#!/usr/bin/env bash
# Runs the flutter/flutter#17793 repro end to end on a Mac.
#
#   bash run_all.sh                # macOS, then the iPhone, then the Android
#                                  # phone (each if connected), 3 runs each
#   bash run_all.sh ios            # only the iPhone
#   RUNS=5 bash run_all.sh macos   # only macOS, 5 runs
#
# It adds the platform folders, runs the widget test, then measures in profile
# mode RUNS times per target (AUTORUN, so no taps are needed) and writes the
# median of the runs to logs/report_<target>.md. Per-run tables and full logs
# stay in logs/. Keep the app window visible and the phones unlocked and
# untouched until it finishes.

set -u
cd "$(dirname "$0")" || exit 1
mkdir -p logs

# Keep the Mac's display and system awake until this script ends. A sleeping
# display hides the app window, and its windows then measure nothing.
if command -v caffeinate > /dev/null 2>&1; then
  caffeinate -d -i -w $$ &
fi

RUNS=${RUNS:-3}
TARGETS=("$@")
if [ ${#TARGETS[@]} -eq 0 ]; then
  TARGETS=(macos ios android)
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
# average build time and process CPU of every run so the spread is visible.
write_median() {
  /usr/bin/python3 - "$@" <<'PY'
import statistics
import sys

out, paths = sys.argv[1], sys.argv[2:]


def parse(path):
    """Returns the lines above the table, its column names, its rows and the
    notes and warnings under it."""
    header, columns, rows, notes = [], [], {}, []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line.startswith('| Mode'):
                columns = [c.strip() for c in line.strip('|').split('|')][1:]
            elif line.startswith('| ---'):
                continue
            elif line.startswith('| '):
                cells = [c.strip() for c in line.strip('|').split('|')]
                rows[cells[0]] = cells[1:]
            elif line and not columns:
                header.append(line)
            elif line:
                notes.append(line)
    return header, columns, rows, notes


def number(cell):
    try:
        return float(cell.rstrip('%'))
    except ValueError:
        return None  # '–' or anything else that isn't a number


def value(rows, mode, index):
    cells = rows.get(mode, [])
    return number(cells[index]) if index < len(cells) else None


def fmt(number_or_none, column):
    if number_or_none is None:
        return '–'
    if column.endswith('(ms)'):
        return f'{number_or_none:.2f}'
    if column == 'Frames/s':
        return f'{number_or_none:.1f}'
    return f'{number_or_none:.1f}%'


runs = [parse(p) for p in paths]
header, columns, first_rows, _ = runs[0]
modes = list(first_rows)


def median(mode, index):
    values = [value(rows, mode, index) for _, _, rows, _ in runs]
    present = [v for v in values if v is not None]
    # When most runs had no value here (no frames, no CPU data), a median
    # means nothing.
    if len(present) * 2 <= len(values):
        return None
    return statistics.median(present)


lines = [line for line in header if not line.startswith('FrameTiming over')]
lines += [
    f'Median of {len(runs)} runs. Each run: FrameTiming over 10 s per mode, '
    'after a 2 s warm-up.',
    '',
    '| Mode | ' + ' | '.join(columns) + ' |',
    '| --- |' + ' ---: |' * len(columns),
]
for mode in modes:
    lines.append(f'| {mode} | '
                 + ' | '.join(fmt(median(mode, i), c) for i, c in enumerate(columns))
                 + ' |')
for column in ('Avg build (ms)', 'Process CPU'):
    if column not in columns:
        continue
    index = columns.index(column)
    lines += [
        '',
        f'{column} in each run:',
        '',
        '| Mode | ' + ' | '.join(f'Run {i + 1}' for i in range(len(runs))) + ' |',
        '| --- |' + ' ---: |' * len(runs),
    ]
    for mode in modes:
        lines.append(f'| {mode} | '
                     + ' | '.join(fmt(value(rows, mode, index), column)
                                  for _, _, rows, _ in runs)
                     + ' |')
run_notes = [f'Run {i + 1}: {note}' for i, (_, _, _, notes) in enumerate(runs)
             for note in notes]
if run_notes:
    lines += ['', 'Notes and warnings from the runs:', ''] + run_notes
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
  if [ "$target" = macos ]; then
    echo "The app window comes to the front before each mode. Leave it visible"
    echo "(macOS stops drawing covered windows), and don't run this from a"
    echo "full-screen terminal, since the window opens in another space."
  fi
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

# Prints the id of the first physical iOS device, if any.
find_ios() {
  flutter devices --machine 2>/dev/null | /usr/bin/python3 -c '
import json, sys
try:
    devices = json.load(sys.stdin)
except ValueError:
    devices = []
for d in devices:
    if d.get("targetPlatform") == "ios" and not d.get("emulator"):
        print(d["id"])
        break
'
}

measure_ios() {
  local id
  id=$(find_ios)
  if [ -z "$id" ]; then
    step "No iPhone found. Connect it, unlock it and trust this Mac, then run: bash run_all.sh ios"
    return 1
  fi
  # Signing is set once in Xcode, see the README. A run that can't sign stops
  # here with the reason in logs/report_ios_run1.log.
  measure_target ios "$id"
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
# Shown on screen, not only logged: Flutter may ask which signing certificate
# to use for iOS, and the answer is saved for later runs.
flutter create --platforms=android,ios,macos . 2>&1 | tee logs/create.txt
if [ "${PIPESTATUS[0]}" -ne 0 ]; then
  echo "flutter create failed, see logs/create.txt"
  exit 1
fi

step "Widget test"
flutter test 2>&1 | tee logs/test.txt

for target in "${TARGETS[@]}"; do
  case "$target" in
    macos) measure_target macos macos ;;
    ios) measure_ios ;;
    android) measure_android ;;
    *) echo "Unknown target: $target (use macos, ios or android)" ;;
  esac
done

step "Done. Logs are in $(pwd)/logs"
