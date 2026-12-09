#!/bin/bash
set -euo pipefail
: "${DEVELOPER_ID:?Set a Developer ID Application signing identity}"
[[ -z "${PUBLISH:-}${INSTALL:-}" ]] || { echo "Pathem Extras packaging writes a local ZIP only." >&2; exit 64; }
archive="${1:?Provide a private output ZIP path}"
root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/pathem-extras.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swift="$(xcrun --toolchain XcodeDefault --find swift)"
companion="$scratch/Pathem Extras.app"
extension="$companion/Contents/Extensions/FileTools.appex"
mkdir -p "$companion/Contents/MacOS" "$extension/Contents/MacOS"
read -r -a archs <<<"${ARCHS:-$(uname -m)}"
companion_slices=()
extension_slices=()
for arch in "${archs[@]}"; do
    case "$arch" in arm64|x86_64) ;; *) echo "Unsupported Extras architecture: $arch" >&2; exit 2 ;; esac
    "$swift" build --package-path "$root" --build-system native --arch "$arch" --jobs "${COMMANDEM_SWIFT_JOBS:-4}" --product pathem-extras-extension
    binaries="$("$swift" build --package-path "$root" --build-system native --arch "$arch" --show-bin-path)"
    xcrun --toolchain XcodeDefault swiftc -target "$arch-apple-macos15.0" \
        "$root/extras/main.swift" -o "$scratch/Companion-$arch"
    companion_slices+=("$scratch/Companion-$arch")
    extension_slices+=("$binaries/pathem-extras-extension")
done
lipo -create "${companion_slices[@]}" -output "$companion/Contents/MacOS/Companion"
lipo -create "${extension_slices[@]}" -output "$extension/Contents/MacOS/FileTools"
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
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$archive" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$companion"
    xcrun stapler validate "$companion"
    spctl --assess --type execute -vv "$companion"
    ditto -c -k --keepParent "$companion" "$scratch/stapled.zip"
    mv "$scratch/stapled.zip" "$archive"
fi
unzip -tq "$archive"
shasum -a 256 "$archive"
