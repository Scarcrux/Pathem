# Signed ExtensionKit transport acceptance

The Step 0 fixture proved process launch and a denied protected-file open. This run must prove the production point, host manager, and selected-file handle transport using a Developer ID signed Pathem and a separate signed, sandboxed companion in the Pathem VM. A Swift unit test or an ad hoc signed process cannot substitute for the signed round trip.

| Check | Pass condition | Failing or inconclusive evidence |
| --- | --- | --- |
| Management | Pathem Settings opens the system extension browser. The owner can see and enable the companion, and Pathem reports the enabled identity and a successful handshake. | Missing entry, a timeout, or no handshake. |
| Signed transport | The production command reaches the exact enabled companion over ExtensionKit. The reply matches the request ID and confirms a distinct extension PID and the exact bytes of a synthetic selected file. | A wrong reply, missing process receipt, or corrupted bytes. |
| Must-fail control | Repeating the probe with no selection returns the extension's explicit missing-input failure. No file data is returned. | A success reply, a missing reply, or any file data. |
| Protected path | With Full Disk Access granted to the host only, the host opens the disposable synthetic protected fixture. The extension reports a delivered open denied with EPERM or EACCES, even though it can read the selected file handle on the same call. | A successful extension open fails isolation. Missing fixture, denied host open, or missing reply invalidates the control. |

Use a disposable VM user and synthetic files. Record only fixture identity, the expected or observed status, and the challenge or digest. Capture the targeted Settings window in the VM, and preserve the refusal receipt and process logs before cleanup.

## Test bundles and probe

Use the test companion from `test/extensionkit-transport/package.sh` and the
signed debug host from `scripts/package.sh --extensionkit-test`. Both builds
require a Developer ID Application identity. The host output is
`.build/extensionkit-test/Pathem.app`. These are private VM artifacts.

In the disposable VM, open the companion once to register its extension,
then launch the signed Pathem app with `PATHEM_ENABLE_EXTENSIONS=1`.
Open Settings > Extensions > Manage System Extensions. The system browser owns approval and disablement.
After approval and the host-only Full Disk Access grant, make a private
configuration directory beneath the system temporary directory and write
`printf 'Pathem ExtensionKit transport fixture\n'` to
`extensionkit-selected.txt` inside it. The probe creates the protected
synthetic fixture at the same location as Step 0 if it is missing, then removes
only what it created.

Dismiss the browser with Done and quit the Settings instance.
Launch the exact signed host with Launch Services and pass
`PATHEM_ENABLE_EXTENSIONS=1`,
`PATHEM_CONFIG_DIR=<temporary-directory>` and
`PATHEM_EXTENSIONKIT_TRANSPORT_TEST=1` with `open --env`. Capture stdout
and stderr. The automated probe uses the same transport dispatcher as the
command registry. It performs the hello, refuses the empty selection, sends a
read-only file handle, verifies the distinct process and fixed fixture match,
and checks the refused protected open on the same call.
