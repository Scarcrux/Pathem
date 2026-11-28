#!/usr/bin/env bash
#
# Distribution-shape checks for an assembled Pathem.app. Read-only: never signs, notarizes,
# uploads or touches the Keychain. Each check prints one PASS/FAIL line; exit status is 0 only
# when every check passes.
#
#   scripts/check_bundle.sh bundle <Pathem.app> [ARCHS]
#       Every Mach-O in the bundle (app, helpers, frameworks and their nested code) is
#       inspected with `lipo -archs` and `codesign -d --verbose`: it must verify, carry the
#       Hardened Runtime flag, and share one signing identity. The helpers package.sh ships
#       must all be present. Architectures are asserted ONLY when ARCHS names more than one
#       (a host-arch build is the default and is merely reported).
#   scripts/check_bundle.sh cli <Pathem.app>
#       Smoke the bundled `pathem-cli` through --print: open for a folder, reveal for a file,
#       explicit verbs, and the failure exits for a missing path and for bad usage.
#   scripts/check_bundle.sh appcast <appcast.xml> [Pathem.app]
#       Update metadata structure: every item has an https enclosure with a sparkle:version,
#       an edSignature and a positive length, and versions are unique. With an app, the newest
#       item must be at least the app's CFBundleVersion and agree on the minimum macOS.
#   scripts/check_bundle.sh self-test
#       Run each check against a good fixture and against negative fixtures that must fail.
#
# Criteria and controls: docs/DISTRIBUTION_SHAPE_TESTING.md

set -uo pipefail

# Keep in step with helperNames in scripts/package.sh.
EXPECTED_HELPERS=(pathem-afc pathem-adb pathem-torrentd pathem-cli pathem-ext-launch pathem-admin-helper)
ADMIN_ID="com.scarcrux.pathem.admin-helper"

failures=0
pass() { printf 'PASS %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; failures=$((failures + 1)); }

usage() {
	sed -n '3,22p' "$0" >&2
	exit 2
}

# Every Mach-O file (not symlink) under the bundle's code locations.
macho_files() {
	local app="$1" f
	while IFS= read -r -d '' f; do
		[[ "$(file -b "$f")" == *Mach-O* ]] && printf '%s\n' "$f"
	done < <(find "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Library" \
		-type f -print0 2>/dev/null)
}

check_bundle() {
	local app="$1" archs="${2:-}"
	[[ -d "$app/Contents" ]] || { fail "not an app bundle: $app"; return; }

	local helper missing=""
	for helper in "${EXPECTED_HELPERS[@]}"; do
		[[ -x "$app/Contents/MacOS/$helper" ]] || missing+=" $helper"
	done
	if [[ -z "$missing" ]]; then
		pass "B1 all ${#EXPECTED_HELPERS[@]} helpers are bundled"
	else
		fail "B1 helpers missing:$missing"
	fi

	local files=() f
	while IFS= read -r f; do files+=("$f"); done < <(macho_files "$app")
	if [[ ${#files[@]} -eq 0 ]]; then
		fail "B2 no Mach-O executables found in the bundle"
		return
	fi

	local want_all=0
	[[ "$archs" == *" "* ]] && want_all=1
	local bad_arch="" bad_sig="" bad_hr="" identities="" rel archlist details flags
	for f in "${files[@]}"; do
		rel="${f#"$app"/}"
		archlist="$(lipo -archs "$f" 2>/dev/null)"
		if [[ $want_all == 1 ]]; then
			local a
			for a in $archs; do
				[[ " $archlist " == *" $a "* ]] || bad_arch+=" $rel(has: ${archlist:-none}; want $a)"
			done
		fi
		if ! codesign --verify --strict "$f" 2>/dev/null; then
			bad_sig+=" $rel"
			continue
		fi
		details="$(codesign -d --verbose=2 "$f" 2>&1)"
		flags="$(sed -n 's/^CodeDirectory .*flags=\(0x[0-9a-f]*([^)]*)\).*/\1/p' <<<"$details")"
		[[ "$flags" == *runtime* ]] || bad_hr+=" $rel"
		# Signing identity: ad-hoc has no Authority line; otherwise the leaf authority + team.
		identities+="$(sed -n -e 's/^Signature=adhoc$/adhoc/p' -e 's/^TeamIdentifier=//p' <<<"$details" | tr '\n' ' ')"$'\n'
	done

	if [[ $want_all == 1 ]]; then
		[[ -z "$bad_arch" ]] && pass "B2 every executable has all of: $archs" \
			|| fail "B2 architecture shortfall:$bad_arch"
	else
		pass "B2 architectures reported only (ARCHS='${archs:-unset}'): main $(lipo -archs "$app/Contents/MacOS/Pathem" 2>/dev/null)"
	fi
	[[ -z "$bad_sig" ]] && pass "B3 all ${#files[@]} Mach-O files verify (codesign --strict)" \
		|| fail "B3 signature does not verify:$bad_sig"
	[[ -z "$bad_hr" ]] && pass "B4 Hardened Runtime on every Mach-O" \
		|| fail "B4 Hardened Runtime missing:$bad_hr"

	local distinct
	distinct="$(sed '/^$/d' <<<"$identities" | sort -u | wc -l | tr -d ' ')"
	if [[ "$distinct" == 1 ]]; then
		pass "B5 one signing identity across the bundle"
	else
		fail "B5 $distinct different signing identities across the bundle"
	fi

	local admin_identifier
	admin_identifier="$(codesign -d --verbose=2 "$app/Contents/MacOS/pathem-admin-helper" 2>&1 | sed -n 's/^Identifier=//p')"
	if [[ "$admin_identifier" == "$ADMIN_ID" ]]; then
		pass "B6 admin helper signed with identifier $ADMIN_ID"
	else
		fail "B6 admin helper identifier '${admin_identifier:-none}' (want $ADMIN_ID)"
	fi

	local feed key
	feed="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$app/Contents/Info.plist" 2>/dev/null)"
	key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist" 2>/dev/null)"
	if [[ "$feed" =~ ^https://.+/appcast\.xml$ && -n "$key" && "$key" != "REPLACE_WITH_SPARKLE_PUBLIC_KEY" ]] \
		&& [[ "$(printf '%s' "$key" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" == 32 ]]; then
		pass "B7 update metadata: https appcast feed and a 32-byte EdDSA public key"
	else
		fail "B7 update metadata: feed '${feed:-none}', key '${key:-none}'"
	fi
}

check_cli() {
	local app cli
	app="$(cd "$1" 2>/dev/null && pwd)" || { fail "C0 not a directory: $1"; return; }
	cli="$app/Contents/MacOS/pathem-cli"
	[[ -x "$cli" ]] || { fail "C0 no bundled CLI at $cli"; return; }
	local tmp out
	tmp="$(mktemp -d)"
	mkdir "$tmp/folder"
	: >"$tmp/file.txt"
	# The CLI keeps the path it is given (no symlink resolution), so compare as passed.
	local real="$tmp"

	out="$("$cli" --print "$real/folder" 2>&1)"
	[[ "$out" == "pathem://open?path=$real/folder" ]] && pass "C1 a folder opens (open URL)" \
		|| fail "C1 folder: got '$out'"
	out="$("$cli" --print "$real/file.txt" 2>&1)"
	[[ "$out" == "pathem://reveal?path=$real/file.txt" ]] && pass "C2 a file reveals (reveal URL)" \
		|| fail "C2 file: got '$out'"
	out="$("$cli" --print reveal "$real/folder" 2>&1)"
	[[ "$out" == "pathem://reveal?path=$real/folder" ]] && pass "C3 explicit reveal overrides the folder default" \
		|| fail "C3 explicit reveal: got '$out'"
	out="$(cd "$real" && "$cli" --print file.txt 2>&1)"
	# The cwd may be reported through its symlink-resolved path, so match the tail only.
	[[ "$out" == "pathem://reveal?path=/"*"/file.txt" ]] && pass "C4 a relative path resolves against the cwd" \
		|| fail "C4 relative: got '$out'"
	"$cli" --print "$real/missing" >/dev/null 2>&1
	[[ $? == 1 ]] && pass "C5 a missing path exits 1" || fail "C5 missing path did not exit 1"
	"$cli" --bogus-flag >/dev/null 2>&1
	[[ $? == 2 ]] && pass "C6 bad usage exits 2" || fail "C6 bad usage did not exit 2"
	rm -rf "$tmp"
}

check_appcast() {
	local feed="$1" app="${2:-}" app_build="" app_minos=""
	if [[ -n "$app" ]]; then
		app_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist" 2>/dev/null)"
		app_minos="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist" 2>/dev/null)"
	fi
	[[ -r "$feed" ]] || { fail "D0 unreadable appcast: $feed"; return; }
	local verdict
	verdict="$(python3 -I - "$feed" "$app_build" "$app_minos" <<'PY'
import sys
import xml.etree.ElementTree as ET

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
try:
    root = ET.parse(sys.argv[1]).getroot()
except ET.ParseError as e:
    print(f"not well-formed XML: {e}")
    sys.exit(0)
items = root.findall("./channel/item")
if not items:
    print("no <item> entries")
    sys.exit(0)
versions = []
for n, item in enumerate(items, 1):
    enc = item.find("enclosure")
    if enc is None:
        print(f"item {n}: no enclosure")
        sys.exit(0)
    url = enc.get("url", "")
    if not url.startswith("https://"):
        print(f"item {n}: enclosure url is not https: {url!r}")
        sys.exit(0)
    version = enc.get(SPARKLE + "version") or (item.findtext(SPARKLE + "version") or "")
    if not version.isdigit():
        print(f"item {n}: sparkle:version missing or not numeric: {version!r}")
        sys.exit(0)
    versions.append(version)
    if not enc.get(SPARKLE + "edSignature"):
        print(f"item {n}: no sparkle:edSignature")
        sys.exit(0)
    length = enc.get("length", "")
    if not length.isdigit() or int(length) <= 0:
        print(f"item {n}: enclosure length missing or not positive: {length!r}")
        sys.exit(0)
if len(set(versions)) != len(versions):
    print(f"duplicate sparkle:version values: {versions}")
    sys.exit(0)
if sys.argv[2]:
    newest = items[0]
    nv = newest.findtext(SPARKLE + "version") or newest.find("enclosure").get(SPARKLE + "version")
    if int(nv) < int(sys.argv[2]):
        print(f"newest item version {nv} is older than the app's build {sys.argv[2]}")
        sys.exit(0)
    minos = newest.findtext(SPARKLE + "minimumSystemVersion") or ""
    if minos != sys.argv[3]:
        print(f"newest item minimumSystemVersion {minos!r} differs from the app's {sys.argv[3]!r}")
        sys.exit(0)
print("OK", len(items))
PY
)"
	if [[ "$verdict" == OK* ]]; then
		pass "D1 appcast: ${verdict#OK } item(s), each https, versioned, signed and sized"
	else
		fail "D1 appcast: $verdict"
	fi
}

# --- self-test -----------------------------------------------------------------------------

# Build a fake bundle: tiny real Mach-O executables for every expected helper plus the app,
# signed with the Hardened Runtime. $1 dir, $2 arch list for the executables.
make_fixture_app() {
	local dir="$1" archs="$2" app="$1/Pathem.app" src="$1/main.c" arch_flags=() a
	mkdir -p "$app/Contents/MacOS"
	printf 'int main(void){return 0;}\n' >"$src"
	for a in $archs; do arch_flags+=(-arch "$a"); done
	local name
	for name in Pathem "${EXPECTED_HELPERS[@]}"; do
		xcrun clang "${arch_flags[@]}" -o "$app/Contents/MacOS/$name" "$src" 2>/dev/null || return 1
	done
	cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Pathem</string>
<key>CFBundleIdentifier</key><string>test.pathem.fixture</string>
<key>SUFeedURL</key><string>https://example.com/appcast.xml</string>
<key>SUPublicEDKey</key><string>y0Bp4u87uFWk1i2k7TUTxRI95NyV/d3e3Exe4JAifDI=</string>
</dict></plist>
PLIST
	sign_fixture "$app"
}

sign_fixture() {
	local app="$1" name
	for name in "${EXPECTED_HELPERS[@]}"; do
		if [[ "$name" == pathem-admin-helper ]]; then
			codesign --force --options runtime --sign - --identifier "$ADMIN_ID" "$app/Contents/MacOS/$name" 2>/dev/null
		else
			codesign --force --options runtime --sign - "$app/Contents/MacOS/$name" 2>/dev/null
		fi
	done
	codesign --force --options runtime --sign - "$app/Contents/MacOS/Pathem" 2>/dev/null
}

# Expect the command to produce a FAIL line (and a non-zero count); report the control.
expect_red() {
	local label="$1"; shift
	local before=$failures
	local out
	out="$("$@")"
	if [[ "$out" == *FAIL* ]]; then
		printf 'CONTROL red as required: %s\n' "$label"
	else
		printf 'CONTROL NOT RED: %s\n' "$label"
		self_failures=$((self_failures + 1))
	fi
	failures=$before
}

expect_green() {
	local label="$1"; shift
	local out
	out="$("$@")"
	if [[ "$out" != *FAIL* && "$out" == *PASS* ]]; then
		printf 'CONTROL green as required: %s\n' "$label"
	else
		printf 'CONTROL NOT GREEN: %s\n%s\n' "$label" "$out"
		self_failures=$((self_failures + 1))
	fi
}

# A version of check_bundle's output where only the sub-shell's text matters.
run_bundle() { ( failures=0; check_bundle "$@" ); }
run_appcast() { ( failures=0; check_appcast "$@" ); }
run_appcast_app() { ( failures=0; check_appcast "$@" ); }
run_cli() { ( failures=0; check_cli "$@" ); }

self_test() {
	self_failures=0
	local tmp
	tmp="$(mktemp -d)"
	trap 'rm -rf "$tmp"' RETURN
	local host
	host="$(uname -m)"

	# Single-arch fixture, ARCHS names one arch: must pass (arch is reported, not asserted).
	mkdir "$tmp/single"
	make_fixture_app "$tmp/single" "$host" || { echo "SKIP self-test: cannot compile fixtures"; return 0; }
	expect_green "single-arch bundle, ARCHS=$host" run_bundle "$tmp/single/Pathem.app" "$host"
	expect_green "single-arch bundle, ARCHS unset" run_bundle "$tmp/single/Pathem.app"
	# Same bundle but the caller asked for two arches: the shortfall must be caught.
	expect_red "single-arch bundle claimed universal" run_bundle "$tmp/single/Pathem.app" "arm64 x86_64"

	# Universal fixture: passes the two-arch assertion.
	mkdir "$tmp/universal"
	if make_fixture_app "$tmp/universal" "arm64 x86_64"; then
		expect_green "universal bundle, ARCHS=arm64 x86_64" run_bundle "$tmp/universal/Pathem.app" "arm64 x86_64"
	else
		echo "NOTE universal fixture could not be built; two-arch green control not run"
	fi

	# Unsigned helper.
	cp -R "$tmp/single/Pathem.app" "$tmp/unsigned.app"
	codesign --remove-signature "$tmp/unsigned.app/Contents/MacOS/pathem-afc" 2>/dev/null
	expect_red "an unsigned helper" run_bundle "$tmp/unsigned.app" "$host"

	# Signed without the Hardened Runtime.
	cp -R "$tmp/single/Pathem.app" "$tmp/nohr.app"
	codesign --force --sign - "$tmp/nohr.app/Contents/MacOS/pathem-adb" 2>/dev/null
	expect_red "a helper without Hardened Runtime" run_bundle "$tmp/nohr.app" "$host"

	# Missing helper.
	cp -R "$tmp/single/Pathem.app" "$tmp/nohelper.app"
	rm "$tmp/nohelper.app/Contents/MacOS/pathem-torrentd"
	expect_red "a missing helper" run_bundle "$tmp/nohelper.app" "$host"

	# Wrong admin-helper identifier.
	cp -R "$tmp/single/Pathem.app" "$tmp/badid.app"
	codesign --force --options runtime --sign - --identifier wrong.id "$tmp/badid.app/Contents/MacOS/pathem-admin-helper" 2>/dev/null
	expect_red "a wrong admin helper identifier" run_bundle "$tmp/badid.app" "$host"

	# Placeholder Sparkle key.
	cp -R "$tmp/single/Pathem.app" "$tmp/nokey.app"
	/usr/libexec/PlistBuddy -c 'Set :SUPublicEDKey REPLACE_WITH_SPARKLE_PUBLIC_KEY' "$tmp/nokey.app/Contents/Info.plist"
	expect_red "the placeholder Sparkle key" run_bundle "$tmp/nokey.app" "$host"

	# CLI controls: a stand-in that ignores its arguments must fail every routing check.
	cp -R "$tmp/single/Pathem.app" "$tmp/badcli.app"
	printf '#!/bin/sh\necho pathem://nothing\nexit 0\n' >"$tmp/badcli.app/Contents/MacOS/pathem-cli"
	chmod +x "$tmp/badcli.app/Contents/MacOS/pathem-cli"
	expect_red "a CLI that ignores open/reveal routing" run_cli "$tmp/badcli.app"
	# Green control: a stand-in that implements the contract.
	cp -R "$tmp/single/Pathem.app" "$tmp/goodcli.app"
	cat >"$tmp/goodcli.app/Contents/MacOS/pathem-cli" <<'SH'
#!/bin/sh
[ "$1" = "--print" ] || exit 2
shift
verb=""
case "$1" in open|reveal|preview) verb="$1"; shift;; esac
[ $# -eq 1 ] || exit 2
case "$1" in /*) p="$1";; *) p="$PWD/$1";; esac
[ -e "$p" ] || exit 1
if [ -z "$verb" ]; then if [ -d "$p" ]; then verb=open; else verb=reveal; fi; fi
echo "pathem://$verb?path=$p"
SH
	chmod +x "$tmp/goodcli.app/Contents/MacOS/pathem-cli"
	expect_green "a CLI that honors the routing contract" run_cli "$tmp/goodcli.app"

	# Appcast fixtures.
	local ns='xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"'
	appcast() { # version signature length url  (the item shape scripts/release.sh writes)
		printf '<?xml version="1.0"?><rss version="2.0" %s><channel><item><title>t</title><sparkle:version>%s</sparkle:version><sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion><enclosure url="%s" %s length="%s" type="application/octet-stream" /></item></channel></rss>\n' \
			"$ns" "$1" "$4" "${2:+sparkle:edSignature=\"$2\"}" "$3"
	}
	appcast 5 "c2ln" 1000 "https://example.com/Pathem.dmg" >"$tmp/good.xml"
	expect_green "a signed, sized, https appcast" run_appcast "$tmp/good.xml"
	appcast 5 "" 1000 "https://example.com/Pathem.dmg" >"$tmp/nosig.xml"
	expect_red "an appcast item without a signature" run_appcast "$tmp/nosig.xml"
	appcast 5 "c2ln" 0 "https://example.com/Pathem.dmg" >"$tmp/nolen.xml"
	expect_red "an appcast item with zero length" run_appcast "$tmp/nolen.xml"
	appcast 5 "c2ln" 1000 "http://example.com/Pathem.dmg" >"$tmp/http.xml"
	expect_red "an appcast item over plain http" run_appcast "$tmp/http.xml"
	appcast x "c2ln" 1000 "https://example.com/Pathem.dmg" >"$tmp/badver.xml"
	expect_red "an appcast item with a non-numeric version" run_appcast "$tmp/badver.xml"
	# Cross-check against the app: a feed older than the app, or with another minimum OS.
	/usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 5' -c 'Add :LSMinimumSystemVersion string 14.0' "$tmp/single/Pathem.app/Contents/Info.plist"
	expect_green "a feed at least as new as the app" run_appcast_app "$tmp/good.xml" "$tmp/single/Pathem.app"
	/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 6' "$tmp/single/Pathem.app/Contents/Info.plist"
	expect_red "a feed older than the app's build" run_appcast_app "$tmp/good.xml" "$tmp/single/Pathem.app"
	/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 5' -c 'Set :LSMinimumSystemVersion 15.0' "$tmp/single/Pathem.app/Contents/Info.plist"
	expect_red "a feed whose minimum macOS differs from the app" run_appcast_app "$tmp/good.xml" "$tmp/single/Pathem.app"
	printf '<rss><channel></rss>' >"$tmp/broken.xml"
	expect_red "malformed appcast XML" run_appcast "$tmp/broken.xml"

	if [[ $self_failures -eq 0 ]]; then
		echo "RESULT: PASS"
	else
		echo "RESULT: FAIL ($self_failures control(s) did not behave)"
		return 1
	fi
}

case "${1:-}" in
	bundle) [[ $# -ge 2 && $# -le 3 ]] || usage; check_bundle "$2" "${3:-}" ;;
	cli) [[ $# -eq 2 ]] || usage; check_cli "$2" ;;
	appcast) [[ $# -ge 2 && $# -le 3 ]] || usage; check_appcast "$2" "${3:-}" ;;
	self-test) self_test; exit $? ;;
	*) usage ;;
esac

if [[ $failures -eq 0 ]]; then
	echo "RESULT: PASS"
else
	echo "RESULT: FAIL ($failures)"
	exit 1
fi
