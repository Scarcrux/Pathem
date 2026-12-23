# Pathem end-to-end (blackbox) tests

The debug suite launches the **built product** as a separate process and drives its dedicated
automation entry points. It catches launch crashes, packaging gaps, layout collapses, daemon
protocol failures, real-file regressions, and on-screen interaction bugs. The packaged suite is
different by design: release builds contain no debug hooks, so it checks the bundle/signature and
launches the release binary externally, using read-only Core Graphics metadata for a mandatory
visible-window assertion that does not require Accessibility permission.

## Run

```bash
make e2e              # fast: against the debug `swift build` binary
make e2e-app          # against the signed .app from scripts/package.sh
# or directly:
test/e2e/run.sh
test/e2e/run.sh --packaged
```

`run.sh` exits non-zero if any scenario fails; SKIP (e.g. AI unavailable on this Mac)
does not fail the suite.

## Activity mutation checks in a VM

Run these focused checks in a logged-in macOS test guest using an existing DEBUG app.
The runner creates separate scratch configurations and runs the two samples in order.

```bash
test/e2e/run.sh --activity-mutations /absolute/path/to/Pathem.app/Contents/MacOS/Pathem
```

The first sample exercises Finder file operations and their saved activity entries.
The second confirms Empty Trash against an owned scratch directory. On the host, the
command reports SKIP before launching Pathem. The standard E2E run is unaffected.

## No-activate runs (never take keyboard focus)

`make e2e` and the release gate launch the app in the normal, activating mode: it becomes the key
window and takes the keyboard. On a machine someone is using, run a suite without activation:

```bash
make ui-test-quiet                      # PATHEM_UI_TEST with PATHEM_NO_ACTIVATE=1
scripts/ui_test_quiet.sh PATHEM_UI_TEST 300   # any suite flag; extra VAR=value args follow
```

`PATHEM_NO_ACTIVATE=1` (DEBUG builds only) routes every activation and key-window request in the
launch path and the UI harnesses through `AutomationActivation`: no `NSApp.activate`, and
`orderFrontRegardless` instead of `makeKeyAndOrderFront`. The window stays on screen so real
drawing and geometry checks still work. `scripts/ui_test_quiet.sh` samples the frontmost app every
0.2 s for the whole run and fails if Pathem is ever frontmost.

Checks that need a real key window (real `NSApp.sendEvent` key dispatch, first-responder
routing) are tagged `vmOnly: true` in the suite's `check` helper. In no-activate mode they are
reported as `SKIP (vm-only: needs key window)`, never PASS or FAIL, and the RESULT line counts
them: `RESULT: PASS (pass=47 fail=0 skip=2 total=49)`. Run those in the Tart VM in normal mode,
where they run exactly as before. A PASS with skips is not a full pass. The release gate keeps
running in activating mode on the release machine or in the VM.

## App-linked tests are VM-only

A SwiftPM test target that depends on the `Pathem` app target (for example `@testable import Pathem`)
or imports AppKit runs the app inside the test process and can open windows or activate apps on the
desktop of whoever commits. The pre-commit `swift test` hook and `make test` therefore skip every
target listed under `vm_only` in `test/host_test_policy.json`, and
`scripts/check_host_test_targets.py` fails if a target links the app or imports AppKit without being
listed there (or under `host_appkit_ok` with an audited reason). To run a VM-only target, build the
tests on the host (`swift build --build-tests` is safe), copy the bundle and its products into the
macOS VM, and run it there under the activation observer. Never run it on the host.

## Scenarios

| Scenario | Switch | Asserts |
|---|---|---|
| launch + UI invariants | `PATHEM_SMOKE` | window/panes/sidebar laid out, terminal opens |
| 1M-row virtualization | `PATHEM_GATE_A` | the list materializes only visible cells |
| localization | `PATHEM_L10N_SMOKE` | all six `.lproj` bundled and resolving |
| organize with AI | `PATHEM_AI_SMOKE` | on-device model proposes a plan (SKIP if no Apple Intelligence) |
| torrent daemon seam | `PATHEM_TORRENTS_SMOKE` | app spawns daemon; `.torrent` and magnet commands appear in status |
| create + rename | `PATHEM_E2E` | real folder/file creation and rename reach disk |
| on-screen interactions | `PATHEM_UI_TEST` | 39 real-window rename/move/view/toolbar interaction checks |
| sidebar transfers + file safety + operation stability | `PATHEM_SIDEBAR_TRANSFER_UI_TEST` | 178 native checks: sidebar cut/copy/Paste/drag policy and file-safety controls; prompt ownership/Cancel/batch actions, all five passive refresh/rename viewports, late editing, ordinary/Option file drops, opt-in Downloads queues/shared claims/Dismiss All, mounted Settings and private-folder FSEvents; requires an isolated temporary config root |
| file lifecycle | `PATHEM_FILES_E2E` | replace/keep-both conflicts, verified copy, move, undo/redo, Trash and Put Back on real files |
| archives and disk tools | `PATHEM_ARCHIVES_E2E` | ZIP create/list/extract/repack, split/merge, backup, secure delete, encrypted DMG creation |
| search and metadata | `PATHEM_SEARCH_METADATA_E2E` | literal/regex search, replace, Finder tags/comments and hashing against real files |
| file search UI | `PATHEM_FILE_SEARCH_TEST` | 465 real-window checks: all five views/both panes with nonzero viewport receipts, field-editor typing, scope/mode controls, Return/keypad Enter Reveal, exact Open callback, old/new response and navigation races, plus existing picker/error/limit/layout controls; whole-Mac routing uses a fixture index; isolated temporary config required |
| layout/listing boundaries | `PATHEM_LAYOUT_UI_TEST` | actual five modes, three sizes/ratios, usable clips, selection/reveal, directory-scoped creation callbacks and focused drawer frame slices; shell/daemon and combined drawer acceptance are not inferred |
| transient surfaces | `PATHEM_TRANSIENT_UI_TEST` | production drop menu construction/cancel cleanup, native conflict-button alignment, real popover dismissal/default-action continuations, and transfer-sheet containment/cancel/end/reopen in light/dark; foreground tracking and physical keys remain unverified |
| Finder context labels | `PATHEM_FINDER_UI_TEST` | named labels and colors share native Tags menus in five modes; mixed/all checkmarks, real tag xattrs/toggle removal, selection retention, empty/smart capability refusal and hide/customization controls |
| compiler-sensitive menus | `PATHEM_COMPILER_UI_TEST` | installed Arrange menu/registry controls discriminate enum None from Optional nil, including differing Kind checkmark |
| media trim | `PATHEM_TRIM_SMOKE` | generated 3s AAC exported to 1s through production async export seam; missing-source rejection; interactive AVPlayer trimming UI is not inferred |
| developer tools | `PATHEM_DEVELOPER_E2E` | real Git init/status/stage/diff/commit and external-command expansion/execution |
| remote WebDAV | `PATHEM_WEBDAV_E2E` | app → provider → system curl CRUD against a hermetic loopback WebDAV service |
| settings / sidebar render | `PATHEM_PREFS_SHOT`, `PATHEM_SIDEBAR_SHOT` | panels render to non-empty images |

The torrent scenario also proves pause, limits, pending-magnet removal, daemon restart persistence,
resume, and removal. Every debug scenario uses disposable `PATHEM_CONFIG_DIR` state, so E2E runs do
not read or modify the user's application configuration or torrent queue.

`--packaged` verifies the release `.app` has its binary, resource bundle, six languages, three
out-of-process helpers, and a valid nested signature. It then launches the real release binary and
requires it to remain alive and expose an on-screen layer-0 window to an external Core Graphics
probe. A missing or unobservable window fails the packaged gate.

## Targeted reruns and VM-only checks

`PATHEM_E2E_ONLY=<text>` runs only the scenarios whose name contains the text. The run prints
`FILTER ACTIVE` with the count that ran, fails if nothing matched, and is refused (exit 2) when
`CI` or `PATHEM_E2E_GATE=1` is set, so a filtered run cannot pass as a full gate run.
`scripts/vm_e2e_run.sh` takes the same filter as its third argument.

The VM runner sets `PATHEM_VM_RUNNER=1`. There, a frozen Name column mouse check that would skip
because the window is not key counts as a failure. A no-activate run on the host still skips it.

## Adding a scenario

1. Add a `PATHEM_<NAME>` branch in `Sources/Pathem/PathemApp.swift` that runs headless,
   prints `RESULT: PASS|SKIP|FAIL`, and `exit`s.
2. Add a `scenario "..." 'RESULT: ...' env PATHEM_<NAME>=1 "$BIN"` line to `run.sh`.
