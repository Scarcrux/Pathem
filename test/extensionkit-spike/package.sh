#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
out="$(mktemp -d "${TMPDIR:-/tmp}/pathem-extensionkit.XXXXXXXX")"
trap 'rm -rf "$out"' EXIT
: "${DEVELOPER_ID:?Set DEVELOPER_ID to the Developer ID Application identity}"
archive="${1:?Provide a private output ZIP path}"
scratch="$root/../../.build/extensionkit-spike"
xcrun --toolchain XcodeDefault swift build --package-path "$root" --scratch-path "$scratch" --jobs 4
binary_dir="$(xcrun --toolchain XcodeDefault swift build --package-path "$root" --scratch-path "$scratch" --show-bin-path)"
python3 - "$out" "$binary_dir" <<'PY'
import pathlib
import plistlib
import shutil
import sys

out, binaries = map(pathlib.Path, sys.argv[1:])
prefix = "com.scarcrux.pathem.extensionkit-spike"
point = prefix + ".probe"
companion_id = prefix + "-companion"

def plist(path, data):
    with path.open("wb") as file:
        plistlib.dump(data, file)

def bundle(path, identifier, executable, name, kind, **extra):
    macos = path / "Contents/MacOS"
    macos.mkdir(parents=True)
    shutil.copy2(binaries / executable, macos / executable)
    plist(path / "Contents/Info.plist", {
        "CFBundleIdentifier": identifier, "CFBundleExecutable": executable,
        "CFBundleName": name, "CFBundlePackageType": kind,
        "CFBundleShortVersionString": "1.0", "CFBundleVersion": "4",
        "LSMinimumSystemVersion": "15.0", **extra,
    })

host = out / "Pathem ExtensionKit Spike.app"
companion = out / "Pathem Spike Companion.app"
extension = companion / "Contents/Extensions/Fixture.appex"
bundle(host, prefix, "SpikeHost", "Pathem ExtensionKit Spike", "APPL",
       NSPrincipalClass="NSApplication")
bundle(companion, companion_id, "SpikeCompanion", "Pathem Spike Companion", "APPL")
bundle(extension, companion_id + ".fixture", "SpikeExtension", "Pathem Spike Fixture", "XPC!",
       EXAppExtensionAttributes={"EXExtensionPointIdentifier": point})
extensions = host / "Contents/Extensions"
extensions.mkdir()
plist(extensions / (point + ".appextensionpoint"), {point: {"EXPresentsUserInterface": False}})
plist(out / "sandbox.plist", {"com.apple.security.app-sandbox": True})
PY

host="$out/Pathem ExtensionKit Spike.app"
companion="$out/Pathem Spike Companion.app"
extension="$companion/Contents/Extensions/Fixture.appex"
sign() { codesign --force --options runtime --timestamp=none --sign "$DEVELOPER_ID" "$@"; }
sign --entitlements "$out/sandbox.plist" "$extension"
sign "$companion"
sign "$host"
codesign --verify --strict --deep "$companion"
codesign --verify --strict "$host"
codesign -d --xml --entitlements - "$extension" 2>/dev/null |
    plutil -extract 'com\.apple\.security\.app-sandbox' raw - | grep -x true
rm "$out/sandbox.plist"
ditto -c -k "$out" "$archive"
unzip -tq "$archive"
shasum -a 256 "$archive"
