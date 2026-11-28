# ExtensionKit Step 0 acceptance criteria

Can the macOS 15 system discover, enable, and launch a sandboxed app extension from a separate Developer ID companion app, for an unsandboxed SwiftPM host packaged like Pathem outside the App Store?

## Test setup

Use a disposable macOS 15 VM with SIP enabled. Use a dedicated SwiftPM host, a separately packaged companion app, and one sandboxed extension. The host and companion use distinct bundle IDs. Verify their Developer ID signatures and the extension's sandbox entitlement before testing. Use a randomly generated challenge for the round trip and report process IDs, status, and errno only. Use a synthetic fixture under a Full Disk Access-protected location in the disposable VM. Test access by opening and closing the fixture without reading or printing its contents.

## Required outcomes

| Criterion | Passing evidence | Failing or inconclusive evidence |
| --- | --- | --- |
| Discovery and enablement | The extension is absent from the host's enabled list before owner enablement, appears after enablement, and has the companion's exact extension ID. | The owner cannot enable a correctly declared and registered extension, or the host cannot discover it after enablement. A missing owner action or invalid bundle leaves the result inconclusive. |
| ExtensionKit launch and call | The host calls a fixed ping through ExtensionKit and receives the same challenge from a distinct extension process. | An enabled and discovered extension cannot be launched or called via ExtensionKit. A missing reply alone provides no isolation evidence. |
| Protected-file controls | The owner grants only the host Full Disk Access. The host opens the synthetic fixture successfully, and the sandboxed extension reports a delivered open with a permission error (EPERM or EACCES) for the same path. | A successful extension open fails the isolation criterion. A denied host read, missing file, timeout, or missing extension reply invalidates the control. |
| Ordinary-access control | The extension opens its own sandbox-local temporary fixture successfully on the same connection before the protected probe. | A failed ordinary open leaves the protected denial inconclusive. |

Stop after reporting each result. Record the exact OS, signing and package construction, whether SwiftPM plus public tools sufficed, and any missing evidence before expanding the design.

## Run the isolated fixture

The fixture lives in `test/extensionkit-spike`. Run its `package.sh` under the build slot with a Developer ID Application identity and a private output ZIP path. It uses a SwiftPM package targeting macOS 15 and assembles both bundles with public tools. The host carries a legacy extension-point plist in `Contents/Extensions` and the companion carries the sandboxed `.appex` in its own `Contents/Extensions`. The runtime uses the macOS 15 discovery and NSXPC APIs. No shipping target links the test package.

For the packaged test, use a disposable VM account and these steps.

1. Extract the archive, place both apps in the VM's Applications folder, and open the companion once to register it. Record macOS, SIP, the host and companion signatures, and the sandbox entitlement on the nested extension.
2. Create exactly one synthetic file named `PathemExtensionSpike.fixture` inside the VM test account's `~/Library/Mail`, using an already-authorized VM setup context. Keep its contents synthetic. Before granting the host Full Disk Access, run the host with `--host-control` through Launch Services and check for EPERM or EACCES. A missing fixture or a launch context that already grants access invalidates this control.
3. Run the host with `--list` and record the enabled bundle IDs. Open the host normally to show the system extension browser, and have the owner enable Pathem Spike Fixture. Close that host window before the next launch. Run `--list` again and record the ID.
4. Grant Full Disk Access to the spike host only. Run it through Launch Services again with `--probe`. Its output must contain a successful host open, the enabled extension ID, the round-trip and process IDs, successful sandbox-local open, a protected permission errno, and `RESULT: PASS`. Record each assertion separately.

For the noninteractive modes, use `open -n -W --stdout <scratch-log> --stderr <scratch-error-log> -a <exact-host-app-path> --args <mode>`. The child exits or hits its 25-second watchdog. Read its receipts because the Launch Services command's exit status does not establish the probe verdict.

Packaging reference for the macOS 15 layout: [TextTransformer sample](https://github.com/insidegui/TextTransformer). See also [Apple's discovery documentation](https://developer.apple.com/documentation/extensionfoundation/discovering-app-extensions-from-your-app).

## VM run 1 and follow-up

On macOS 15.7.7 with SIP enabled, the Developer ID signatures, extension sandbox entitlement, Launch Services extension point and binding, and the pre-grant host permission denial all checked out. The system browser was blank. The discovery iterator emitted no snapshot before its deadline, even after a diagnostic PluginKit election. The protected probe was never delivered. Discovery is unresolved and there is no isolation verdict.

Build 2 keeps the point and binding metadata. Run `--list-headless` and `--list` serially against the same installed bundle and enablement state. The first uses the original headless lifecycle. The second starts discovery after AppKit finishes launching on a running application loop. Capture the flushed `START`, `APPKIT`, `DISCOVERY`, `ENABLED`, and `TIMEOUT` lines. A timeout is distinct from an empty snapshot. The management window also has a fixed initial size and reports ExtensionFoundation availability counts. If only the AppKit mode works, the lifecycle is implicated. If both time out after subscribing, preserve the evidence and investigate the registered point or binding separately.

Run 2 reached AppKit discovery but emitted no snapshot before the deadline. The management browser reported one unapproved extension even while PluginKit marked it elected. The headless mode stopped at the permission control before subscribing, so that comparison was inconclusive. Build 3 skips the protected open in both list modes and adds `--availability`, which reports one headless ExtensionFoundation snapshot and exits. A timeout still means no snapshot was delivered.

## VM run 4 and 5 (2026-11-28)

Run 4 (build 3) discovered the extension but the call failed with "Couldn't communicate with a helper application", and the system log showed the extension process exiting with status 0 after about 250 ms. The first guess, a missing `@main`, was refuted by the binary: the appex already called the default `AppExtension.main()` from `main`.

Evidence for the real mechanism came from receipts added to the extension (a file in its sandbox container temp directory plus an `os_log` subsystem):

- With the Swift `@main` entry, `AppExtension.main()` returned after about 2 ms and the process exited cleanly. No listener ever accepted the host.
- Parking the process on the main queue after `main()` returned kept it alive but the host still hung, so the listener is not created by that call at all.
- Linking the extension with the `_EXExtensionMain` entry (`-Xlinker -e -Xlinker _EXExtensionMain`, as an Xcode-built extension does) produced `INIT`, `ACCEPT`, `REQUEST` and `REPLY` receipts, and the host received the challenge.

Fix: the `SpikeExtension` target in `Package.swift` sets that entry point. SwiftPM plus public tools still sufficed, with one `unsafeFlags` linker setting.

Build 4 result on macOS 15.7.7 with SIP enabled, run twice with the same outcome. The owner's approval and the host Full Disk Access grant survived replacing both apps, because the bundle IDs and signing identity were unchanged.

| Criterion | Result |
| --- | --- |
| Host opens the fixture | Pass, errno 0 |
| Extension listed with the exact ID after enablement | Pass |
| Round trip, same challenge, distinct extension process | Pass |
| Sandbox-local open before the protected probe | Pass, errno 0 |
| Protected open in the extension | Pass, errno 1 (EPERM) |
| `RESULT: PASS` line | Pass |

The pre-grant `--host-control` run was not repeated, since the Full Disk Access grant was already in place. The receipts and logs are kept locally.
