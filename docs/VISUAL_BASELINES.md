# Visual baselines (Mission 53 task 1)

Design and acceptance criteria, written before implementation. Owner request 2026-11-15:
Claude designs, the `pathem-codex-2` lane implements, after the transient-surfaces Unit 1.

## Trigger and evidence

The gates check captures for being usable, not for being right. `test/e2e/capture_quality.swift`
returns "usable-pixels-not-visual-approval", and `make ci` carries a standing skip:
"browser flow pixels (cached pixels rejected; native appearance unverified)". On 2026-11-15
three visible defects (ghost stripes below the last row, clipped icon names, a blank window
when the terminal opened) were found by a person looking at screenshots. The layout matrix
now catches structural defects; nothing catches a surface that is structurally fine and
looks wrong.

## What can be compared, and how

Two capture routes exist and they are not equivalent:

- In-process render (`cacheDisplay`). Needs no permission, works inside `make ci`, and is
  deterministic. It does not draw the gallery's large preview or window materials.
- Composited capture (`screencapture`, as `scripts/site-shots.sh` uses). Faithful, but needs
  the Screen Recording right, which a shell hosted inside another app does not have, and its
  pixels depend on the display scale.

So there are two tiers:

- Tier 1, in the gate: in-process renders of surfaces that draw faithfully that way,
  compared with approved baselines. A surface known not to render faithfully in-process
  (gallery preview, anything relying on vibrancy) is listed as excluded with its reason; it
  is never included with a baseline that happens to match.
- Tier 2, a release step: `scripts/site-shots.sh` captures compared with approved references
  by the same comparator. Run from Terminal, recorded in the release checklist, not part of
  `make ci`.

## Determinism comes first

A baseline is only useful if the same build produces the same image. Before any baseline:

1. Fixed dates. The demo workspace derives dates from "now", so the date column changes
   daily and "Today at ..." changes within a day. Add a fixed anchor for automation
   (`PATHEM_DEMO_ANCHOR`, an absolute date well in the past) so every file date is absolute
   and no row renders as Today or Yesterday.
2. Settled content. A render is taken only after the listing, folder sizes, tags, git state
   and thumbnails for the visible rows have arrived, using the readiness signals the layout
   matrix already has. No fixed sleeps as the only wait.
3. Fixed geometry and appearance: an explicit window size, appearance, accent colour,
   font size and sidebar width for every baseline, set by the harness and not read from
   preferences.
4. An environment key. Text rendering differs between macOS versions and scales. Each
   baseline set is stored under a key of macOS major.minor, backing scale and appearance.
   On a machine with no matching set the check reports SKIP with that reason. It never
   passes by default and never compares against another environment's images.

Evidence required: the same build rendered ten times gives byte-identical images for every
baseline surface, in two separate launches. A surface that cannot be made identical is
excluded and listed, not given a looser tolerance to hide the variation.

## Comparison

`test/e2e/visual_compare.swift`, alongside `capture_quality.swift`. For an actual image and
its baseline of the same size:

- Fail on a size mismatch.
- Count pixels whose largest channel difference exceeds 24 of 255. Pass only if they are
  under 0.2% of the image and no connected group of them is larger than 64 pixels. The
  second rule is what catches a moved or missing control that changes few pixels overall.
- On failure write the actual image and a difference image beside the receipt and print
  both paths with the differing fraction and the largest group's bounding box.

Self-test controls, run before the comparator is trusted, each on synthetic images:
identical images pass; one-pixel antialiasing noise passes; a control shifted by 3 points
fails; a missing label fails; a blank image fails; a wrong-size image fails.

## Baseline set

Small on purpose: under 30 images at 1x, each under 200 KB. Start with surfaces that are
stable and where a regression has already happened:

- Main window, list view, default size, dark and light.
- Main window, icon view (the clipped-name defect).
- Main window with the terminal drawer shown (the blank-window defect), terminal area masked.
- Tree view with empty space below the last row (the ghost-stripe defect).
- Sidebar, expanded and compact.
- Rename sheet with suggestions on, first frame.
- Settings, General pane.
- Reclaim Space window with remembered sizes.

Masks: a region that cannot be made deterministic (a live terminal, a progress animation)
is masked by an explicit rectangle recorded with the baseline, kept as small as possible.

## Approval

A baseline is approved by a person looking at it. `scripts/visual-baselines.sh record`
writes candidates to a scratch folder; they enter the repository only in a commit whose body
says who looked and what changed. `check` never updates anything. A changed baseline in a
commit must come with the difference image's summary (fraction and bounding box) in the body.

## Controls: the gate must be able to go red

With `PATHEM_LAYOUT_MATRIX_INJECT` set to `terminal-collapse`, `icon-label-short` and
`accessory-short` in turn, the corresponding baseline must fail. A new injection that
restores the ghost stripes must fail the tree baseline. With no injection every baseline
passes in the recording environment.

## Replacing the existing checks

List every existing capture check in `test/e2e/run.sh` and the `PATHEM_*_SHOT` hooks, and
for each say: replaced by a baseline, kept as a usability check for a surface outside the
set, or removed. The standing "browser flow pixels" skip either becomes a real comparison or
stays a skip with its reason restated; it does not silently turn into a pass.

## Validation before the full set

Unit 1: the anchor and determinism evidence, the comparator with its self-tests, three
baselines (list dark, icon view, Rename sheet first frame), the three matching injections
red, and the environment-key skip demonstrated by pointing the check at a deliberately wrong
key. Then stop: the reviewer looks at the three candidate images before any baseline is
committed. Unit 2: the rest of the set, the tier 2 comparison in `scripts/site-shots.sh`, and
the audit of existing checks.

The design is broken if ten renders of one build are not identical for an included surface,
if an injection leaves its baseline green, or if the check passes in an environment with no
matching baseline set.

## Unit 1 pass/fail criteria (written before the run)

Instruments: `PATHEM_VISUAL_BASELINE_TEST` (DEBUG app mode, renders in-process at 2x),
`test/e2e/visual_compare.swift`, `scripts/visual-baselines.sh`. Candidate surfaces: list dark,
icon view, Rename sheet first frame, and (added to give the `terminal-collapse` injection a
baseline to turn red) the list with the terminal drawer, terminal area masked.

| Criterion | Pass | Design is broken if |
|---|---|---|
| C1 comparator controls | identical, 1-pixel noise pass; 3 pt shift, missing label, blank, wrong size fail, each for its own reason | any control gives the other verdict |
| C2 determinism | 10 renders per surface in each of two launches, all 20 byte-identical per surface | any surface differs; it is then excluded and listed, tolerance is not widened |
| C3 anchor | with `PATHEM_DEMO_ANCHOR` no listed date reads Today or Yesterday and no date depends on the launch day | a date column changes between days |
| C4 injections | `terminal-collapse`, `icon-label-short`, `accessory-short` each turn their own baseline red by the comparator | an injection leaves its baseline green |
| C5 clean | with no injection every candidate passes against its own recording | a clean render fails |
| C6 environment key | a check run under a key with no matching recorded set reports SKIP with the reason, never PASS | it reports PASS or compares against another key |
| C7 ghost bands | known-good and fixed tables clean; override-calls-super and bypassed KeyTableView read bad | a bad control reads clean (the instrument cannot discriminate) |

Screen scale, macOS version and appearance form the environment key. Nothing here approves how
a surface should look: candidates go to the owner, and no image enters the repository without
that approval.

## Unit 1 findings: the two masked buttons (2026-11-30)

In the macOS 27 VM, two image-only buttons in the right pane draw their glyph one of two ways,
chosen per launch (up to 67 of 255 channel levels over a 14 x 24 px glyph): the new-tab "+" and
the hidden-files eye. Within one launch every render is identical.

Ruled out by evidence: window key state (identical in 10 launches), pointer position (constant,
far from both), window clamped to the screen (the window now fits the 1024 x 768 display and the
variation stayed), pane geometry (identical between differing launches), and a transient settle (a
re-render loop saw 0 retries in 29 of 30 settles while launches still differed; the loop was
removed). The mechanism is NOT proven. Backdrop sampling behind the occluded window is the
remaining suspect.

Fallback, approved by the coordinator: exactly those two buttons are masked, as the smallest
rectangles around them, located from live view frames on every run (not hardcoded). The run fails
if either button is not found, exactly once. The masks and this note are recorded in each set's
manifest. Blind spot, on purpose: a defect inside a masked rectangle is not caught, and the
comparator self-test has a control that shows it, next to controls showing a defect one pixel
outside the rectangle is caught. All other surfaces and regions are unmasked, except the live
terminal.

## Unit 1 verdicts (2026-11-30, macOS 27.2 VM, 1024 x 768, dark)

Rendering runs only in the VM (`scripts/visual-baselines.sh` takes a render hook; no windowed run
happens on the host). The comparator self-test and the ghost-band pixel test are offscreen.

| Criterion | Verdict | Evidence |
|---|---|---|
| C1 comparator controls | PASS | 11 synthetic controls behave, including the mask blind-spot controls |
| C2 determinism | PASS with two masks | 10 renders x 2 launches (and 10 launches x 2 renders): `icon-dark` and `rename-sheet` byte-identical; `list-dark` and `terminal-list-dark` identical outside the masks. Earlier unmasked runs failed about half the time, only at the two buttons above |
| C3 anchor | PASS | every date renders absolute (2019 and 2020), none Today or Yesterday |
| C4 injections | PASS | `terminal-collapse` red on the terminal baseline (16.6% of pixels), `icon-label-short` red on the icon baseline (3.4%), `accessory-short` red on the Rename baseline (sheet 6 px short); each leaves the other baselines green |
| C5 clean | PASS | all four surfaces match their own recording |
| C6 environment key | PASS | a forced wrong key prints `RESULT: SKIP`, nothing compared |
| C7 ghost bands | PASS | see `Tests/PathemAppTests/GhostBandTests.swift`; a plain inset table renders clean offscreen, so the known-bad control does not discriminate and the six plain tables are not convicted |

Deviations: a fourth surface (list with the terminal drawer, shell masked) was added so
`terminal-collapse` has a baseline to turn red. The window is 960 x 600 so it fits the VM display.
The environment key also records the screen size.

## Approved baselines (2026-11-30)

The owner approved the four Unit 1 candidate images on 2026-11-30 after looking at them: list
dark, icon view, Rename sheet first frame, and the list with the terminal drawer (shell masked).
They are committed byte-identical to the reviewed copies under
`test/visual-baselines/<environment key>/`, with `manifest.json` (environment key, masks and the
unproven-mechanism note). Only the key named in that manifest is compared; on any other
environment `check` reports SKIP. Changing an image needs a new approval and, in the commit body,
the difference summary (fraction and bounding box).

## Unit 2 pass/fail criteria (written before the run, owner go-ahead 2026-11-30)

Scope: the rest of the baseline set (under 30 images in all), the tier 2 comparison in
`scripts/site-shots.sh`, and the audit of existing capture checks.

| Criterion | Pass | Design is broken if |
|---|---|---|
| U1 set | each new surface is byte-identical across 10 renders in each of two launches (outside the same two button masks, and only where the unmasked images also differ between launches) | a surface differs outside a mask; it is then excluded and listed |
| U2 each image can go red | every new image has a planted defect or injection that turns it red and leaves unrelated images green: `ghost-stripes` for the tree image, a 3 pt pane shift for the others | any new image stays green under its defect |
| U3 masks | the button masks are reused only where the unmasked images show the same variation; the per-image evidence is in the manifest | a mask hides a region that was stable |
| U4 tier 2 | `site-shots.sh --compare` compares captures with references by the same comparator, SKIPs with the reason when no reference set matches the environment key, and fails on a changed capture; no capture runs on the host | it passes with no references, or compares across environments |
| U5 audit | every capture check in `test/e2e/run.sh`, `test/` and `scripts/` and every `PATHEM_*_SHOT` hook has a disposition (replaced, kept as usability with reason, removed), and a check that only tested size or existence is replaced by a decode and discrimination check, shown red on a blank image | a weak check is left unrecorded or a replacement never saw a blank image |

No image is committed before the owner approves it; candidates go to the handoff folder.

## Audit of existing capture checks (Unit 2)

Every check that reads a captured image, and every `PATHEM_*_SHOT` hook, with its disposition.
"Usability" means `test/e2e/capture_quality.swift` (decode, complete PNG, size, enough colors and
detail); it is explicitly not visual approval.

| Check | What it tested | Disposition |
|---|---|---|
| `run.sh` capture discrimination controls | the quality checker rejects black, white, transparent, corrupt, truncated and clipped images | kept: it is the instrument's own self-test |
| `run.sh` settings pixels (`PATHEM_PREFS_SHOT`) | usability of a cached Settings render | kept as usability until the `settings-general` baseline is approved, then replaced by it |
| `run.sh` sidebar pixels (`PATHEM_SIDEBAR_SHOT`) | usability of a cached sidebar render | kept as usability; the expanded sidebar is in every window baseline and the compact one has its own |
| `run.sh` browser flow pixels (`pathem-e2e.png`) | usability, transparency allowed | stays a SKIP with its reason restated ("cached pixels rejected; native appearance unverified"); the browser surfaces it shows are covered by the list, icon and tree baselines, not by this flow state, so it is not turned into a pass |
| `run.sh` conflict popover matrix (8 cells) | usability per appearance, language and label length | kept as usability: popovers are outside the baseline set, with the standing reason that cached pixels cannot show native materials |
| `test/layout_matrix_isolation.py` terminal capture | `st_size > 1000` | WEAK: a flat 1100 x 700 PNG is over 4 KB and passes. Replaced by the decode-and-discriminate check in `test/capture_usable.py`; `test/capture_usable_test.py` shows the blank image red (reason `flat-capture`), a real render green and a corrupt file red. The replacement is verified offscreen; the native launch that feeds it was not re-run |
| `test/constraint_conflicts_sample.py` | constraint-conflict log lines; the image is not read | not a capture check; unchanged |
| `scripts/site-shots.sh` | non-empty PNG plus an active-window (red close button) test, with retries; a flat image has no red close button, so it fails that test | kept as the capture-validity test; `--compare` adds the tier 2 comparison against approved references, now with the pixel-sanity check on both the capture and the reference (a blank capture against a blank reference fails) |
| `scripts/capture-gate-a.sh` | `test -s` on the encoded video and GIF, after a frame count check | kept: release asset encoding, not a visual gate |
| `test/transient_*` PNG fixtures and renders | synthetic bytes testing receipt plumbing; failure renders are evidence only | kept; not visual gates |
| layout matrix and Transient surfaces renders | written beside failures as evidence | kept; geometry checks, not pixel gates |

`PATHEM_*_SHOT` hooks (AI, COMMANDER, COMMUNITY_GALLERY, CONFLICT, DIALOG, EXPORT, FILTER,
FOLDERBG, ICONGROUP, ICONSET, INFO, LAYOUT, MAIN, NETWORK, PREFS, QUEUE, QUICKBAR, RECLAIM,
SERVICES, SETTINGS, SIDEBAR, SITE, SUMMARY, TABPOWER, TERMINAL, THEME_MENU, THEME,
TORRENT_LAYOUT, TREE, TYPEAHEAD, VIEW): screenshot generators for the site, the README and manual
layout inspection. They are not gates and assert nothing, except the four named above (PREFS,
SIDEBAR, CONFLICT, SITE) which the checks above consume. Kept.

Deferred, with the reason: the Reclaim Space window. `PATHEM_RECLAIM_SHOT` measures the real home
folder, so its content is neither private nor deterministic, and a fixture root would need a code
change that is not part of this unit.

## Unit 2 surfaces and verdicts (2026-11-30, macOS 27.2 VM, 1024 x 768)

Recorded in the same environment as Unit 1 (a different display size is a different key: the
other Pathem VM is 1920 x 1200 and would need its own set). Appearance in the key means the harness
default (dark); `list-light` sets light explicitly and its name says so. Four surfaces were added
after the Unit 1 four, which render exactly as approved (the new record matches the approved images
outside their masks, byte for byte): `tree-dark`, `list-light`, `sidebar-compact-dark`,
`settings-general`. Eight images in all, under the 30 limit.

| Criterion | Verdict | Evidence |
|---|---|---|
| U1 set | PASS | 8 launches x 2 renders (and 12 launches x 2) with every surface byte-identical, except that `list-dark`, `tree-dark` and `terminal-list-dark` differ only inside the two button masks, in some launches |
| U2 each image can go red | PASS | `ghost-stripes` turns `tree-dark` red (9.2% of pixels, a 718 x 48 px band); `plant-pane-shift` (divider 3 pt off) turns `sidebar-compact-dark` and `list-light` red along with the other window surfaces and not the sheet or Settings; `plant-settings-shift` turns `settings-general` red (size mismatch); the earlier three injections still turn their own surface red |
| U3 masks | PASS | `tree-dark` carries the two masks because the same variation showed there; `list-light`, `sidebar-compact-dark` and `settings-general` varied in none of 24 renders and are not masked |
| U4 tier 2 | PASS offscreen | `site-shots.sh --compare-only` with synthetic references: identical passes, a different image fails, no reference set or another key skips, a missing capture fails. No capture ran on the host |
| U5 audit | PASS | see the audit above; one weak check found and replaced, shown red on a blank image |

A finding worth keeping: the first `ghost-stripes` control stayed GREEN. The bands differ from the
background by about 11 of 255 levels, under the default threshold of 24, so the instrument could
not see the defect it was added for. `tree-dark` therefore records a lower threshold (6) in its
manifest, and the comparator self-test has two controls: a low-contrast band that is not seen at 24
and is seen at 6. A lower threshold is used only where renders are byte-identical outside the
masks, which the determinism runs show; the shape rules and fractions are unchanged.

The terminal baseline needed the drawer put away and the split redone by hand after it renders:
under the `terminal-collapse` injection the toggle deliberately skips the re-split, and the
surfaces after it must not inherit the collapse.

## Approved baselines, Unit 2 (2026-12-01)

The owner approved the four Unit 2 candidate images on 2026-12-01 after looking at them:
`tree-dark`, `list-light`, `sidebar-compact-dark` and `settings-general`. They are committed
byte-identical to the reviewed copies (SHA-256 compared before and after) next to the four
Unit 1 images, which are unchanged, and `manifest.json` now lists all eight surfaces with their
masks and the `tree-dark` threshold. The re-recorded copies of the Unit 1 images that came with the
candidates were not taken: they differ from the approved ones only inside the masked buttons, and
the approved files stay as they are.

## Pixel sanity on the baseline path: criteria (written before the fix, 2026-12-03)

Trigger: the Codex lane reproduced with the real script that `scripts/visual-baselines.sh check`,
given a matching environment key and flat blank PNGs on both sides, reports
`RESULT: PASS 8 surfaces match`. The comparator only fails a blank actual image against a
non-blank baseline, so identical blank images agree. There was no pixel-sanity stage between a
render and its comparison.

| Criterion | Pass | Design is broken if |
|---|---|---|
| S1 red first | the blank-vs-blank case passes `check` before the fix (shown, quoted) and fails after it, with the reason named | it fails before the fix (the test cannot see the defect) or passes after it |
| S2 real baselines | the approved committed images, fed through the same path, still pass the sanity stage and `check` reports all eight match | an approved image is rejected as unusable |
| S3 one bad surface | a flat render, and a corrupt PNG, of a single surface among otherwise good renders each fail `check` and name that surface | the other seven surfaces' good renders mask it |
| S4 baselines too | a flat or corrupt baseline file fails `check` even when the render is good | a bad baseline is accepted because the comparison disagrees |
| S5 no other path | every other path that reads a capture and compares or accepts it runs the same sanity check: the tier 2 comparison in `site-shots.sh` included, with blank references and blank captures failing | any path still accepts a flat or non-empty-only PNG |
| S6 no host windows | `check`, `record` and the other subcommands refuse to launch the app on a host (no VM, no render hook) | a windowed launch can start on the host |

The sanity stage is `test/e2e/capture_quality.swift`: decode, complete PNG, opaque, enough range,
colors and detail. It states "usable pixels, not visual approval"; approval stays with the
baselines. The comparator is unchanged.

### Closing task 53.1: the render-to-baseline path (2026-12-03)

The sanity stage did not exist on the path from a render to its baseline: `check` compared two
images and two flat images agree. It does now, in `scripts/visual-baselines.sh` (renders, and the
recorded baselines before a comparison) and in the tier 2 comparison. Evidence, in order:

- Red first, before the fix, both quoted from the test run: the blank render against a blank
  baseline printed `RESULT: PASS 8 surfaces match` (exit 0), and the tier 2 blank capture against a
  blank reference printed `RESULT: PASS tier 2`.
- After the fix the same inputs fail: `RESULT: FAIL the rendered captures are not usable images
  (pixel sanity)` with `CAPTURE: REJECT list-dark.0.png [flat-capture] ...` for each surface.
- Controls, all in `test/capture_usable_test.py` and wired into `make ci`: the eight approved
  images, fed through the same path, still pass (`RESULT: PASS 8 surfaces match`); one flat render
  and one corrupt render among good ones each fail and name their surface; a flat baseline fails
  even with a good render; a real capture against itself passes tier 2.
- No windowed run on a host: `check`, `record` and the rest refuse without a VM or a render hook
  (exit 2), before anything launches.

Every other path that reads a capture, re-audited: `run.sh` (quality checker), the replaced
`layout_matrix_isolation.py` check, and the two above are covered. Left as they are, with the
reason: `test/transient_render_evidence.py` validates PNG structure of failure renders it retains
as evidence (a flat evidence image cannot make a check pass; the geometry checks decide);
`test/theme_admin_e2e.py` checks an uploaded file's type in an admin flow, not a capture;
`capture-gate-a.sh` tests an encoded video. Excluded surfaces, never given a baseline that happens
to match: the gallery's large preview, popovers and anything relying on vibrancy or window
materials, because in-process renders do not draw them (see the opening sections); the checks that
touch those surfaces stay usability checks that SKIP when the renderer cannot composite them.

## Out of scope

Approving how the app should look (that is the owner's call on each baseline), animation,
and video.
