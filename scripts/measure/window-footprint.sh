#!/bin/bash
# SPDX-License-Identifier: MIT
# Run separately on the isolated test Mac. Supply only verified related PIDs.
set -euo pipefail
if [[ "$#" -lt 3 || "$1" != "--isolated" || ! "$2" =~ ^(idle|reading|after200|settled)$ ]]; then
  echo 'Usage on the test Mac only: bash window-footprint.sh --isolated idle|reading|after200|settled appPID [helperPIDs...]' >&2
  exit 64
fi
phase="$2"
shift 2
umask 077
out="$(mktemp -d "$PWD/$phase.XXXXXX")"
app="$1"
pids=()
seen=" "
for pid in "$@"; do
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || exit 64
  [[ "$seen" != *" $pid "* ]] || exit 64
  seen+="$pid "
  name="$(/bin/ps -ww -p "$pid" -o comm=)"
  if [[ "$pid" == "$app" ]]; then
    [[ "$name" == */SwiftMail-Measure.app/Contents/MacOS/SwiftMail ]] || {
      echo 'The first PID must belong to SwiftMail-Measure.app' >&2
      exit 65
    }
  else
    [[ "$name" == */com.apple.WebKit.* || "$name" == */SwiftMail-Measure.app/Contents/* ]] || {
      echo 'Unexpected helper process' >&2
      exit 65
    }
  fi
  pids+=("$pid")
  printf '%s %s\n' "$pid" "$(basename "$name")" >> "$out/processes.txt"
done
echo "Saving one minute of physical footprint samples under $out"
/usr/bin/footprint --noCategories -f bytes --sample 1 --sample-duration 60 "${pids[@]}" > "$out/footprint.txt"
for pid in "$@"; do
  if ! /bin/ps -p "$pid" -o pid= > /dev/null; then
    echo 'One of the original processes exited. Recheck process attribution and repeat.' >&2
    exit 1
  fi
done
echo 'Recheck the attributed helper list before reporting the group total.'
