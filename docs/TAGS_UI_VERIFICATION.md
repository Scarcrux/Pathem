# F4 Tags UI verification (Mission 53.10 follow-up)

Preregistration, written before the harness ran. Venue: the macOS 27 VM `pathem-tahoe27-dev`
(1920x1200), activating mode, never the host. The harness is `PATHEM_TAGS_UI_TEST=1`
(`BrowserViewController+TagsUITests.swift`, DEBUG only), driven by `scripts/vm_gui_run.sh tags`.

Trigger: the F4 unit was verified only by engine tests; the menus, sheets and Settings editor
were built but never exercised on screen (docs/FINDER_PARITY.md, "Not proven").

## Oracle

Disk truth is read by a separate process, not by `FileTags`: `xattr -px
com.apple.metadata:_kMDItemUserTags <file>`, hex decoded and converted with `plutil`. A tag
check passes only on that output. The oracle must discriminate: an untagged control file must
read as "no tags", and a deliberately wrong expectation must read as a mismatch.

## Criteria (each gets PASS / FAIL / SKIP with evidence)

- A1 `tags.new` through the real command registry opens a sheet with an editable name field
  and a color popup of eight entries (seven colors plus No Color).
- A2 Name "Quarterly Review", color Purple, OK: both selected files read
  `["Quarterly Review\n3"]` through the oracle; the unselected control file reads no tags.
- A3 The name is in `prefs.tagList`, and the scratch `prefs.json` on disk contains it.
- A4 The real right-click menu for the selection, after its delegate update, shows the tag in
  Tags with a checked state (.on, both files carry it), a "New Tag…" item and a "Remove Tag"
  submenu.
- A5 A whitespace-only name writes nothing (control file unchanged) and shows the invalid-name
  message.
- B1 With a second tag "Home" (blue) on one file, the "Remove Tag" submenu for the two-file
  selection lists exactly the union (Quarterly Review, Home); for the untagged file it is one
  disabled "No Tags" item.
- B2 Choosing Quarterly Review removes it from both files and keeps Home, by the oracle.
- C1 Settings > Labels shows the tag list editor with one row per `prefs.tagList` entry.
- C2 Add (Projects, Orange) adds the row, calls the settings change handler and is in the
  saved prefs.
- C3 Edit renames and recolors (Projects 2026, Green); the row shows both and the list has no
  "Projects".
- C4 Remove deletes the row.
- D1 With the index unavailable (injected), rename, recolor and delete leave files carrying
  the tag byte-identical (oracle) and the alert says the files "were not changed" while
  reporting that the list was updated.
- E1 Real Spotlight, only if `mdfind` returns the tagged fixture within 90 s in the guest:
  rename, recolor and delete rewrite the file on disk (oracle) and the alert counts it.
  Otherwise SKIP with the reason; never PASS.
- R1 In-process renders of the Tags menu contents, the New Tag sheet, the Settings pane and
  the report alert are written for review.

## Planted-bug controls (the design must be able to go red)

- P1 `PATHEM_TAGS_UI_INJECT=remove-noop` makes `PaneController.removeTag` do nothing. The run
  must FAIL B2 and no check other than B2 (and checks that depend on it) may fail.
- P2 `PATHEM_TAGS_UI_INJECT=apply-nocolor` makes `applyTag` drop the color. The run must FAIL
  A2 (oracle reads `"Quarterly Review"` without color) and not A1.
- P3 Oracle self-check inside every run: the untagged control file reads empty, and a wrong
  expectation compares unequal.

The design is broken if either injected run is green, if a clean run fails for a reason that
is not a product defect, or if the treatment was not delivered (no sheet seen, no menu items).

## Fix policy

Only defects convicted by a red check are fixed, red first, in a separate commit with the
check named.

## Criteria added after the first run

Recorded as deviations, not hidden: A6 (File > Label lists the tag), B2-dispatch-chain-has-target
(the menu action reaches a responder), E1-index-caught-up-after-rename, and the rule that the
real-Spotlight leg runs only in the clean run. They were added because the first runs showed
these were unobserved, not to make a result pass.

## Runs and what each convicted (all in the dev VM, activating mode)

| Run | Result | Finding |
|---|---|---|
| 1 | harness could not start | demo tabs are delivered asynchronously; the harness now waits for them (harness fault, not product) |
| 2 | clean: A4, B2, E1 red | **A4 convicted a product defect**: the right-click Tags menu is built once, so a tag created with New Tag, or edited in Settings, did not appear until relaunch. A6 added and also red: File > Label had the same staleness |
| 3 | A4 and A6 green after the fix | B2 still red: `NSApp.sendAction(to: nil)` found no target for ANY menu action (the existing Label and palette actions too) because the window was not key in the VM harness. Harness fault: the check now walks the responder chain from the list view |
| 4 | B2 green; controls exact; E1 red | Spotlight returned stale fixtures from earlier aborted runs (they also named files `c.txt`), so rename "updated 0". Harness fault: leftovers are removed, the oracle compares full paths, and the run waits for four consistent answers |
| 5 | clean PASS, both planted-bug runs red exactly on their target | see below |

Product defect fixed (red first: the red result is run 2 above; the fix and the green result
are runs 3 and 5): the Tags submenu refreshes its tag items each time it opens
(`FileContextMenuController.menuNeedsUpdate`), and File > Label does the same through
`LabelMenuRefresher`.

## Final result

Clean run: every check PASS, including real Spotlight rename, recolor and delete in the guest
(the guest indexes the home folder; `mdfind` returned the fixture in four consecutive answers).
Planted-bug controls: `remove-noop` fails only B2-removed-from-both-keeps-home;
`apply-nocolor` fails only A2-both-files-carry-name-and-purple. The oracle self-checks pass.

Renders for review are in the handoff folder (`tags-ui`): the New Tag sheet, the Add tag sheet,
the Settings > Labels pane, the report alerts, and the contents of the Tags and Remove Tag menus.
Caveats on the renders: the menu images are drawn from the real NSMenu items (AppKit's own menu
window cannot be captured in-process), and the selected Labels row in the Settings sidebar
renders black in `cacheDisplay` (a capture artifact of the selection highlight).

Not covered: keyboard operation of the sheets, VoiceOver, light/dark and non-English renders of
these sheets, and a very large selection. The real-Spotlight leg depends on the guest index; on
a Mac with indexing off the same operations take the unavailable path (D1).
