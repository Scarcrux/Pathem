# Finder parity gaps (Mission 53 task 10)

Design and acceptance criteria, written before implementation. Owner request 2026-11-16:
Claude designs and supervises, Sonnet agents implement, one unit at a time. Scope chosen by
the owner from a read-only gap audit of the same date: all of F1 to F5 below.

Most of what the task names already exists (Compress, Compress to 7-Zip, Quick Look, Make
Alias, Show Original, Show Package Contents, colour tags, sidebar Eject). These units cover
only what the audit found missing or inconsistent.

## Rules for every unit

- One unit, one or more small commits, then stop and report. Nothing lands without review.
- Red first: write the check, show it failing on the current code, then fix.
- A menu item that does not apply is hidden, not merely disabled, unless Finder itself
  shows it disabled. A command's enabled rule and its menu's hide rule must agree.
- New user-visible strings go through `L("key", "English")` with entries in all five
  non-English catalogs; `python3 scripts/l10n_lint.py` must pass.
- A new alert, sheet, panel, popover or menu is a new presentation site: update
  `test/transient_inventory.json` so `python3 test/transient_inventory.py` passes.
- Do not add confirmations or safer defaults to actions the user explicitly invoked.
  Pathem is a power-user tool (owner ruling 2026-11-15).

## F1. One empty-space menu in every view, View Options, and Eject

Evidence: right-clicking empty space in list view builds a separate reduced menu
(`FileListController.makeBackgroundMenu`: Copy Path, Copy Name, New Folder, New File, Paste,
and Empty Trash in the Trash). Icon, gallery, column and tree views show the shared menu
with View, Group By and Sort By. `BrowserViewController+BackgroundMenuUITests.swift` reads
the shared menu even in list view, so the difference is untested. "View Options…"
(`view.options`, Cmd-J) is in the View menu only. Eject (`files.ejectVolume`) is in the
Tools menu and the sidebar only, and its enabled rule (volume is not `/`) is looser than
the sidebar's `volumeIsEjectable`.

Change:
- List view's empty-space menu offers the same entries, in the same order and with the same
  state, as the other views' empty-selection menu, plus what it has today: Copy Path, Copy
  Name, New Folder, New File, Paste, Get Info (of the folder), View, Group By, Sort By,
  View Options…, and Empty Trash in the Trash. Prefer sharing the construction over a
  second hand-written list.
- "View Options…" appears in the empty-space menu of all five views.
- Eject appears in the empty-space menu when the folder shown is on an ejectable volume,
  and in the file menu when the single selected item is an ejectable volume's root. It is
  hidden otherwise. `files.ejectVolume`'s enabled rule uses the same test as the sidebar.

Acceptance:
- The background-menu harness opens the real empty-space menu of each view (for list view,
  the one `makeBackgroundMenu` returns) and asserts one shared expected list of entry ids.
  Red before the change for list view; green after for all five.
- A check that the Eject entry is absent for a folder on the boot volume and present for a
  fixture the test controls (a mounted disk image the test creates and detaches; never a
  real external disk). If creating a disk image is not possible in the harness, test the
  rule function directly and say so.
- Existing suites still pass: `PATHEM_BACKGROUND_UI_TEST`, `PATHEM_FINDER_UI_TEST`, smoke.

## F2. iCloud: Download, Remove Download, Keep Downloaded

Evidence: `files.download` exists and is in the file menu but is never hidden, so it shows
greyed out for ordinary local files. Remove Download exists as "Offload to iCloud"
(`files.offload`, File menu only). Keep Downloaded does not exist.

Change:
- File menu entries, Finder's wording: "Download Now" for items that are in iCloud and not
  local; "Remove Download" for items that are in iCloud and local. Both hidden for anything
  that is not an iCloud item. The File menu's existing item is renamed to match.
- Keep Downloaded: first establish, from Apple's documentation and the SDK headers, whether
  a public API exists to pin an iCloud Drive item so it stays local. If one exists,
  implement it with a checkmark state. If none does, do not approximate it with private API
  or `brctl`; report that, with the evidence, and leave it out.

Acceptance: a rule-level test for which of the three entries shows for each of: a plain
local file, a dataless iCloud item, a downloaded iCloud item, a mixed selection. Real
iCloud behaviour is environmental and is not claimed by this unit.

Result (F2 implemented): the rule lives in `CloudItemActions` (PathemEngine) and drives the
context menu, the File menu and both commands. Keep Downloaded is left out: the macOS SDK
exposes no client API to pin an iCloud Drive item. The only "keep downloaded" surface is
`NSFileProviderContentPolicyDownloadEagerlyAndKeepDownloaded`, a read-only
`NSFileProviderItem.contentPolicy` that a file provider extension declares for its own items;
`NSFileProviderManager` has only `evictItem` and no setter. `NSURL` ubiquitous keys
(Foundation) cover download state, sync pause and exclude-from-sync, none of which pins. No
private API, `brctl` or xattr was used.

## F3. Services in the file menus and the application menu

Investigated read-only on 2026-11-16 (SDK headers plus a throwaway experiment). Findings:

- AppKit offers Services for a context menu when the view that owns the selection answers
  `validRequestor(forSendType:returnType:)` and `writeSelection(to:types:)`, and the app has
  registered the send types with `NSApp.registerServicesMenuSendTypes(_:returnTypes:)`. In
  the experiment, with the types registered AppKit probed the view for `public.file-url`
  and `NSFilenamesPboardType` and called `writeSelection`; without registration it never
  asked for file types.
- `NSMenu.allowsContextMenuPlugIns` already defaults to true, so nothing needs setting; it
  is only a veto.
- Nothing is needed in Info.plist to consume services (`NSServices` is for providing them,
  which Pathem already does).
- Not proven: that the Services item is actually drawn. AppKit adds it outside the menu
  object the app can inspect, so in-process checks cannot see it.

Change:
- The file views that become first responder on a right click (the list and column table
  view, the icon collection view, and whatever the gallery filmstrip and tree outline use)
  implement the two requestor methods for file URLs and the legacy filenames type, returning
  themselves only when there is a selection and no return type is asked for, and deferring
  to `super` otherwise.
- One `registerServicesMenuSendTypes` call at launch, and an empty "Services" submenu in
  the application menu assigned to `NSApp.servicesMenu`.
- Services is one entry as far as Pathem's customizable context menu is concerned: it can be
  hidden like any other.

Acceptance:
- In-process: with a selection, each view returns itself for the two file types and writes
  the selected URLs to the pasteboard it is handed; with no selection, or when a return type
  is requested, it does not. `NSApp.servicesMenu` is set.
- By eye, because it cannot be asserted in-process: a composited screenshot of the open
  context menu in at least list and icon view showing a Services entry, taken through the
  Terminal capture route. If the entry does not appear, the unit is not done.
- Menus shown with `popUp(positioning:at:in:)` may not get Services; list every place the
  file menu is shown and say which path each uses.

Known costs: a right click now triggers a burst of `validRequestor` calls on the main
thread, so the selection lookup must stay cheap; a service runs outside Pathem and can
change the selected files without Pathem's undo covering it.

Result (F3 native List delivery verified): `FileServices` registers the send types and the
application menu's Services submenu; the list, column and tree table/outline views and the
icon and gallery collection views answer `validRequestor` for `public.file-url` and
`NSFilenamesPboardType` only with a selection and no return type, and write the selected URLs.
Hiding the "Services" entry in the right-click menu settings makes the views decline. Where
the file menu is shown: right clicks in the list, column, icon and gallery views go through
`NSMenu.popUpContextMenu(_:with:for:)` with the view as owner, and the tree uses the plain
`menu` property, so those are Services-eligible. The `popUp(positioning:at:in:)` menus (drop
menu, quick actions bar, organize review) are not file menus of a selection and get no Services.
In a macOS 27 VM, an installed fixture Service ran from both the List context menu and the
application's Services menu. Before the selector fix, the provider received an empty
pasteboard with two files selected. AppKit calls `writeSelectionToPasteboard:types:`
while the Swift method had exported `writeSelectionTo:types:`. After explicitly exporting
the AppKit selector, both menus delivered the two selected filenames in the file URL and
legacy filename representations. Clearing the selection showed “No Services Apply” in
the application menu. The Finder UI harness checks the selector in all five views.
On macOS 27, the Icon view also dispatched both selected fixture files to
the installed provider through the application Services menu. The fresh
receipt showed two file URL objects and two legacy filenames. After clearing
the Icon selection, the menu displayed “No Services Apply” and no new receipt
appeared. A separate native Icon context-menu dispatch produced a fresh
receipt with both file URL objects and both legacy filenames. The VNC driver
held the right button for 350 ms before release so the menu stayed open.
Columns, Tree, and Gallery also passed on macOS 27. In each view, the
right-click menu and the application Services menu independently delivered
both selected fixture files, with two file URL objects and two legacy
filenames in each fresh receipt. With selection cleared in each view,
the application menu displayed “No Services Apply” and the provider wrote
no new receipt. Shortcuts Quick Actions still need verification.

## F5. Quick Actions: what is and is not possible

Automator Quick Actions are Services (they live in `~/Library/Services`), so they arrive
with F3, under Services. Finder's own separate "Quick Actions" submenu, Finder Sync
extensions and Action extensions are hosted by Finder; no public way for another app to
list or run them was found, so they are out of scope. Whether Shortcuts marked "Use as
Quick Action" appear under Services was not verified: check it during F3 with a throwaway
shortcut and record the answer. No separate F5 implementation unit is planned.

## F4. Tags: create, rename, recolor, delete

Evidence: seven colors and a fixed list of named labels could be applied; there was no way to
apply a tag with a new name, no way to remove an arbitrary tag, and no way to rename, recolor
or delete one.

Change:
- Apply a free-form named tag with a color to the selection ("New Tag…" in the Tags submenu,
  the File > Label menu and the command palette as `tags.new`). The tag is also kept in the
  tag list so it is offered next time. Names are trimmed and refused when empty or when they
  contain a line break (the xattr encoding is `Name\nColorIndex`).
- Remove any tag from the selection: the Tags submenu has "Remove Tag", filled each time it
  opens with the distinct tags carried by the selection (a disabled "No Tags" when none).
- An editable tag list (`Preferences.tagList`, name + color) replaces the fixed starter list in
  the menus, with an editor in Settings > Labels: Add, Edit (rename / recolor), Remove.
- Rename, recolor and delete also rewrite the files that already carry the tag, found through
  Spotlight (`SpotlightTagIndex`: `mdutil -s /` then `mdfind`). When the index is off or does
  not answer, nothing on disk is touched and the alert says so ("files that already carry the
  tag were not changed"; the list itself is still updated). A completed run says how many files
  Spotlight found and that files it has not indexed are not included. Per-file write failures
  are counted and reported, never folded into the updated count.

Evidence for the change: `Tests/PathemEngineTests/TagEditingTests.swift` (17 tests, real
extended attributes on temp files, an injected index). Red first: with the tests present and
no implementation the target fails to compile (no `TagName`, `TagIndex`, `TagRewriter`);
green after. The unavailable-index control leaves the file's tags byte-for-byte unchanged and
`isComplete` false, and a file the index returns that no longer exists lands in `failed`, not
`updated`.

Verified on screen in the macOS 27 dev VM (docs/TAGS_UI_VERIFICATION.md): New Tag, Remove Tag,
the Settings > Labels editor, the unavailable-index path and the real Spotlight rename, recolor
and delete, with disk truth read through a separate `xattr` process and two planted-bug controls
that go red. That run convicted and fixed one defect: the Tags and File > Label menus did not
show a tag created after launch. Not covered: keyboard use of the sheets, VoiceOver, non-English
and dark renders, huge selections.

### Surface audit (task 10)

`scripts/check_context_surfaces.py` checks that Compress, Compress to 7-Zip, Quick Look,
Make Alias, Show Original, Show Package Contents, Download Now and Remove Download are in the
right-click entries, the command registry and the application menus, that the selection-only
ones are hidden in the empty-space menu, and that Services is a right-click entry. Its
`--self-test` removes one item from each surface of a copy of the real sources and requires
red each time. The real tree passes. Quick Actions: Automator Quick Actions arrive under
Services (F3/F5); Finder's own Quick Actions submenu is not available to other apps.

## Focused Eject fixture

Use a disposable disk image in the VM only. Attach it at a unique temporary
mount with an owned marker. Put a different marker in a sibling directory
whose name begins with the mount name.

The boot-volume menu must hide Eject. The owned mounted folder's menu must
show it, and its action must unmount exactly that volume. The other pane must
stay in the sibling directory. A sibling pane that navigates away despite
remaining on the boot volume is the failure criterion for path ownership.

The first signed macOS 27.2.1 baseline passed 6/8. The real menu hid Eject on
the boot volume, showed it in the owned image, and dispatched it through the
pane responder. The sibling pane navigated away, and the image was still
mounted when the eight-second wait ended. The runner detached its own image
during cleanup. The candidate change uses a complete path component for
pane ownership. The follow-up test also captures the native eject error
when the image remains mounted.

The signed follow-up passed 8/8 at the same mount shape and wait limit.
The menu ejected the fixture and the prefix-named sibling pane retained
its location and marker. The original unmount timeout did not recur, so
its cause remains unverified. No physical disk was used.

## iCloud Desktop and Documents migration folders

Opening a matching folder directly inside iCloud Drive displays a status hint.
The context menu offers Combine into Desktop or Documents when the corresponding
sibling directory exists. The name is a hint about the folder's possible origin.
Combine requires confirmation, moves immediate children using the coordinated
transfer path, and leaves the source directory and conflicting names in place.
The fixture tests cover both folder names, lookalikes, symlinks, and an actual
move with a name collision. Live iCloud and native menu delivery await validation.

## Shortcuts Quick Actions

Apple's Shortcuts command-line documentation limits folder filtering to custom
folders. The generated Finder Quick Actions collection is unavailable through
that filter. The existing shortcut picker lists installed shortcuts generally.
Native Finder Quick Actions parity still needs a supported discovery route or
a verified Services-based workflow for an actual configured shortcut.
