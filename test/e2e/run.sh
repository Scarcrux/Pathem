#!/usr/bin/env bash
#
# Blackbox end-to-end harness for Pathem.
#
# Launches the REAL built product and asserts behavior from the outside (no access to
# internals): the app launches without crashing, exercises deterministic local features,
# crosses daemon and remote-provider process boundaries, virtualizes a 1M-row directory,
# resolves bundled localization, and lays out key panels. Each scenario is driven by a
# PATHEM_* environment switch and prints a "RESULT: PASS/SKIP/FAIL" line we grep for.
#
# Usage:
#   test/e2e/run.sh              # fast: against the debug `swift build` binary
#   test/e2e/run.sh --input-delivery # only the two scripted keyboard and Finder-shaped drop probes
#   test/e2e/run.sh --activity-mutations /absolute/path/to/Pathem # VM-only, existing debug binary
#   test/e2e/run.sh --packaged   # against the signed .app from package.sh (also checks
#                                # the bundle is complete: catches packaging regressions
#                                # like the missing-resource-bundle launch crash)
# Prebuilt debug inputs: PATHEM_E2E_PREBUILT_BIN and PATHEM_E2E_PREBUILT_CAPTURE_CHECKER.
# Prebuilt packaged inputs: PATHEM_E2E_PREBUILT_APP and PATHEM_E2E_PREBUILT_CATALOG.
# The VM helper moves all Swift work to the host: the SwiftPM debug build and
# bin-path query, package.sh release build, catalog bin-path query, and swiftc
# capture verifier. The independent bundle controls use clang from guest CLT.
#
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
if [[ "${1:-}" == "--activity-mutations" ]]; then
  if [[ "$(/usr/sbin/sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]]; then
    printf 'RESULT: SKIP activity mutations require a macOS VM\n'
    exit 0
  fi
elif [[ ! ${PATHEM_E2E_PREBUILT_BIN+x} && ! ${PATHEM_E2E_PREBUILT_APP+x} ]]; then
  "$ROOT/scripts/toolchain_preflight.sh" || exit 1
elif [[ "${1:-}" == --packaged && ! ${PATHEM_E2E_PREBUILT_APP+x} ]] ||
     [[ "${1:-}" != --packaged && ! ${PATHEM_E2E_PREBUILT_BIN+x} && "${1:-}" != --configuration-root-guards ]]; then
  printf 'RESULT: FAIL prebuilt input does not match the E2E leg\n' >&2
  exit 2
fi

# Every debug scenario gets disposable application state. This keeps daemon/config checks from
# reading or mutating the user's real Application Support data.
E2E_SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/pathem-e2e.XXXXXX")"
WEBDAV_PID=""
OBJECT_STORAGE_PID=""
cleanup() {
  if [[ -n "$WEBDAV_PID" ]]; then
    kill -TERM "$WEBDAV_PID" 2>/dev/null || true
    wait "$WEBDAV_PID" 2>/dev/null || true
  fi
  if [[ -n "$OBJECT_STORAGE_PID" ]]; then
    kill -TERM "$OBJECT_STORAGE_PID" 2>/dev/null || true
    wait "$OBJECT_STORAGE_PID" 2>/dev/null || true
  fi
  rm -rf "$E2E_SCRATCH"
}
trap cleanup EXIT
export PATHEM_CONFIG_DIR="$E2E_SCRATCH/config"
export PATHEM_CAPTURE_DIR="$E2E_SCRATCH/captures"
mkdir -p "$PATHEM_CAPTURE_DIR"

# Let SwiftPM use its own trusted bare-repo cache even under git safe.bareRepository.
export GIT_CONFIG_COUNT="${GIT_CONFIG_COUNT:-1}"
export GIT_CONFIG_KEY_0="${GIT_CONFIG_KEY_0:-safe.bareRepository}"
export GIT_CONFIG_VALUE_0="${GIT_CONFIG_VALUE_0:-all}"

PACKAGED=0
[[ "${1:-}" == "--packaged" ]] && PACKAGED=1

green=$'\033[32m'; red=$'\033[31m'; yellow=$'\033[33m'; dim=$'\033[2m'; rst=$'\033[0m'
pass=0; fail=0; skip=0

# PATHEM_E2E_ONLY=<text> runs only the scenarios whose name contains the text (a targeted
# rerun). It is refused on the gate/CI path (CI or PATHEM_E2E_GATE=1), so a leaked variable
# cannot turn the gate green on a near-empty run; a filtered run says so in the summary and
# fails when the filter matched no scenario.
e2e_filter_seen=0; e2e_filter_dropped=0
e2e_filter_guard() {
  [[ -z "${PATHEM_E2E_ONLY:-}" ]] && return 0
  if [[ -n "${CI:-}" || "${PATHEM_E2E_GATE:-0}" == 1 ]]; then
    printf 'commandem: PATHEM_E2E_ONLY is refused on the gate/CI path (CI or PATHEM_E2E_GATE=1); unset it for a full run\n' >&2
    return 2
  fi
  printf '==> FILTER ACTIVE: PATHEM_E2E_ONLY=%q (targeted rerun, not a full run)\n' "$PATHEM_E2E_ONLY"
}
e2e_filter_skips() {
  e2e_filter_seen=$((e2e_filter_seen+1))
  if [[ -n "${PATHEM_E2E_ONLY:-}" && "$1" != *"$PATHEM_E2E_ONLY"* ]]; then
    e2e_filter_dropped=$((e2e_filter_dropped+1)); return 0
  fi
  return 1
}
e2e_filter_guard || exit $?

# Run a command with a wall-clock timeout (macOS has no `timeout`); no sleep involved.
timeout_run() { perl -e 'alarm shift @ARGV; exec @ARGV or exit 127' "$@"; }

scenario_succeeded() {
  local command_status="$1" out="$2" expect="$3"
  local result; result="$(grep -oE '^RESULT:.*' <<<"$out" | tail -1)"
  [[ "$command_status" == 0 ]] \
    && grep -qE '^RESULT: (PASS|SKIP)([[:space:]:]|$)' <<<"$result" \
    && grep -qE "$expect" <<<"$result"
}

capture_disposition() {
  local status="$1" out="$2" allow_transparency="${3:-0}"
  if scenario_succeeded "$status" "$out" 'RESULT: PASS'; then printf 'PASS'
  elif [[ "$allow_transparency" == 1 && "$status" == 1 ]] \
    && grep -q '\[mostly-transparent\]' <<<"$out"; then printf 'SKIP'
  else printf 'FAIL'; fi
}

scenario_self_test() {
  local total=0 passed=0
  completion_control() {
    local name="$1" command_status="$2" out="$3" expect="$4" should_pass="$5" actual=0
    scenario_succeeded "$command_status" "$out" "$expect" && actual=1
    total=$((total+1))
    if [[ "$actual" == "$should_pass" ]]; then
      passed=$((passed+1)); printf 'SCENARIOCONTROL: PASS %s exit=%s accepted=%s\n' "$name" "$command_status" "$actual"
    else
      printf 'SCENARIOCONTROL: FAIL %s exit=%s accepted=%s expected=%s\n' "$name" "$command_status" "$actual" "$should_pass"
    fi
  }
  completion_control good 0 'RESULT: PASS' 'RESULT: PASS' 1
  completion_control legacy-colon-success 0 'RESULT: PASS: table materializes bounded cells' 'RESULT: PASS' 1
  completion_control allowed-skip 0 'RESULT: SKIP fixture unavailable' 'RESULT: (PASS|SKIP)' 1
  local out command_status
  out="$(sh -c 'printf "RESULT: PASS\n"; exit 7')"; command_status=$?
  completion_control pass-then-error "$command_status" "$out" 'RESULT: PASS' 0
  completion_control final-fail 0 $'RESULT: PASS\nRESULT: FAIL' 'RESULT: PASS' 0
  completion_control missing-result 0 'no structured result' 'RESULT: PASS' 0
  completion_control malformed-result 0 'RESULT: PASSIVE' 'RESULT: PASS' 0
  completion_control embedded-pass-in-failure 0 'RESULT: FAIL detail RESULT: PASS' 'RESULT: PASS' 0
  completion_control unallowed-skip 0 'RESULT: SKIP' 'RESULT: PASS' 0
  out="$(timeout_run 1 sh -c 'printf "RESULT: PASS\n"; exec sleep 3' 2>&1)"; command_status=$?
  completion_control pass-then-timeout "$command_status" "$out" 'RESULT: PASS' 0
  capture_control() {
    local name="$1" status="$2" out="$3" allowed="$4" expected="$5" actual
    actual="$(capture_disposition "$status" "$out" "$allowed")"
    total=$((total+1))
    if [[ "$actual" == "$expected" ]]; then
      passed=$((passed+1)); printf 'CAPTUREPOLICY: PASS %s actual=%s\n' "$name" "$actual"
    else printf 'CAPTUREPOLICY: FAIL %s actual=%s expected=%s\n' "$name" "$actual" "$expected"; fi
  }
  capture_control good 0 'RESULT: PASS' 0 PASS
  capture_control strict-blank 1 $'CAPTURE: REJECT [flat-capture]\nRESULT: FAIL' 0 FAIL
  capture_control strict-transparent 1 $'CAPTURE: REJECT [mostly-transparent]\nRESULT: FAIL' 0 FAIL
  capture_control allowed-transparent 1 $'CAPTURE: REJECT [mostly-transparent]\nRESULT: FAIL' 1 SKIP
  capture_control allowance-does-not-hide-blank 1 $'CAPTURE: REJECT [flat-capture]\nRESULT: FAIL' 1 FAIL
  capture_control allowance-does-not-hide-missing 1 $'CAPTURE: REJECT [unreadable-or-too-large]\nRESULT: FAIL' 1 FAIL
  capture_control pass-before-process-error 7 'RESULT: PASS' 0 FAIL
  if [[ "$passed" == "$total" ]]; then printf 'RESULT: PASS (%s/%s)\n' "$passed" "$total"; return 0
  else printf 'RESULT: FAIL (%s/%s)\n' "$passed" "$total"; return 1; fi
}

if [[ "${1:-}" == "--scenario-self-test" ]]; then
  scenario_self_test
  exit $?
fi

# scenario NAME  EXPECT_REGEX  -- command...
scenario() {
  local name="$1" expect="$2"; shift 2
  e2e_filter_skips "$name" && return 0
  local out command_status
  out="$(timeout_run "${PATHEM_SCENARIO_TIMEOUT:-120}" "$@" 2>&1)"
  command_status=$?
  local result; result="$(grep -oE '^RESULT:.*' <<<"$out" | tail -1)"
  if scenario_succeeded "$command_status" "$out" "$expect"; then
    if grep -q '^RESULT: SKIP' <<<"$result"; then
      printf "  %sSKIP%s  %-34s %s%s%s\n" "$yellow" "$rst" "$name" "$dim" "${result#RESULT: }" "$rst"; skip=$((skip+1))
    else
      printf "  %s ok %s  %-34s %s%s%s\n" "$green" "$rst" "$name" "$dim" "${result#RESULT: }" "$rst"; pass=$((pass+1))
    fi
  else
    printf "  %sFAIL%s  %-34s\n" "$red" "$rst" "$name"; fail=$((fail+1))
    printf '        exit status: %s\n' "$command_status"
    # Name the failing checks even when they scrolled out of the tail: a harness that
    # prints one "FAIL <check> (detail)" line per check can fail far above the last 12.
    local failed_checks; failed_checks="$(grep -E '(^|: )FAIL ' <<<"$out")"
    if [[ -n "$failed_checks" ]]; then
      printf '        failing checks:\n'
      sed 's/^/          /' <<<"$failed_checks"
    elif [[ -z "$result" ]]; then
      printf '        no RESULT line and no FAIL check line: the run ended early (crash, exit or timeout)\n'
    fi
    sed 's/^/        /' <<<"$out" | tail -12
  fi
}

# A non-RESULT check (e.g. a file was produced).
assert() {
  local name="$1"; shift
  if "$@"; then printf "  %s ok %s  %s\n" "$green" "$rst" "$name"; pass=$((pass+1))
  else printf "  %sFAIL%s  %s\n" "$red" "$rst" "$name"; fail=$((fail+1)); fi
}

# Hardened Runtime holds for every build, including an ad-hoc dev build (package.sh signs
# with --options runtime regardless): a regression here would otherwise stay invisible
# until an actual notarization submission failed. Captures codesign's output before
# matching -- grep -q closing the pipe early would SIGPIPE codesign under pipefail.
hardened_runtime_enabled() {
  local cd_line
  cd_line="$(codesign -dv "$1" 2>&1 | grep '^CodeDirectory ')"
  [[ "$cd_line" =~ flags=0x[0-9a-f]+\([^\)]*runtime ]]
}

# Sparkle only ever reads these fields once an update is published, so a malformed one
# surfaces as "every user's auto-update silently does nothing" with no local signal.
sparkle_metadata_well_formed() {
  local plist="$1/Contents/Info.plist" feed version short minos
  feed="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$plist" 2>/dev/null)"
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist" 2>/dev/null)"
  short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null)"
  minos="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist" 2>/dev/null)"
  [[ "$feed" =~ ^https://.+/appcast\.xml$ ]] \
    && [[ "$version" =~ ^[0-9]+$ ]] \
    && [[ "$short" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] \
    && [[ "$minos" =~ ^[0-9]+(\.[0-9]+)*$ ]]
}

configuration_root_guard_probe() {
  local out command_status flag
  # A default invocation is safe against a release binary; debug flags must be explicit.
  local flags=(PATHEM_RELEASE_TEST)
  if [[ $# -gt 0 ]]; then flags=("$@"); fi
  for flag in "${flags[@]}"; do
    case "$flag" in PATHEM_CONTENT_PREFS_UI_TEST|PATHEM_SETTINGS_DEFAULTS_UI_TEST|PATHEM_OPENER_UI_TEST|PATHEM_LIVE_KEYS_UI_TEST|PATHEM_FINDER_TREE_DROP_UI_TEST|PATHEM_SIDEBAR_TRANSFER_UI_TEST|PATHEM_FILE_SEARCH_TEST|PATHEM_ACTIVITY_TEST|PATHEM_ADMIN_MODE_TEST|PATHEM_LAYOUT_MATRIX_TEST|PATHEM_TRANSIENT_SURFACES_TEST|PATHEM_RELEASE_TEST) ;; *) printf 'RESULT: FAIL unknown guard flag\n'; return 2 ;; esac
    out="$(env -u PATHEM_CONFIG_DIR "$flag=1" "$BIN" 2>&1)"; command_status=$?
    if [[ "$command_status" != 64 || "$out" != 'RESULT: FAIL configuration test requires an isolated temporary config root' ]]; then
      printf 'RESULT: FAIL missing configuration root refusal for %s (exit %s)\n' "$flag" "$command_status"; return 1
    fi
    out="$(env PATHEM_CONFIG_DIR=/Applications "$flag=1" "$BIN" 2>&1)"; command_status=$?
    if [[ "$command_status" != 64 || "$out" != 'RESULT: FAIL configuration test refuses a non-temporary config root' ]]; then
      printf 'RESULT: FAIL unsafe configuration root refusal for %s (exit %s)\n' "$flag" "$command_status"; return 1
    fi
  done
  printf 'RESULT: PASS (%s/%s)\n' "$((2 * ${#flags[@]}))" "$((2 * ${#flags[@]}))"
}

# The timeout launcher execs an executable; a shell function name is not one.
if [[ "${1:-}" == "--configuration-root-guards" ]]; then
  BIN="${2:-}"
  [[ -x "$BIN" ]] || { printf 'RESULT: FAIL guard probe requires a binary\n'; exit 2; }
  configuration_root_guard_probe "${@:3}"
  exit $?
fi

if [[ "${1:-}" == "--activity-mutations" ]]; then
  BIN="${2:-}"
  if [[ "$BIN" != /* || ! -x "$BIN" ]]; then
    printf 'RESULT: FAIL activity mutations require an absolute DEBUG binary path\n'
    exit 2
  fi
  scenario "Finder activity mutations" 'RESULT: PASS' env \
    PATHEM_NO_ACTIVATE=1 PATHEM_FINDER_UI_TEST=1 PATHEM_FINDER_ACTIVITY_SAMPLE=1 \
    PATHEM_EMPTY_TRASH_ACTIVITY_SAMPLE=0 PATHEM_CONFIG_DIR="$E2E_SCRATCH/finder-activity" "$BIN"
  scenario "Scratch Empty Trash activity" 'RESULT: PASS' env \
    PATHEM_NO_ACTIVATE=1 PATHEM_FINDER_UI_TEST=1 PATHEM_FINDER_ACTIVITY_SAMPLE=1 \
    PATHEM_EMPTY_TRASH_ACTIVITY_SAMPLE=1 PATHEM_CONFIG_DIR="$E2E_SCRATCH/empty-trash-activity" "$BIN"
  if [[ $pass -eq 2 && $fail -eq 0 ]]; then
    printf 'RESULT: PASS activity mutations (2/2 scenarios)\n'
    exit 0
  fi
  printf 'RESULT: FAIL activity mutations (%d/2 scenarios)\n' "$pass"
  exit 1
fi

e2e_summary() {
  local result=PASS
  if [[ $fail -ne 0 ]]; then result=FAIL; fi
  if [[ -n "${PATHEM_E2E_ONLY:-}" ]]; then
    printf '\n%s==> FILTER ACTIVE: %d of %d scenarios ran (PATHEM_E2E_ONLY=%q); this is not a full run%s\n' \
      "$yellow" "$((e2e_filter_seen - e2e_filter_dropped))" "$e2e_filter_seen" "$PATHEM_E2E_ONLY" "$rst"
    if [[ $((e2e_filter_seen - e2e_filter_dropped)) -eq 0 ]]; then
      printf 'FILTER MATCHED NO SCENARIO: PATHEM_E2E_ONLY=%q\n' "$PATHEM_E2E_ONLY"
      result=FAIL; fail=$((fail+1))
    fi
  fi
  printf '\n==> %d passed, %d skipped, %d failed\n' "$pass" "$skip" "$fail"
  printf 'RESULT: %s (%d passed, %d skipped, %d failed)\n' "$result" "$pass" "$skip" "$fail"
  [[ $fail -eq 0 ]]
}

prebuilt_failure() { printf 'RESULT: FAIL %s\n' "$*" >&2; exit 2; }
prebuilt_executable() {
  local path="$1" digest
  [[ "$path" == /* && -f "$path" && -x "$path" ]] \
    || prebuilt_failure "expected an absolute executable file: $path"
  digest="$(shasum -a 256 <"$path")" || prebuilt_failure "could not hash $path"
  printf '==> Prebuilt executable: %s (SHA-256 %s)\n' "$path" "${digest%% *}"
}

if [[ $PACKAGED == 1 ]]; then
  if [[ ${PATHEM_E2E_PREBUILT_APP+x} ]]; then
    APP="$PATHEM_E2E_PREBUILT_APP"
    [[ "$APP" == /* && -d "$APP" ]] || prebuilt_failure "expected an absolute app directory: $APP"
    for key in CFBundleShortVersionString CFBundleVersion; do
      expected="$(/usr/libexec/PlistBuddy -c "Print :$key" "$ROOT/Packaging/Info.plist")" \
        || prebuilt_failure "checkout is missing $key"
      actual="$(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist" 2>/dev/null)" \
        || prebuilt_failure "prebuilt app is missing $key"
      [[ -n "$expected" && "$actual" == "$expected" ]] \
        || prebuilt_failure "prebuilt app $key mismatch: expected $expected, got $actual"
    done
    printf '==> Prebuilt app: %s\n' "$APP"
    prebuilt_executable "$APP/Contents/MacOS/Pathem"
    catalog_tool="${PATHEM_E2E_PREBUILT_CATALOG:-}"
    prebuilt_executable "$catalog_tool"
    printf 'RESULT: SKIP release compiler warnings require a build log; run the host artifact gate\n'
    skip=$((skip+1))
  else
    echo "==> Building product"
    PACKAGE_LOG="$E2E_SCRATCH/package-build.log"
    INSTALL= ./scripts/package.sh >"$PACKAGE_LOG" 2>&1 \
      || { echo "${red}package.sh failed${rst}"; tail -8 "$PACKAGE_LOG"; exit 1; }
    cp "$PACKAGE_LOG" "$ROOT/.build/ci-release-build.log"
    python3 scripts/check_warnings.py "$PACKAGE_LOG" || exit 1
    APP="$ROOT/.build/Pathem.app"
  fi
  BIN="$APP/Contents/MacOS/Pathem"
  echo "==> Packaged app: $APP"
  # Bundle-completeness checks (a missing resource bundle is what crashed launch).
  assert "binary present"        test -x "$BIN"
  assert "resource bundle present" test -d "$APP/Contents/Resources/Pathem_Pathem.bundle"
  assert "torrent daemon bundled" test -x "$APP/Contents/MacOS/pathem-torrentd"
  assert "AFC helper bundled"     test -x "$APP/Contents/MacOS/pathem-afc"
  assert "legacy extension launcher absent" test ! -e "$APP/Contents/MacOS/pathem-ext-launch"
  assert "CLI bundled"            test -x "$APP/Contents/MacOS/pathem-cli"
  # Every language the app declares (CFBundleLocalizations) must ship a catalog; the count
  # is read from the plist so adding a language cannot leave this check stale.
  langs=$(ls -d "$APP/Contents/Resources/Pathem_Pathem.bundle/"*.lproj 2>/dev/null | wc -l | tr -d ' ')
  declared=$(/usr/libexec/PlistBuddy -c "Print :CFBundleLocalizations" "$APP/Contents/Info.plist" 2>/dev/null | grep -c '^    ')
  assert "all $declared declared languages bundled ($langs)" test "$declared" -gt 0 -a "$langs" -eq "$declared"
  assert "bundle signature verifies" codesign --verify --deep --strict "$APP"
  # Themes ships in every package and has no build-time switch. The retired opt-in key
  # must stay out of the bundle so a stale flag cannot split packages into variants again.
  themes_flag=$(/usr/libexec/PlistBuddy -c "Print :PathemThemesBeta" "$APP/Contents/Info.plist" 2>/dev/null || true)
  assert "no Themes build flag in the bundle" test -z "$themes_flag"
  assert "hardened runtime enabled" hardened_runtime_enabled "$BIN"
  assert "Sparkle update metadata well-formed" sparkle_metadata_well_formed "$APP"
  # Universal isn't forced here (every arch doubles this build's time, a cost tradeoff
  # for CI minutes, not an engineering call); report what was actually produced, and only
  # turn it into a failure if the caller explicitly asked ARCHS for more than one.
  main_archs="$(lipo -archs "$BIN" 2>/dev/null)"
  echo "    main executable architectures: ${main_archs:-unknown}"
  if [[ "${ARCHS:-}" == *" "* ]]; then
    missing_archs=""
    for wanted_arch in $ARCHS; do
      [[ " $main_archs " == *" $wanted_arch "* ]] || missing_archs+=" $wanted_arch"
    done
    assert "requested architectures present ($ARCHS)" test -z "$missing_archs"
  fi
  # Distribution shape (Mission 53.4): every Mach-O (app, helpers, frameworks) through lipo and
  # codesign, architectures asserted only when ARCHS names more than one, the bundled CLI's
  # open/reveal routing, and update-metadata structure. The self-test runs each check against
  # negative fixtures that must fail first, so a checker that cannot go red is not trusted.
  if [[ ${PATHEM_E2E_PREBUILT_APP+x} ]] && ! xcrun --find clang >/dev/null 2>&1; then
    printf 'RESULT: SKIP bundle checker negative controls require clang\n'
    skip=$((skip+1))
  else
    scenario "bundle checker negative controls" 'RESULT: PASS' "$ROOT/scripts/check_bundle.sh" self-test
  fi
  scenario "bundle architectures and signatures" 'RESULT: PASS' "$ROOT/scripts/check_bundle.sh" bundle "$APP" "${ARCHS:-}"
  scenario "bundled CLI open/reveal smoke" 'RESULT: PASS' "$ROOT/scripts/check_bundle.sh" cli "$APP"
  if [[ -r "$ROOT/dist/appcast.xml" ]]; then
    scenario "appcast against the app build" 'RESULT: PASS' "$ROOT/scripts/check_bundle.sh" appcast "$ROOT/dist/appcast.xml" "$APP"
  else
    printf "  %sSKIP%s  %-34s %sno dist/appcast.xml (run scripts/release.sh first); metadata controls ran above%s\n" "$yellow" "$rst" "appcast against the app build" "$dim" "$rst"
    skip=$((skip+1))
  fi
  scenario "release configuration-root guards" 'RESULT: PASS' "$ROOT/test/e2e/run.sh" --configuration-root-guards "$BIN" PATHEM_RELEASE_TEST
  if [[ ! ${PATHEM_E2E_PREBUILT_APP+x} ]]; then
    catalog_tool="$(swift build --build-system native -c release --show-bin-path)/pathem-theme-catalog"
  fi
  scenario "packaged Themes against loopback" 'RESULT: PASS' python3 \
    test/shared_theme_catalog_e2e.py "$catalog_tool" "$BIN"
  scenario "private theme review and publication" 'RESULT: PASS' python3 \
    test/theme_admin_e2e.py "$catalog_tool"
  # The launch probe opens a window, so it never runs on the host desktop: the VM driver
  # (scripts/vm_gui_run.sh packaged) runs the launch probe and CLI smoke in the macOS VM.
  printf "  %sSKIP%s  %-34s %swindow-opening probe; run scripts/vm_gui_run.sh packaged <outdir> (VM only)%s\n" "$yellow" "$rst" "release app launches (VM leg)" "$dim" "$rst"
  skip=$((skip+1))
  e2e_summary
  exit $?
elif [[ ${PATHEM_E2E_PREBUILT_BIN+x} ]]; then
  BIN="$PATHEM_E2E_PREBUILT_BIN"
  prebuilt_executable "$BIN"
else
  echo "==> Building product"
  swift build --build-system native --jobs "${COMMANDEM_SWIFT_JOBS:-2}" >"$E2E_SCRATCH/build.log" 2>&1 \
    || { echo "${red}swift build failed${rst}"; tail -8 "$E2E_SCRATCH/build.log"; exit 1; }
  BIN="$(swift build --build-system native --jobs "${COMMANDEM_SWIFT_JOBS:-2}" --show-bin-path)/Pathem"
fi

if [[ "${1:-}" == "--input-delivery" ]]; then
  scenario "AppKit key input" 'RESULT: PASS' env PATHEM_DEMO=1 \
    PATHEM_CONFIG_DIR="$E2E_SCRATCH/keys-config" PATHEM_DEMO_ROOT="$E2E_SCRATCH/keys-demo" PATHEM_LIVE_KEYS_UI_TEST=1 "$BIN"
  scenario "Finder-shaped folder-tree drop" 'RESULT: PASS' env PATHEM_DEMO=1 \
    PATHEM_CONFIG_DIR="$E2E_SCRATCH/drop-config" PATHEM_DEMO_ROOT="$E2E_SCRATCH/drop-demo" PATHEM_FINDER_TREE_DROP_UI_TEST=1 "$BIN"
  assert "input delivery demo roots removed" test ! -e "$E2E_SCRATCH/keys-demo" -a ! -e "$E2E_SCRATCH/drop-demo"
  echo "==> ${pass} passed, ${skip} skipped, ${fail} failed"
  [[ $fail -eq 0 ]]
  exit
fi

echo "==> Scenarios"
if [[ ${PATHEM_E2E_PREBUILT_BIN+x} ]]; then
  CAPTURE_CHECKER="${PATHEM_E2E_PREBUILT_CAPTURE_CHECKER:-}"
  prebuilt_executable "$CAPTURE_CHECKER"
else
  CAPTURE_CHECKER="$E2E_SCRATCH/capture-quality"
  xcrun --toolchain XcodeDefault swiftc -swift-version 6 test/e2e/capture_quality.swift \
    -o "$CAPTURE_CHECKER" >"$E2E_SCRATCH/capture-build.log" 2>&1 \
    || { tail -30 "$E2E_SCRATCH/capture-build.log"; exit 1; }
  python3 scripts/check_warnings.py "$E2E_SCRATCH/capture-build.log" || exit 1
fi
scenario "capture discrimination controls" 'RESULT: PASS' "$CAPTURE_CHECKER" --self-test
scenario "E2E completion controls" 'RESULT: PASS' "$ROOT/test/e2e/run.sh" --scenario-self-test
scenario "Tree refresh after child-only edit" 'RESULT: PASS' env PATHEM_TREE_STAT_TEST=1 "$BIN"
scenario "launch + UI invariants"      'RESULT: PASS' env PATHEM_SMOKE=1 "$BIN"
scenario "1M-row virtualization (Gate A)" 'RESULT: PASS' env PATHEM_GATE_A=1 "$BIN"
scenario "localization bundled + resolves" 'RESULT: PASS' env PATHEM_L10N_SMOKE=1 "$BIN"
scenario "organize-with-AI path"       'RESULT: (PASS|SKIP)' env PATHEM_AI_SMOKE=1 "$BIN"
scenario "torrent + magnet daemon seam" 'RESULT: PASS' env PATHEM_TORRENTS_SMOKE=1 "$BIN"
scenario "create + rename flow (real files)" 'RESULT: PASS' env PATHEM_E2E=1 "$BIN"
scenario "on-screen UI interactions"   'RESULT: PASS' env PATHEM_UI_TEST=1 "$BIN"
scenario "file search UI + scopes"     'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/search-config" PATHEM_FILE_SEARCH_TEST=1 "$BIN"
scenario "offscreen Activity log controls" 'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/activity-config" PATHEM_ACTIVITY_TEST=1 "$BIN"
scenario "offscreen Admin badge" 'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/admin-config" PATHEM_ADMIN_MODE_TEST=1 "$BIN"
scenario "Finder actions across views" 'RESULT: PASS' env PATHEM_FINDER_UI_TEST=1 "$BIN"
scenario "background view + arrange menus" 'RESULT: PASS' env PATHEM_BACKGROUND_UI_TEST=1 "$BIN"
scenario "tree stat refresh in expanded folders" 'RESULT: PASS' env PATHEM_TREE_STAT_TEST=1 "$BIN"
scenario "sidebar paste + drag preferences" 'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/sidebar-transfer-config" PATHEM_SIDEBAR_TRANSFER_UI_TEST=1 "$BIN"
scenario "configuration-root refusal guards" 'RESULT: PASS' "$ROOT/test/e2e/run.sh" --configuration-root-guards "$BIN" PATHEM_CONTENT_PREFS_UI_TEST PATHEM_SETTINGS_DEFAULTS_UI_TEST PATHEM_OPENER_UI_TEST PATHEM_LIVE_KEYS_UI_TEST PATHEM_FINDER_TREE_DROP_UI_TEST PATHEM_SIDEBAR_TRANSFER_UI_TEST PATHEM_FILE_SEARCH_TEST PATHEM_ACTIVITY_TEST PATHEM_ADMIN_MODE_TEST PATHEM_LAYOUT_MATRIX_TEST PATHEM_TRANSIENT_SURFACES_TEST PATHEM_RELEASE_TEST
scenario "pane configuration + real tabs" 'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/content-prefs-config" PATHEM_CONTENT_PREFS_UI_TEST=1 "$BIN"
scenario "gallery rules + initial defaults" 'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/gallery-prefs-config" PATHEM_CONTENT_PREFS_UI_TEST=1 PATHEM_CONTENT_PREFS_GALLERY_SAMPLE=1 "$BIN"
scenario "settings defaults + startup stores" 'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/settings-defaults-config" PATHEM_SETTINGS_DEFAULTS_UI_TEST=1 "$BIN"
scenario "Always Open With application picker" 'RESULT: PASS' env PATHEM_CONFIG_DIR="$E2E_SCRATCH/opener-config" PATHEM_OPENER_UI_TEST=1 "$BIN"
scenario "layout + listing boundaries" 'RESULT: PASS' env PATHEM_LAYOUT_UI_TEST=1 "$BIN"
PATHEM_SCENARIO_TIMEOUT=300 scenario "layout transition known-findings gate" 'RESULT: PASS' caffeinate -d -i python3 "$ROOT/test/layout_matrix_sample.py" clean --full --known-findings "$ROOT/test/layout_matrix_known_findings.json"
scenario "transient presentation inventory" 'RESULT: PASS' python3 "$ROOT/test/transient_inventory.py"
# Unit 2 qualification is explicit until the full matrix has a reviewed baseline.
# Requested comparisons still fail if the baseline is missing, invalid, or stale.
if [[ "${PATHEM_TRANSIENT_QUALIFICATION:-0}" == 1 ]]; then
    PATHEM_SCENARIO_TIMEOUT=2400 scenario "transient surface known-findings gate" 'RESULT: PASS transient known-findings comparison' python3 "$ROOT/test/transient_surfaces_full.py" --known-findings "$ROOT/test/transient_known_findings.json"
fi
scenario "transient controls + cancel" 'RESULT: PASS' env PATHEM_TRANSIENT_UI_TEST=1 "$BIN"
scenario "compiler-sensitive Arrange menu" 'RESULT: PASS' env PATHEM_COMPILER_UI_TEST=1 "$BIN"
scenario "media trim export + rejection" 'RESULT: PASS' env PATHEM_TRIM_SMOKE=1 "$BIN"
scenario "file conflicts + undo/redo/trash" 'RESULT: PASS' env PATHEM_FILES_E2E=1 "$BIN"
scenario "advanced filesystem tools"   'RESULT: PASS' env PATHEM_ADVANCED_FILES_E2E=1 "$BIN"
scenario "archives + disk utilities"   'RESULT: PASS' env PATHEM_ARCHIVES_E2E=1 "$BIN"
scenario "search + tags + metadata"    'RESULT: PASS' env PATHEM_SEARCH_METADATA_E2E=1 "$BIN"
scenario "Git + external commands"     'RESULT: PASS' env PATHEM_DEVELOPER_E2E=1 "$BIN"

# Real WebDAV CRUD through the app -> provider -> system curl boundary, backed by a hermetic
# loopback fixture rather than a public service or user-owned credentials.
WEBDAV_ROOT="$E2E_SCRATCH/webdav-root"
WEBDAV_PORT_FILE="$E2E_SCRATCH/webdav-port"
/usr/bin/python3 "$ROOT/test/e2e/webdav_fixture.py" \
  --root "$WEBDAV_ROOT" --port-file "$WEBDAV_PORT_FILE" &
WEBDAV_PID=$!
for _ in {1..100}; do
  [[ -s "$WEBDAV_PORT_FILE" ]] && break
  kill -0 "$WEBDAV_PID" 2>/dev/null || break
  sleep 0.02
done
if [[ -s "$WEBDAV_PORT_FILE" ]]; then
  WEBDAV_PORT="$(<"$WEBDAV_PORT_FILE")"
  scenario "loopback WebDAV CRUD" 'RESULT: PASS' env PATHEM_WEBDAV_E2E=1 PATHEM_WEBDAV_PORT="$WEBDAV_PORT" "$BIN"
else
  printf "  %sFAIL%s  %-34s\n" "$red" "$rst" "loopback WebDAV fixture starts"
  fail=$((fail+1))
fi

# Exercise both signed object-storage backends over real TLS without requiring cloud accounts.
# The generated CA is scoped to this process invocation and disappears with the scratch folder.
OBJECT_STORAGE_ROOT="$E2E_SCRATCH/object-storage-root"
OBJECT_STORAGE_PORT_FILE="$E2E_SCRATCH/object-storage-port"
OBJECT_STORAGE_CERT="$E2E_SCRATCH/object-storage-cert.pem"
OBJECT_STORAGE_KEY="$E2E_SCRATCH/object-storage-key.pem"
if /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
  -subj '/CN=127.0.0.1' -addext 'subjectAltName=IP:127.0.0.1' \
  -keyout "$OBJECT_STORAGE_KEY" -out "$OBJECT_STORAGE_CERT" \
  >"$E2E_SCRATCH/object-storage-openssl.log" 2>&1; then
  /usr/bin/python3 "$ROOT/test/e2e/object_storage_fixture.py" \
    --root "$OBJECT_STORAGE_ROOT" --port-file "$OBJECT_STORAGE_PORT_FILE" \
    --cert "$OBJECT_STORAGE_CERT" --key "$OBJECT_STORAGE_KEY" &
  OBJECT_STORAGE_PID=$!
  for _ in {1..100}; do
    [[ -s "$OBJECT_STORAGE_PORT_FILE" ]] && break
    kill -0 "$OBJECT_STORAGE_PID" 2>/dev/null || break
    sleep 0.02
  done
fi
if [[ -s "$OBJECT_STORAGE_PORT_FILE" ]]; then
  OBJECT_STORAGE_PORT="$(<"$OBJECT_STORAGE_PORT_FILE")"
  scenario "loopback S3 + Azure CRUD" 'RESULT: PASS' env \
    CURL_CA_BUNDLE="$OBJECT_STORAGE_CERT" SSL_CERT_FILE="$OBJECT_STORAGE_CERT" \
    PATHEM_OBJECT_STORAGE_E2E=1 PATHEM_OBJECT_STORAGE_PORT="$OBJECT_STORAGE_PORT" "$BIN"
else
  printf "  %sFAIL%s  %-34s\n" "$red" "$rst" "loopback object-storage fixture starts"
  fail=$((fail+1))
fi

# Cached pixels are evidence only after decoding and discrimination. A renderer that cannot
# composite native materials earns an explicit SKIP for visual acceptance, never a false PASS.
verify_cached_capture() {
  local name="$1" path="$2" allow_transparency="${3:-0}" out status disposition
  out="$("$CAPTURE_CHECKER" "$path" 2>&1)"; status=$?
  disposition="$(capture_disposition "$status" "$out" "$allow_transparency")"
  if [[ "$disposition" == PASS ]]; then
    printf '  %s ok %s  %s (pixel sanity only)\n' "$green" "$rst" "$name"; pass=$((pass+1))
  elif [[ "$disposition" == SKIP ]]; then
    printf '  %sSKIP%s  %s (cached pixels rejected; native appearance unverified)\n' "$yellow" "$rst" "$name"
    sed 's/^/        /' <<<"$out"; skip=$((skip+1))
  else
    printf '  %sFAIL%s  %s (capture pipeline)\n' "$red" "$rst" "$name"
    sed 's/^/        /' <<<"$out"; fail=$((fail+1))
  fi
}
timeout_run 120 env PATHEM_PREFS_SHOT=1 "$BIN" >"$E2E_SCRATCH/prefs.log" 2>&1
prefs_status=$?
assert "settings capture process exits" test "$prefs_status" -eq 0
timeout_run 120 env PATHEM_SIDEBAR_SHOT=1 "$BIN" >"$E2E_SCRATCH/sidebar.log" 2>&1
sidebar_status=$?
assert "sidebar capture process exits" test "$sidebar_status" -eq 0
verify_cached_capture "settings pixels" "$PATHEM_CAPTURE_DIR/settings_general.png"
verify_cached_capture "sidebar pixels" "$PATHEM_CAPTURE_DIR/sidebar.png"
verify_cached_capture "browser flow pixels" "$PATHEM_CAPTURE_DIR/pathem-e2e.png" 1

# Bounded representative theme/locale/long-label matrix, not an approved golden corpus.
for appearance in light dark; do
  for language in en de; do
    for long_labels in 0 1; do
      name="conflict $appearance/$language/long=$long_labels"
      capture_dir="$PATHEM_CAPTURE_DIR/$appearance-$language-$long_labels"
      mkdir -p "$capture_dir"
      timeout_run 120 env PATHEM_CONFLICT_SHOT=1 PATHEM_CAPTURE_DIR="$capture_dir" \
        PATHEM_CAPTURE_APPEARANCE="$appearance" PATHEM_CAPTURE_LONG_LABELS="$long_labels" \
        "$BIN" -AppleLanguages "($language)" >"$capture_dir/delivery.log" 2>&1
      capture_status=$?
      assert "$name process exits" test "$capture_status" -eq 0
      expected_appearance=NSAppearanceNameAqua
      [[ "$appearance" == dark ]] && expected_appearance=NSAppearanceNameDarkAqua
      assert "$name appearance + language delivered" \
        grep -q "appearance=$expected_appearance language=$language" "$capture_dir/delivery.log"
      if [[ "$long_labels" == 0 ]]; then
        expected_label=Replace
        [[ "$language" == de ]] && expected_label=Ersetzen
        assert "$name translated action delivered" grep -q "buttons=$expected_label |" "$capture_dir/delivery.log"
      else
        assert "$name long labels delivered" grep -q 'buttons=Vorhandene Datei vollständig ersetzen |' "$capture_dir/delivery.log"
      fi
      verify_cached_capture "$name pixels" "$capture_dir/conflict.png"
    done
  done
done
invalid_dir="$PATHEM_CAPTURE_DIR/invalid"
mkdir -p "$invalid_dir"
timeout_run 120 env PATHEM_CONFLICT_SHOT=1 PATHEM_CAPTURE_DIR="$invalid_dir" \
  PATHEM_CAPTURE_APPEARANCE=invalid "$BIN" >"$invalid_dir/delivery.log" 2>&1
invalid_status=$?
assert "unsupported appearance refused" test "$invalid_status" -eq 64
assert "unsupported appearance writes no PNG" test ! -e "$invalid_dir/conflict.png"

e2e_summary
