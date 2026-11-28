#!/bin/bash
# Run one native UI suite in no-activate mode (PATHEM_NO_ACTIVATE=1) so it never takes the
# keyboard focus, and prove it: the frontmost app is sampled every 0.2 s for the whole run and the
# run FAILS if Pathem is ever frontmost. The app is killed (kill -9, by PID, never by pattern) if
# it outlives the timeout.
#
# usage: scripts/ui_test_quiet.sh SUITE_FLAG [TIMEOUT_SECONDS] [VAR=value ...]
#   e.g. scripts/ui_test_quiet.sh PATHEM_UI_TEST 300
#
# Checks tagged vm-only (they need a real key window) are reported as SKIP; run them in the VM.
# Env: PATHEM_BIN (default .build/debug/Pathem), QUIET_LOG_DIR (default a fresh temp dir),
# QUIET_CONTROL=1 (run WITHOUT no-activate: Pathem activates normally, so this must exit non-zero;
# it proves the detector can see a steal).
#
# Detection matches the frontmost app by display name or bundle id (and by pid as a fallback), not
# by pid alone: `lsappinfo` prints key="value" lines on macOS 15 but a free-form line on newer
# systems, and a pid-only match parsed to nothing there and reported 0 steals. If the frontmost app
# cannot be identified in most samples the run FAILS (exit 4) instead of passing blind.
set -u
flag="${1:?usage: ui_test_quiet.sh SUITE_FLAG [TIMEOUT_SECONDS] [VAR=value ...]}"
timeout_s="${2:-300}"
shift $(( $# >= 2 ? 2 : 1 ))
bin="${PATHEM_BIN:-.build/debug/Pathem}"
dir="${QUIET_LOG_DIR:-$(mktemp -d -t pathem-quiet)}"
mkdir -p "$dir"
[ -x "$bin" ] || { echo "RESULT: FAIL no executable at $bin (build first)"; exit 2; }

if [ "${QUIET_CONTROL:-0}" = 1 ]; then
  env "$flag=1" "$@" "$bin" >"$dir/run.out" 2>"$dir/run.err" &
else
  env PATHEM_NO_ACTIVATE=1 "$flag=1" "$@" "$bin" >"$dir/run.out" 2>"$dir/run.err" &
fi
app=$!

# One line per sample: "pathem" if the frontmost app is Pathem, "other" if it is some other app,
# "unknown" if lsappinfo gave nothing usable.
(
  while kill -0 "$app" 2>/dev/null; do
    front="$(lsappinfo front 2>/dev/null)"
    front="${front%:}"  # newer lsappinfo rejects the trailing colon it prints itself
    info="$(lsappinfo info -only name -only bundleid -only pid "$front" 2>/dev/null | tr '\n' ' ')"
    if [ -z "$front" ] || [ -z "${info// /}" ]; then
      echo "unknown"
    elif printf '%s' "$info" | grep -Eq "(\"|=)Pathem\"|com\\.scarcrux\\.pathem\"|pid\"?[ ]*=[ ]*$app([^0-9]|$)"; then
      echo "pathem $info"
    else
      echo "other $info"
    fi
    sleep 0.2
  done
) >"$dir/front.log" &
poll=$!

(
  sleep "$timeout_s"
  if kill -0 "$app" 2>/dev/null; then
    echo "WATCHDOG: killing $app after ${timeout_s}s" >>"$dir/run.err"
    kill -9 "$app" 2>/dev/null
  fi
) &
dog=$!

wait "$app"; code=$?
kill "$dog" 2>/dev/null; wait "$poll" 2>/dev/null

samples=$(wc -l <"$dir/front.log" | tr -d ' ')
stolen=$(grep -c '^pathem' "$dir/front.log")
unknown=$(grep -c '^unknown' "$dir/front.log")
echo "focus: $samples samples, Pathem frontmost in $stolen, unidentified $unknown (logs: $dir)"
grep -h "^RESULT:" "$dir/run.out" "$dir/run.err"
grep -h "^UITEST: SKIP\|^UITEST: FAIL" "$dir/run.err" "$dir/run.out" 2>/dev/null
if [ "$samples" -eq 0 ] || [ $(( unknown * 2 )) -gt "$samples" ]; then
  echo "RESULT: FAIL could not identify the frontmost app (poll unreliable, nothing proven)"
  exit 4
fi
if [ "$stolen" -gt 0 ]; then
  echo "RESULT: FAIL Pathem took focus in no-activate mode (defect)"
  exit 3
fi
exit "$code"
