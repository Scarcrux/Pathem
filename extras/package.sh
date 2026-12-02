#!/bin/bash
set -euo pipefail
: "${DEVELOPER_ID:?Set a Developer ID Application signing identity}"
[[ -z "${PUBLISH:-}${INSTALL:-}" ]] || { echo "Pathem Extras packaging writes a local ZIP only." >&2; exit 64; }
archive="${1:?Provide a private output ZIP path}"
root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/pathem-extras.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swift="$(xcrun --toolchain XcodeDefault --find swift)"
"$swift" build --package-path "$root" --build-system native --jobs 4 --product pathem-extras-extension
binaries="$("$swift" build --package-path "$root" --build-system native --show-bin-path)"
companion="$scratch/Pathem Extras.app"
extension="$companion/Contents/Extensions/FileTools.appex"
mkdir -p "$companion/Contents/MacOS" "$extension/Contents/MacOS"
xcrun --toolchain XcodeDefault swiftc -target "$(uname -m)-apple-macos15.0" \
    "$root/extras/main.swift" \
    -o "$companion/Contents/MacOS/Companion"
cp "$binaries/pathem-extras-extension" "$extension/Contents/MacOS/FileTools"
python3 - "$companion" "$extension" "$scratch/sandbox.plist" <<'PY'
import pathlib
import plistlib
import sys

companion, extension, sandbox = map(pathlib.Path, sys.argv[1:])
base = "com.scarcrux.pathem.extras"
for path, identifier, executable, name, kind, extra in (
    (companion, base, "Companion", "Pathem Extras", "APPL", {}),
    (extension, base + ".file-tools", "FileTools", "Pathem File Tools", "XPC!", {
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
codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" \
    --entitlements "$scratch/sandbox.plist" "$extension"
codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$companion"
codesign --verify --strict --deep "$companion"
codesign -d --xml --entitlements - "$extension" 2>/dev/null |
    plutil -extract 'com\.apple\.security\.app-sandbox' raw - | grep -x true
ditto -c -k --keepParent "$companion" "$archive"
unzip -tq "$archive"
shasum -a 256 "$archive"
