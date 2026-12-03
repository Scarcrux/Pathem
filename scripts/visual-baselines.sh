#!/bin/bash
# Visual baselines (docs/VISUAL_BASELINES.md, Mission 53 task 1). Not part of `make ci`.
#
#   scripts/visual-baselines.sh record        render candidates into a scratch folder (never the repo)
#   scripts/visual-baselines.sh check         compare a fresh render with the recorded set for THIS environment
#   scripts/visual-baselines.sh determinism   10 renders per surface in two launches must be byte-identical
#   scripts/visual-baselines.sh session       record, then controls against that record
#   scripts/visual-baselines.sh controls      comparator self-test, the three injections, wrong-key SKIP
#
# Environment:
#   VISUAL_BASELINE_DIR         recorded sets, one folder per environment key (default test/visual-baselines)
#   VISUAL_BASELINE_CANDIDATES  where `record` writes (default $TMPDIR/pathem-visual-candidates)
#   VISUAL_BASELINE_FORCE_KEY   pretend the environment key is this (used to prove the SKIP path)
#   PATHEM_BIN                  the debug binary (default .build/debug/Pathem); build it first
#   VISUAL_BASELINE_RENDER_HOOK program run as <hook> <outdir> <repeat> <inject> <anchor> instead of
#                               launching the binary here (used to render inside the VM; see
#                               the lane rules: windowed runs never happen on the host)
#
# `check` never updates anything. With no recorded set whose manifest names the current key it
# prints RESULT: SKIP and the reason; it never passes by default and never compares against another
# environment's images.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BIN="${PATHEM_BIN:-$ROOT/.build/debug/Pathem}"
BASE_DIR="${VISUAL_BASELINE_DIR:-$ROOT/test/visual-baselines}"
CANDIDATES="${VISUAL_BASELINE_CANDIDATES:-${TMPDIR:-/tmp}/pathem-visual-candidates}"
ANCHOR="2020-06-15T12:00:00Z"
SURFACES=(list-dark icon-dark rename-sheet terminal-list-dark tree-dark list-light sidebar-compact-dark settings-general)
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pathem-visual.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# Windowed renders never run on a host: without a render hook the script must itself be inside a VM.
# (Refused before anything else, so even a mistaken call cannot open a window on a shared desktop.)
if [[ -z "${VISUAL_BASELINE_RENDER_HOOK:-}" && "$(/usr/sbin/sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]]; then
  echo "RESULT: FAIL visual baselines require a VM or VISUAL_BASELINE_RENDER_HOOK (no windowed run on a host)"
  exit 2
fi

[[ -x "$BIN" || -n "${VISUAL_BASELINE_RENDER_HOOK:-}" ]] || { echo "RESULT: FAIL no debug binary at $BIN (swift build first)"; exit 2; }

COMPARE="$WORK/visual_compare"
xcrun --toolchain XcodeDefault swiftc -swift-version 6 test/e2e/visual_compare.swift -o "$COMPARE" \
  >"$WORK/compare-build.log" 2>&1 || { tail -20 "$WORK/compare-build.log"; exit 1; }

# Pixel sanity before any comparison: decode, complete PNG, opaque, range, colors and detail
# (test/e2e/capture_quality.swift). Two flat images agree with each other, so a comparison alone
# cannot tell "matches" from "both blank". "Usable pixels", not visual approval.
QUALITY="$WORK/capture_quality"
xcrun --toolchain XcodeDefault swiftc -swift-version 6 test/e2e/capture_quality.swift -o "$QUALITY" \
  >"$WORK/quality-build.log" 2>&1 || { tail -20 "$WORK/quality-build.log"; exit 1; }

# sanity <what> <file>...: 0 if every image is usable, else prints each rejection and returns 1.
sanity() {
  local what="$1"; shift
  if ! "$QUALITY" "$@" >"$WORK/sanity.out" 2>&1; then
    echo "RESULT: FAIL $what are not usable images (pixel sanity)"; grep -E "REJECT|ERROR" "$WORK/sanity.out" || cat "$WORK/sanity.out"
    return 1
  fi
}

# render <outdir> <repeat> [inject]: one app launch. Sets KEY and leaves <outdir>.log.
render() {
  local out="$1" repeat="$2" inject="${3:-}" scratch
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/pathem-vb-run.XXXXXX")"
  local -a envs=(PATHEM_VISUAL_BASELINE_TEST=1 PATHEM_DEMO=1 PATHEM_RELEASE_TEST=1
    PATHEM_CONFIG_DIR="$scratch/config" PATHEM_DEMO_ROOT="$scratch/demo"
    PATHEM_DEMO_ANCHOR="$ANCHOR" TZ=UTC LANG=en_US.UTF-8
    PATHEM_VISUAL_BASELINE_OUT="$out" PATHEM_VISUAL_BASELINE_REPEAT="$repeat")
  [[ -n "$inject" ]] && envs+=(PATHEM_LAYOUT_MATRIX_INJECT="$inject")
  mkdir -p "$out"
  local rc
  if [[ -n "${VISUAL_BASELINE_RENDER_HOOK:-}" ]]; then
    # A windowed render never runs on the host: the hook runs it elsewhere (the VM) and
    # leaves <out>/*.png and <out>.log here, exactly as a local launch would.
    "$VISUAL_BASELINE_RENDER_HOOK" "$out" "$repeat" "$inject" "$ANCHOR"
    rc=$?
  else
    env "${envs[@]}" "$BIN" >"$out.log" 2>&1 &
    local pid=$!
    # Watchdog by captured PID, never by name pattern.
    ( sleep 120; kill -9 "$pid" 2>/dev/null ) &
    local dog=$!
    wait "$pid"; rc=$?
    kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null
  fi
  rm -rf "$scratch"
  KEY="$(sed -n 's/^VISUALBASELINE: KEY //p' "$out.log" | head -1)"
  [[ -n "${VISUAL_BASELINE_FORCE_KEY:-}" ]] && KEY="$VISUAL_BASELINE_FORCE_KEY"
  if [[ $rc -ne 0 || -z "$KEY" ]]; then
    echo "RESULT: FAIL render exit $rc"; tail -15 "$out.log"; return 1
  fi
  local -a produced=()
  local surface frame
  for surface in "${SURFACES[@]}"; do
    for ((frame = 0; frame < repeat; frame++)); do produced+=("$out/$surface.$frame.png"); done
  done
  sanity "the rendered captures" "${produced[@]}" || return 1
}

# masks_for <log> <surface>: "--mask x,y,w,h" arguments recorded by that render.
masks_for() {
  sed -n "s/^VISUALBASELINE: MASK $2 \([0-9]*\) \([0-9]*\) \([0-9]*\) \([0-9]*\)$/--mask \1,\2,\3,\4/p" "$1"
}

# compare_set <renders dir> <log> <baseline dir> <report dir>: prints per-surface verdicts; returns failures.
compare_set() {
  local renders="$1" baseline="$3" report="$4" failed=0 s masks
  for s in "${SURFACES[@]}"; do
    # The baseline's own mask applies; the actual render's mask is not trusted (an injection can move it).
    masks="$(python3 - "$baseline/manifest.json" "$s" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
parts = ["--mask %d,%d,%d,%d" % tuple(r) for r in d.get("masks", {}).get(sys.argv[2], [])]
t = d.get("thresholds", {}).get(sys.argv[2])
if t is not None:
    parts.append("--threshold %d" % t)
print(" ".join(parts))
PY
)"
    # shellcheck disable=SC2086
    out="$("$COMPARE" compare "$renders/$s.0.png" "$baseline/$s.png" $masks --out "$report" 2>&1)" || failed=$((failed + 1))
    echo "  $s: $out"
  done
  return $failed
}

write_manifest() { # <dir> <key> <log>
  python3 - "$1" "$2" "$3" "${SURFACES[@]}" <<'PY'
import json, re, sys
d, key, log, surfaces = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
masks = {s: [] for s in surfaces}
for line in open(log):
    m = re.match(r"VISUALBASELINE: MASK (\S+) (\d+) (\d+) (\d+) (\d+)", line)
    if m: masks[m.group(1)].append([int(x) for x in m.groups()[1:]])
note = ("masks cover exactly two right-pane buttons (new-tab plus, hidden-files eye) located from live "
        "view frames; their glyph renders one of two ways per launch in the VM, cause unproven "
        "(backdrop sampling behind the occluded window is suspected); the terminal mask is the live shell. "
        "A defect inside a mask is not caught.")
# Lower than the default 24 only where renders are byte-identical (outside masks) and the
# defect is low contrast: the ghost stripes are about 11 of 255 levels apart.
thresholds = {"tree-dark": 6}
json.dump({"key": key, "surfaces": surfaces, "masks": masks, "mask_note": note, "thresholds": thresholds}, open(d + "/manifest.json", "w"), indent=1)
PY
}

# find_set: the recorded set for the current KEY, or return 1 (caller prints SKIP).
find_set() {
  SET="$BASE_DIR/$KEY"
  [[ -f "$SET/manifest.json" ]] || return 1
  python3 - "$SET/manifest.json" "$KEY" <<'PY' || return 1
import json, sys
sys.exit(0 if json.load(open(sys.argv[1])).get("key") == sys.argv[2] else 1)
PY
}

skip() { echo "RESULT: SKIP no recorded baseline set for environment key $KEY under $BASE_DIR (nothing was compared)"; }

case "${1:-}" in
record)
  render "$WORK/rec" 1 || exit 1
  dest="$CANDIDATES/$KEY"
  rm -rf "$dest"; mkdir -p "$dest"
  for s in "${SURFACES[@]}"; do cp "$WORK/rec/$s.0.png" "$dest/$s.png"; done
  write_manifest "$dest" "$KEY" "$WORK/rec.log"
  echo "candidates for key $KEY written to $dest (not in the repository; a person must approve them)"
  echo "RESULT: PASS recorded candidates"
  ;;
check)
  render "$WORK/chk" 1 || exit 1
  find_set || { skip; exit 0; }
  echo "environment key $KEY"
  baseline_files=(); for s in "${SURFACES[@]}"; do baseline_files+=("$SET/$s.png"); done
  sanity "the recorded baselines" "${baseline_files[@]}" || exit 1
  compare_set "$WORK/chk" "$WORK/chk.log" "$SET" "${VISUAL_BASELINE_REPORT:-$WORK/report}"; n=$?
  if [[ $n -eq 0 ]]; then echo "RESULT: PASS ${#SURFACES[@]} surfaces match"; else
    echo "RESULT: FAIL $n surface(s) differ"; exit 1; fi
  ;;
determinism)
  bad=0
  launches="${VISUAL_BASELINE_LAUNCHES:-2}"
  for launch in $(seq 1 "$launches"); do render "$WORK/det$launch" "$([[ $launches -gt 2 ]] && echo 2 || echo 10)" || exit 1; done
  if [[ -n "${VISUAL_BASELINE_KEEP:-}" ]]; then rm -rf "$VISUAL_BASELINE_KEEP"; mkdir -p "$VISUAL_BASELINE_KEEP"; cp -R "$WORK"/det[0-9]* "$VISUAL_BASELINE_KEEP"/; fi
  for s in "${SURFACES[@]}"; do
    n="$(shasum -a 256 "$WORK"/det[0-9]*/"$s".*.png | awk '{print $1}' | sort -u | wc -l | tr -d ' ')"
    echo "  $s: $(ls "$WORK"/det[0-9]*/"$s".*.png | wc -l | tr -d ' ') renders, $n distinct"
    if [[ "$n" != 1 ]]; then
      # Byte-identical is required outside the recorded masks (a live shell is masked). Compare
      # every render with the first, exactly, with the surface's own mask.
      masks="$(masks_for "$WORK/det1.log" "$s")"
      if [[ -z "$masks" ]]; then bad=$((bad + 1)); echo "    not identical and nothing is masked"; continue; fi
      same=1
      for f in "$WORK"/det[0-9]*/"$s".*.png; do
        # shellcheck disable=SC2086
        "$COMPARE" compare "$f" "$WORK/det1/$s.0.png" $masks --exact >/dev/null 2>&1 || same=0
      done
      if [[ $same == 1 ]]; then echo "    identical outside the mask: $masks"; else bad=$((bad + 1)); echo "    differs outside the mask"; fi
    fi
  done
  if [[ $bad -eq 0 ]]; then echo "RESULT: PASS byte-identical across 10 renders x 2 launches"; else
    echo "RESULT: FAIL $bad surface(s) not byte-identical (exclude and list them; do not widen tolerance)"; exit 1; fi
  ;;
controls)
  fail=0
  "$COMPARE" --self-test | tail -1 | grep -q 'RESULT: PASS' && echo "comparator controls: PASS" || { echo "comparator controls: FAIL"; fail=1; }
  render "$WORK/clean" 1 || exit 1
  find_set || { skip; exit 1; }
  echo "clean render (no injection):"
  compare_set "$WORK/clean" "$WORK/clean.log" "$SET" "$WORK/report-clean" && echo "  clean: PASS" || { echo "  clean: FAIL"; fail=1; }
  for pair in terminal-collapse:terminal-list-dark icon-label-short:icon-dark accessory-short:rename-sheet ghost-stripes:tree-dark plant-pane-shift:sidebar-compact-dark plant-settings-shift:settings-general; do
    inj="${pair%%:*}"; target="${pair##*:}"
    render "$WORK/inj-$inj" 1 "$inj" || { fail=1; continue; }
    grep -q "LAYOUTMATRIX: INJECT $inj" "$WORK/inj-$inj.log" || { echo "$inj: injection NOT delivered"; fail=1; continue; }
    echo "injection $inj (must turn $target red):"
    compare_set "$WORK/inj-$inj" "$WORK/inj-$inj.log" "$SET" "$WORK/report-$inj" >"$WORK/inj-$inj.out"; cat "$WORK/inj-$inj.out"
    if grep -q "^  $target: VISUALCOMPARE: FAIL" "$WORK/inj-$inj.out"; then echo "  $inj: RED as required"; else echo "  $inj: LEFT $target GREEN"; fail=1; fi
  done
  echo "wrong environment key must SKIP:"
  wrong="$(VISUAL_BASELINE_FORCE_KEY=macos99.0-9x-light-accent9-UTC-xx "$0" check 2>&1 | tail -1)"
  echo "  $wrong"
  [[ "$wrong" == RESULT:\ SKIP* ]] || { echo "  wrong key did not SKIP"; fail=1; }
  [[ $fail -eq 0 ]] && echo "RESULT: PASS controls" || { echo "RESULT: FAIL controls"; exit 1; }
  ;;
inject)
  # One injected launch, kept for inspection: inject <name>. Compares with the set for this key.
  render "$WORK/inj" 1 "${2:?injection name}" || exit 1
  [[ -n "${VISUAL_BASELINE_KEEP:-}" ]] && { rm -rf "$VISUAL_BASELINE_KEEP"; mkdir -p "$VISUAL_BASELINE_KEEP"; cp -R "$WORK"/inj "$WORK"/inj.log "$VISUAL_BASELINE_KEEP"/; }
  grep -E "LAYOUTMATRIX: INJECT|VISUALBASELINE: (FAIL|KEY)" "$WORK/inj.log"
  if find_set; then compare_set "$WORK/inj" "$WORK/inj.log" "$SET" "$WORK/report-inj" || true; else skip; fi
  ;;
session)
  # record, then run the controls against what was just recorded (one VM gate hold).
  "$0" record || exit 1
  VISUAL_BASELINE_DIR="$CANDIDATES" "$0" controls
  ;;
*) echo "usage: $0 record|check|determinism|controls|session" >&2; exit 2 ;;
esac
