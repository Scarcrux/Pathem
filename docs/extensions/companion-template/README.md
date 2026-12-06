# Pathem SwiftPM companion example

This package is a standalone macOS 15+ example with no dependency on the
Pathem repository. Copy this directory to a project under your own domain.
Build with a Swift 6.1 or later Xcode toolchain and sign with your Developer
ID Application certificate.

```sh
export COMPANION_ID=com.example.my-pathem-companion
export DEVELOPER_ID='Developer ID Application: YOUR TEAM NAME (YOURTEAMID)'
./package.sh "$PWD/Example-Companion.zip"
```

The script builds the containing app and the nested app extension, signs
the nested bundle first with App Sandbox, signs the companion, and verifies
the bundle and sandbox entitlement. It produces a local test ZIP. For
distribution, add a secure signing timestamp and notarize and staple the
companion before recreating the archive.

Open the companion app once. In Pathem, open Settings → Extensions.
Enable the extension in Manage System Extensions and approve its verified
Developer ID team back in Pathem. Select one local file and run
**Count bytes (up to 64 KiB)** in the Command Palette. The example reads
only the supplied handle, returns the count, and reports a typed error
for an empty or unsupported selection. See the
[developer guide](../README.md) for the v1 wire fields and limits.
