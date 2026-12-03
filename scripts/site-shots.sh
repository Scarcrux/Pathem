#!/bin/zsh
#
# Capture the website and README screenshots from the real app over the demo workspace.
#
#   scripts/site-shots.sh [output-dir] [name ...]
#
# Each shot launches the debug build with PATHEM_DEMO=1 and PATHEM_SITE_SHOT=<name> (see
# BrowserViewController+SiteShots.swift) under a throwaway config directory, lets it stage
# the composition and take a composited capture of its own window, then quits. Nothing from
# the real home folder or preferences is on screen.
#
# screencapture needs the Screen Recording right. A shell hosted inside another app may not
# have it; in that case run this script from Terminal (for example
# `open -a Terminal scripts/site-shots.command`, a two-line wrapper that calls it).
#
# Images are captured at the display's own scale. On a 1x display, switch to a scaled
# HiDPI mode first (scripts/display-mode.swift) to get 2x output, and switch back after.
# A capture taken while the window was not active (grey traffic lights) is retried.
#
# Tier 2 visual comparison (docs/VISUAL_BASELINES.md): with --compare, each capture is compared with
# an approved reference by the same comparator the in-process baselines use
# (test/e2e/visual_compare.swift). References live under
# test/visual-baselines/tier2/<key>/<name>.png (override with VISUAL_TIER2_DIR), where the key is
# macOS major.minor, backing scale and appearance. With no reference set for the current key the
# result is SKIP, with the reason; it never passes by default and never compares across keys.
# --compare-only <dir> compares existing captures and takes none, so it needs no Screen Recording
# right and opens no window. Run this tier from Terminal as a release step; it is not part of
# `make ci`, and nothing here runs on a shared desktop unattended.
#
#   scripts/site-shots.sh [--compare] [output-dir] [name ...]
#   scripts/site-shots.sh --compare-only <capture-dir> [name ...]

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/.build/debug/Pathem"
COMPARE=0; COMPARE_ONLY=0
while [[ "${1:-}" == --* ]]; do
	case "$1" in
		--compare) COMPARE=1 ;;
		--compare-only) COMPARE=1; COMPARE_ONLY=1 ;;
		*) echo "unknown option $1"; exit 2 ;;
	esac
	shift
done
OUT="${1:-$ROOT/.build/site-shots}"
shift 2>/dev/null || true
NAMES=("$@")
[[ ${#NAMES[@]} -eq 0 ]] && NAMES=(hero list icons gallery columns tree terminal torrent remote markup)
SIZE="${PATHEM_SITE_SIZE:-1440x900}"
if [[ $COMPARE_ONLY == 0 ]]; then
	[[ -x "$BIN" ]] || { echo "build first: swift build"; exit 1; }
fi
mkdir -p "$OUT"

# The tier 2 environment key. FORCE_KEY lets a test pretend to be another environment.
tier2_key() {
	local version scale appearance first
	version="$(/usr/bin/sw_vers -productVersion | /usr/bin/awk -F. '{print $1"."$2}')"
	if /usr/bin/defaults read -g AppleInterfaceStyle >/dev/null 2>&1; then appearance=dark; else appearance=light; fi
	first="$OUT/${NAMES[1]}.png"
	scale=$(( $(/usr/bin/sips -g pixelWidth "$first" 2>/dev/null | /usr/bin/awk '/pixelWidth/{print $2}') / ${SIZE%x*} ))
	(( scale < 1 )) && scale=1
	echo "tier2-macos${version}-${scale}x-${appearance}"
}

# compare_captures: 0 pass, 1 a capture differs, 3 skipped (no matching reference set).
compare_captures() {
	local key refdir comparator build_log name verdict failures=0 compared=0
	key="${VISUAL_TIER2_FORCE_KEY:-$(tier2_key)}"
	refdir="${VISUAL_TIER2_DIR:-$ROOT/test/visual-baselines/tier2}/$key"
	if [[ ! -d "$refdir" ]]; then
		echo "SKIP  tier 2: no reference set for environment key $key under ${refdir%/*} (nothing was compared)"
		return 3
	fi
	comparator="$(getconf DARWIN_USER_TEMP_DIR)pathem-visual-compare"
	build_log="${comparator}.log"
	xcrun --toolchain XcodeDefault swiftc -swift-version 6 "$ROOT/test/e2e/visual_compare.swift" -o "$comparator" >"$build_log" 2>&1 \
		|| { tail -20 "$build_log"; return 1; }
	# Pixel sanity first: two flat images agree with each other (test/e2e/capture_quality.swift).
	local quality="$(getconf DARWIN_USER_TEMP_DIR)pathem-capture-quality"
	xcrun --toolchain XcodeDefault swiftc -swift-version 6 "$ROOT/test/e2e/capture_quality.swift" -o "$quality" >"${quality}.log" 2>&1 \
		|| { tail -20 "${quality}.log"; return 1; }
	for name in "${NAMES[@]}"; do
		for image in "$OUT/$name.png" "$refdir/$name.png"; do
			[[ -f "$image" ]] || continue
			if ! "$quality" "$image" >"${quality}.out" 2>&1; then
				echo "FAIL  $name: not a usable image (pixel sanity): $(grep -E 'REJECT|ERROR' "${quality}.out" | head -1)"
				failures=$((failures + 1)); continue 2
			fi
		done
		if [[ ! -f "$refdir/$name.png" ]]; then echo "SKIP  $name: no approved reference in $key"; continue; fi
		if [[ ! -f "$OUT/$name.png" ]]; then echo "FAIL  $name: no capture to compare"; failures=$((failures + 1)); continue; fi
		compared=$((compared + 1))
		verdict="$("$comparator" compare "$OUT/$name.png" "$refdir/$name.png" --out "$OUT/compare-report" 2>&1)" || failures=$((failures + 1))
		echo "$name: $verdict"
	done
	echo "tier 2 ($key): compared $compared, failed $failures"
	[[ $failures -eq 0 ]] && return 0 || return 1
}

if [[ $COMPARE_ONLY == 1 ]]; then
	compare_captures; rc=$?
	case $rc in 0) echo "RESULT: PASS tier 2" ;; 3) echo "RESULT: SKIP tier 2"; rc=0 ;; *) echo "RESULT: FAIL tier 2" ;; esac
	exit $rc
fi
TMP="$(getconf DARWIN_USER_TEMP_DIR)"
failed=0
for name in "${NAMES[@]}"; do
	extra=()
	[[ "$name" == torrent ]] && extra+=(PATHEM_DEMO_TORRENTS=1)
	[[ "$name" == terminal ]] && extra+=(PATHEM_SITE_SETTLE=9)
	ok=0
	for attempt in 1 2 3; do
		cfg="${TMP}pathem-site-shot-config"
		/bin/rm -rf "$cfg"; mkdir -p "$cfg"
		print -r -- '{"calculateFolderSizes": true}' > "$cfg/prefs.json"
		/bin/rm -f "$OUT/$name.png"
		env PATHEM_DEMO=1 PATHEM_CONFIG_DIR="$cfg" PATHEM_SITE_SHOT="$name" PATHEM_SITE_CAPTURE=screen \
			PATHEM_SITE_SIZE="$SIZE" PATHEM_SITE_OUT="$OUT/$name.png" "${extra[@]}" "$BIN" > "$OUT/$name.log" 2>&1 &
		pid=$!
		( /bin/sleep 60; kill $pid 2>/dev/null ) &
		watchdog=$!
		wait $pid
		kill $watchdog 2>/dev/null
		/bin/rm -rf "$cfg"
		[[ -s "$OUT/$name.png" ]] || continue
		# Active window: the close button is red. Inactive: all three lights are grey.
		red=$(/usr/bin/sips -g pixelWidth "$OUT/$name.png" >/dev/null 2>&1 && \
			/usr/bin/python3 - "$OUT/$name.png" <<'PY'
import os, subprocess, sys, tempfile
src = sys.argv[1]
bmp = os.path.join(tempfile.mkdtemp(), "shot.bmp")
subprocess.run(["/usr/bin/sips", "-s", "format", "bmp", src, "--out", bmp], capture_output=True)
data = open(bmp, "rb").read()
offset = int.from_bytes(data[10:14], "little")
width = int.from_bytes(data[18:22], "little")
height = int.from_bytes(data[22:26], "little", signed=True)
step = int.from_bytes(data[28:30], "little") // 8
stride = (width * step + 3) & ~3
corner = 120 if width > 2000 else 60
best = 0
for row in range(corner):
    y = row if height < 0 else abs(height) - 1 - row  # BMP rows run bottom-up unless height < 0
    base = offset + y * stride
    for x in range(corner):
        b, g, r = data[base + x * step], data[base + x * step + 1], data[base + x * step + 2]
        best = max(best, r - max(g, b))
os.remove(bmp)
print(1 if best > 60 else 0)
PY
)
		if [[ "$red" == 1 ]]; then ok=1; break; fi
		echo "$name: window was not active on attempt $attempt, retrying"
	done
	if [[ $ok == 1 ]]; then echo "ok    $name  $OUT/$name.png"; else echo "FAIL  $name"; failed=1; fi
done
if [[ $COMPARE == 1 && $failed == 0 ]]; then
	compare_captures; rc=$?
	case $rc in 0) echo "RESULT: PASS tier 2" ;; 3) echo "RESULT: SKIP tier 2" ;; *) echo "RESULT: FAIL tier 2"; failed=1 ;; esac
fi
exit $failed
