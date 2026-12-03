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
