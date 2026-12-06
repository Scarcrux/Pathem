#!/bin/bash
set -euo pipefail
: "${DEVELOPER_ID:?Set a Developer ID Application signing identity}"
archive="${1:?Provide a private output ZIP path}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/pathem-transport.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swift="$(xcrun --toolchain XcodeDefault --find swift)"
"$swift" build --package-path "$root" --build-system native --jobs 4 --product pathem-extensionkit-fixture
binaries="$("$swift" build --package-path "$root" --build-system native --show-bin-path)"
companion="$scratch/Pathem Transport Fixture.app"
extension="$companion/Contents/Extensions/Fixture.appex"
mkdir -p "$companion/Contents/MacOS" "$extension/Contents/MacOS"
xcrun --toolchain XcodeDefault swiftc -target "$(uname -m)-apple-macos15.0" \
    "$root/test/extensionkit-spike/Sources/SpikeCompanion/main.swift" \
    -o "$companion/Contents/MacOS/Companion"
cp "$binaries/pathem-extensionkit-fixture" "$extension/Contents/MacOS/Fixture"
python3 - "$companion" "$extension" "$scratch/sandbox.plist" "${PATHEM_TRANSPORT_FIXTURE_BASE:-com.scarcrux.pathem.transport-test}" <<'PY'
import pathlib
import plistlib
import sys

companion, extension, sandbox = map(pathlib.Path, sys.argv[1:4])
base = sys.argv[4]
if base not in {"com.scarcrux.pathem.transport-test", "org.example.pathem-sdk-qa"}:
    raise SystemExit("unsupported transport fixture identifier")
for path, identifier, executable, name, kind, extra in (
    (companion, base, "Companion", "Pathem Transport Fixture", "APPL", {}),
    (extension, base + ".fixture", "Fixture", "Pathem Transport Probe", "XPC!", {
        "EXAppExtensionAttributes": {
            "EXExtensionPointIdentifier": "com.scarcrux.pathem.extension"
        }
    }),
):
    with (path / "Contents/Info.plist").open("wb") as output:
        plistlib.dump({
            "CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleExecutable": executable,
            "CFBundlePackageType": kind, "CFBundleVersion": "1", "CFBundleShortVersionString": "1",
            "LSMinimumSystemVersion": "15.0", **extra,
        }, output)
with sandbox.open("wb") as output:
    plistlib.dump({"com.apple.security.app-sandbox": True}, output)
PY
codesign --force --options runtime --timestamp=none --sign "$DEVELOPER_ID" \
    --entitlements "$scratch/sandbox.plist" "$extension"
codesign --force --options runtime --timestamp=none --sign "$DEVELOPER_ID" "$companion"
codesign --verify --strict --deep "$companion"
codesign -d --xml --entitlements - "$extension" 2>/dev/null |
    plutil -extract 'com\.apple\.security\.app-sandbox' raw - | grep -x true
ditto -c -k --keepParent "$companion" "$archive"
unzip -tq "$archive"
shasum -a 256 "$archive"
