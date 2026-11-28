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
# Env: PATHEM_BIN (default .build/debug/Pathem), QUIET_LOG_DIR (default a fresh temp dir).
set -u
flag="${1:?usage: ui_test_quiet.sh SUITE_FLAG [TIMEOUT_SECONDS] [VAR=value ...]}"
timeout_s="${2:-300}"
shift $(( $# >= 2 ? 2 : 1 ))
bin="${PATHEM_BIN:-.build/debug/Pathem}"
dir="${QUIET_LOG_DIR:-$(mktemp -d -t pathem-quiet)}"
mkdir -p "$dir"
[ -x "$bin" ] || { echo "RESULT: FAIL no executable at $bin (build first)"; exit 2; }

env PATHEM_NO_ACTIVATE=1 "$flag=1" "$@" "$bin" >"$dir/run.out" 2>"$dir/run.err" &
app=$!

(
  while kill -0 "$app" 2>/dev/null; do
    front="$(lsappinfo front)"
    pid="$(lsappinfo info -only pid "$front" | sed -E 's/.*=//')"
    name="$(lsappinfo info -only name "$front")"
    echo "$pid $name"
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
stolen=$(awk -v p="$app" '$1 == p' "$dir/front.log" | wc -l | tr -d ' ')
echo "focus: $samples samples, Pathem frontmost in $stolen (logs: $dir)"
grep -h "^RESULT:" "$dir/run.out" "$dir/run.err"
grep -h "^UITEST: SKIP\|^UITEST: FAIL" "$dir/run.err" "$dir/run.out" 2>/dev/null
if [ "$stolen" -gt 0 ]; then
  echo "RESULT: FAIL Pathem took focus in no-activate mode (defect)"
  exit 3
fi
exit "$code"
