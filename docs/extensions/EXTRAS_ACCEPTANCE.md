# Pathem Extras VM acceptance

Run on the scheduled macOS 27 Pathem VM. Use a clean configuration and owned
fixtures. Keep the signed host and companion in the VM for the approval step.
Open the companion once, then start the signed host with
`PATHEM_ENABLE_EXTENSIONS=1`. The owner enables **Pathem File Tools** from
**Settings → Extensions → Manage System Extensions**. Extras needs no Full
Disk Access grant.

| Surface | Pass condition | Planted defect |
| --- | --- | --- |
| List | Enable SHA-256 and Image Dimensions from the List header. Known fixtures show their expected values, and an unsupported row shows a dash. One request per handler per batch of up to 128 files. Clicking the contributed header leaves established listing order intact. Switching folders drops old values. | Swap result indices in the host. The unavailable row must stay unavailable and two known values must stay with their own file. |
| Context menu | A local file selection exposes the three approved Extras commands in the native file context menu. Markdown produces links for the clicked pane's selection. Empty and remote selections expose no Extras commands. | Remove the file placement declarations from the companion hello. The menu check must fail when the items disappear. |
| Command palette | All three commands appear after a successful handshake. Invoking Markdown copies the expected link, and disabling the extension removes all three entries. | Skip command registration after hello. The command palette check must fail independently of the context menu. |
| Signing | A Developer ID companion with the expected team and identifier is accepted. | The same identifier from an ad hoc signed companion is rejected before a file handle is sent. |

Use an image of known dimensions, a different file of known SHA-256, and a
directory, symlink, or unsupported input. A dash indicates that no value is
available yet or the file cannot supply one. File Tools columns inspect regular
local files in the displayed folder only while a column is enabled. Files over
16 MiB and dataless placeholders are skipped. The columns are display-only and
do not sort.

## Scripted surface sample

In the already approved guest, launch the signed DEBUG app with a scratch
`PATHEM_CONFIG_DIR`, `PATHEM_NO_ACTIVATE=1`,
`PATHEM_EXTENSIONKIT_TRANSPORT_TEST=filetools`,
`PATHEM_FILETOOLS_SURFACES=1`, and `PATHEM_FILETOOLS_FIXTURES` pointing to
an owned directory with `sha256.txt` (exactly `abc`), `dimensions-3x2.png`,
and `unavailable-link` (a symlink).

The sample exercises List header menu actions and real cell rendering,
context-menu population and omission, and installation and removal in the
registry the command palette reads. It calls Markdown through the signed
transport. Palette selection, clipboard delivery from either surface,
XPC request counts, and the planted index swap remain separate checks.
On a fresh guest, registration of the companion alone yielded no enabled
identity. Approval in System Settings is still required there.

## Fresh guest approval and clipboard receipt

On macOS 27.2.1, Pathem's Use extensions checkbox started on. The FileTools
toggle in Manage System Extensions started off. Turning it on through Tart's
headless VNC session enabled signed discovery and hello without an environment
override. The approval was done through the system picker without granting
Accessibility or using the host clipboard.

On that guest, Copy as Markdown Links copied the exact link for the selected
fixture from the native List context menu. Running the same command in the
command palette replaced a separate clipboard sentinel with the same link.

## Image Dimensions and extension toggle

The native File Tools menu returned the correct dimension for the 3 × 2 PNG
but initially displayed the raw JSON array. The host now formats the single
value directly and pairs names with values for mixed selections. The signed
DEBUG probe exercised both text forms using the known 3 × 2 companion result
and an unavailable row.

In the native guest UI, turning off Use extensions removed all three File
Tools commands from the palette and file context menu. Turning it back on
restored the palette entries without a restart. Open in Editor on an owned
text file displayed “No editors found” in the guest without an installed
supported editor. Successful file delivery still needs a receiver check.

## Open in Editor handoff

The signed host and SwiftPM-built, Developer ID-signed companion ran without
an Xcode project. A guest-only Launch Services receiver registered under a
supported editor identifier received the exact selected filename and bytes
from the native Open in Editor menu item. A different selected file produced
the receiver's negative result through the same path. The receiver was
unregistered after the run. This verifies macOS document delivery to an
editor identifier. A branded editor application was outside this check.

The signed wrong-peer control used a different extension identifier. It did
not exercise a companion with the same identifier and an ad hoc signature.
