# Signed ExtensionKit transport acceptance

The Step 0 fixture proved process launch and a denied protected-file open. This run must prove the production point, host manager, and selected-file handle transport using a Developer ID signed Pathem and a separate signed, sandboxed companion in the Pathem VM. A Swift unit test or an ad hoc signed process cannot substitute for the signed round trip.

| Check | Pass condition | Failing or inconclusive evidence |
| --- | --- | --- |
| Management | Pathem Settings opens the system extension browser. The owner can see and enable the companion, and Pathem reports the enabled identity and a successful handshake. | Missing entry, a timeout, or no handshake. |
| Signed transport | The production command reaches the exact enabled companion over ExtensionKit. The reply matches the request ID and confirms a distinct extension PID and the exact bytes of a synthetic selected file. | A wrong reply, missing process receipt, or corrupted bytes. |
| Must-fail control | Repeating the probe with no selection returns the extension's explicit missing-input failure. No file data is returned. | A success reply, a missing reply, or any file data. |
| Protected path | With Full Disk Access granted to the host only, the host opens the disposable synthetic protected fixture. The extension reports a delivered open denied with EPERM or EACCES, even though it can read the selected file handle on the same call. | A successful extension open fails isolation. Missing fixture, denied host open, or missing reply invalidates the control. |

Use a disposable VM user and synthetic files. Record only fixture identity, the expected or observed status, and the challenge or digest. Capture the targeted Settings window in the VM, and preserve the refusal receipt and process logs before cleanup.
