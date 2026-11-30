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

## Out of scope

Approving how the app should look (that is the owner's call on each baseline), animation,
and video.
