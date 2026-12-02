# Pathem extension developer guide

Pathem's private ExtensionKit integration uses the non-UI extension point
`com.scarcrux.pathem.extension`. Use a Developer ID-signed Pathem app on
macOS 15 or later and launch it with the private opt-in:

```sh
open -n -a "/Applications/Pathem.app" --env PATHEM_ENABLE_EXTENSIONS=1
```

Quit any current Pathem instance first. Open the containing app once to register
its extension, then choose **Settings → Extensions → Manage System Extensions**
in Pathem. Enable the extension in the system browser. The Settings section
shows the registered extension's connection or refusal status.

## Build a sandboxed app extension

Use [Pathem Extras](../../Sources/pathem-extras-extension/Extras.swift) as
the Swift reference and [its packaging script](../../extras/package.sh) as
the bundle template. Give the companion and its extension distinct bundle
identifiers under a domain you control. Build and package the companion
separately from Pathem. The bundle structure is:

```text
Companion.app/Contents/
  Info.plist
  MacOS/Companion
  Extensions/FileTools.appex/Contents/
    Info.plist
    MacOS/FileTools
```

The nested bundle uses package type `XPC!` and declares
`EXAppExtensionAttributes.EXExtensionPointIdentifier` equal to
`com.scarcrux.pathem.extension`. The Swift target links with
`-Xlinker -e -Xlinker _EXExtensionMain`. Conform to
`AppExtension` and return an `AppExtensionConfiguration` that installs
`ExtensionKitHost.makeInterface()` and your `ExtensionKitService` object on
the accepted XPC connection before resuming it.

Sign the extension first with Hardened Runtime, a secure timestamp, and
`com.apple.security.app-sandbox = true`. Then sign the containing app and
verify it with `codesign --verify --deep --strict`. For an external
distribution, submit the signed ZIP using `xcrun notarytool submit --wait`,
staple the ticket to the app, and recreate the ZIP from the stapled bundle.
The Extras script produces a local signed ZIP for testing.

## Protocol v1

Use [ExtensionKitProtocol.swift](../../Sources/PathemEngine/ExtensionKitProtocol.swift)
for the Swift definitions. The single method
`exchange(_:files:reply:)` takes a JSON-encoded `Request` and an ordered
array of read-only file handles. Build a `Reply` with the request UUID and
return it through the callback. Report unsupported input using the typed
failure result.

- **Hello** has no files. Return declarative contributions with stable IDs
  and handler names. Pathem registers commands from this reply.
- **Command** receives the selected local regular files and the arguments for
  the specific operation. Generic commands display their JSON results.
- **Column** returns one value per requested file, in request order. Use
  `null` when a value is unavailable. The protocol also represents menu
  placements and keybindings. Host registration of these declarations
  requires a separate consumer.

Each envelope is limited to one MiB and 32 nested containers. Each command or
column request can carry at most 128 files. The host validates version, reply
UUID, and operation shape, then closes the connection after the reply or
deadline. Return promptly and only read the handles the host supplied. Pathem
rejects symlinks and nonregular files at the handle boundary.

The companion has its own process and sandbox. The signed macOS 27.2.1
[transport probe](EXTENSIONKIT_TRANSPORT_ACCEPTANCE.md) confirmed that the
extension read its selected file handle and was denied direct access to a
protected fixture that the host could open. The macOS 15 production acceptance
run remains open.

## Troubleshooting

- **Extensions Settings is missing.** Launch the packaged host with the
  opt-in and verify that an earlier host instance has quit.
- **The companion is absent.** Open it once, confirm the nested extension's
  point identifier, and verify both signatures. Check the system approval
  browser even if PlugInKit reports an election.
- **The companion is listed but cannot connect.** Inspect its Settings status.
  Check that the entrypoint starts the ExtensionKit service, the connection
  exports the matching interface, and the hello reply uses version 1 and the
  request's UUID.
- **Input is rejected.** Check that the selection contains regular local
  files, the batch is within the 128-item limit, and column outputs match the
  file count.
