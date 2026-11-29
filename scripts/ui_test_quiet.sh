#!/bin/bash
# Run one native UI suite in no-activate mode (PATHEM_NO_ACTIVATE=1) so it never takes the
# keyboard focus, and prove it: the frontmost app is sampled every 0.2 s for the whole run and the
# run FAILS if the test process is ever frontmost. The app is killed (kill -9, by PID, never by
# pattern) if it outlives the timeout.
#
# usage: scripts/ui_test_quiet.sh SUITE_FLAG [TIMEOUT_SECONDS] [VAR=value ...]
#   e.g. scripts/ui_test_quiet.sh PATHEM_UI_TEST 300
#
# Checks tagged vm-only (they need a real key window) are reported as SKIP; run them in the VM.
# Env: PATHEM_BIN (default .build/debug/Pathem), QUIET_LOG_DIR (default a fresh temp dir),
# QUIET_CONTROL=1 (run WITHOUT no-activate: Pathem activates normally, so this must exit non-zero;
# it proves the detector can see a steal).
#
# A steal is identified by the test process, never by a name: the frontmost app counts only if its
# pid is the pid this script launched or one of its descendants, or its executable path is exactly
# the built binary (scripts/quiet_focus_match.py, unit-tested on canned lsappinfo output). Display
# name and bundle id are ignored on purpose: the owner's installed /Applications/Pathem.app shares
# both with the build under test and must not false-flag. Sparkle prompts and bare binaries are
# covered because the match is by process, not by app bundle.
#
# Exit codes: 0 pass, 3 Pathem was frontmost (steal), 4 INCONCLUSIVE (the frontmost app could not be
# identified in at least one sample, or no samples were taken; an unproven run is never a pass),
# 2 no executable. A steal outranks inconclusive; both outrank the app's own exit code.
#
# Polling is a stopgap. The shared Commandem focus-safe harness, with an NSWorkspace activation
# observer (event-driven, no sampling gaps), will supersede this poll; keep polling until then.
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

# One line per sample: steal, other or unknown (see the matcher).
match="$(cd "$(dirname "$0")" && pwd)/quiet_focus_match.py"
binabs="$(cd "$(dirname "$bin")" && pwd)/$(basename "$bin")"
(
  while kill -0 "$app" 2>/dev/null; do
    python3 -I "$match" sample "$app" "$binabs" 2>>"$dir/match.err" || echo unknown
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
stolen=$(grep -c '^steal' "$dir/front.log")
unknown=$(grep -Evc '^(steal|other)$' "$dir/front.log")
echo "focus: $samples samples, Pathem frontmost in $stolen, unidentified $unknown (logs: $dir)"
grep -h "^RESULT:" "$dir/run.out" "$dir/run.err"
grep -h "^UITEST: SKIP\|^UITEST: FAIL" "$dir/run.err" "$dir/run.out" 2>/dev/null
if [ "$stolen" -gt 0 ]; then
  echo "RESULT: FAIL Pathem took focus in no-activate mode (defect)"
  exit 3
fi
if [ "$samples" -eq 0 ] || [ "$unknown" -gt 0 ]; then
  cause="$(grep -v '^$' "$dir/match.err" 2>/dev/null | head -1)"
  echo "RESULT: INCONCLUSIVE could not identify the frontmost app in $unknown of $samples samples (nothing proven)${cause:+; matcher said: $cause}"
  exit 4
fi
exit "$code"
