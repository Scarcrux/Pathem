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
