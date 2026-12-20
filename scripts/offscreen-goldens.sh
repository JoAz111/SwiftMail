#!/bin/bash
# Only builds a dedicated preview executable. Never invokes a desktop UI runner.
set -euo pipefail
cd "$(dirname "$0")/.."
export SWIFTMAIL_ENABLE_GOLDENS=1
unset SWIFTMAIL_BUILD_WINDOW_SAMPLE
export TZ=UTC
target=SwiftMailGoldens
config=debug
if [[ "${1:-}" = "--soak" ]]; then
  config=release
  export SWIFTMAIL_GOLDEN_SOAK=1
elif [[ "${1:-}" = "--large" || "${1:-}" = "--launch" || "${1:-}" = "--window-seed" ]]; then
  export SWIFTMAIL_GOLDEN_LARGE=1
  if [[ "$1" = "--launch" ]]; then config=release; fi
elif [[ "${1:-}" = "--reader" ]]; then
  export SWIFTMAIL_READER_REFERENCES="$PWD/Tests/Goldens/Reader"
fi
scratch="${SWIFTMAIL_BUILD_DIR:-$PWD/.build}"
swift build --scratch-path "$scratch" --disable-automatic-resolution -j 3 -c "$config" --product "$target"
bin="$(swift build --scratch-path "$scratch" --disable-automatic-resolution -c "$config" --show-bin-path)"
out="$(mktemp -d "$scratch/offscreen.XXXXXX")"
echo "Offscreen output $out"
if [[ "${1:-}" = "--sync" ]]; then
  "$bin/$target" "$out" sync
  exit 0
fi
if [[ "${1:-}" = "--window-seed" ]]; then
  "$bin/$target" "$out" window-seed
  "$bin/$target" "$out" window-check
  echo "$out"
  exit 0
fi
"$bin/$target" "$out" stage
"$bin/$target" "$out" verify
if [[ "${1:-}" = "--capture" ]]; then exit 0; fi
for image in updates-{640,1220}-{light,dark}.png sidebar-{light,dark}.png calendar-week-{light,dark}.png; do
  if ! cmp -s "$out/$image" "Tests/Goldens/$image"; then
    echo "Different or missing reference for $image. Inspect $out before changing references." >&2
    exit 1
  fi
done
echo 'All six Mail and two Calendar goldens match.'
if [[ "${1:-}" = "--launch" ]]; then
  # Include process creation, dyld and initial AppKit setup. Stop timing at
  # the first selection acknowledgement, before process teardown.
  python3 - "$bin/$target" "$out" <<'PY'
import statistics, subprocess, sys, time

samples = []
for _ in range(20):
    start = time.perf_counter_ns()
    with subprocess.Popen([*sys.argv[1:], "launch"], stdout=subprocess.PIPE) as child:
        line = child.stdout.readline()
        elapsed = time.perf_counter_ns() - start
        if child.wait() or len(line.split()) != 3:
            raise SystemExit("Offscreen cached launch failed")
    samples.append([ns / 1e6 for ns in (elapsed, *map(int, line.split()))])
for label, values in zip(("Process to selection", "Store and engine", "First page and badge", "Table and selection"),
                         zip(*samples)):
    print(f"{label} in ms, n=20, median {statistics.median(values):.1f}, p95 {sorted(values)[18]:.1f}, max {max(values):.1f}")
PY
fi
