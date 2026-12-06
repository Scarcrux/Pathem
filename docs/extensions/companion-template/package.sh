#!/bin/bash
set -euo pipefail
: "${DEVELOPER_ID:?Set a Developer ID Application signing identity}"
archive="${1:?Provide a private output ZIP path}"
root="$(cd "$(dirname "$0")" && pwd)"
: "${COMPANION_ID:?Set a reverse-DNS bundle identifier under your own domain}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/pathem-transport.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swift="$(xcrun --toolchain XcodeDefault --find swift)"
for product in Companion ExampleExtension; do
    "$swift" build --package-path "$root" --jobs "${SWIFT_BUILD_JOBS:-2}" --product "$product"
done
binaries="$("$swift" build --package-path "$root" --show-bin-path)"
companion="$scratch/Pathem Example Companion.app"
extension="$companion/Contents/Extensions/ExampleExtension.appex"
mkdir -p "$companion/Contents/MacOS" "$extension/Contents/MacOS"
cp "$binaries/Companion" "$companion/Contents/MacOS/Companion"
cp "$binaries/ExampleExtension" "$extension/Contents/MacOS/ExampleExtension"
python3 - "$companion" "$extension" "$scratch/sandbox.plist" "$COMPANION_ID" <<'PY'
import pathlib
import plistlib
import re
import sys

companion, extension, sandbox = map(pathlib.Path, sys.argv[1:4])
base = sys.argv[4]
if not re.fullmatch(r"[A-Za-z0-9-]+(?:[.][A-Za-z0-9-]+)+", base):
    raise SystemExit("COMPANION_ID must be a reverse-DNS identifier")
for path, identifier, executable, name, kind, extra in (
    (companion, base, "Companion", "Pathem Example Companion", "APPL", {}),
    (extension, base + ".example", "ExampleExtension", "Pathem Example Extension", "XPC!", {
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
