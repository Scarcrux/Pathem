# Distribution shape checks (Mission 53 task 4)

Trigger: the packaged probe inspected only the main executable and the host architecture, so a
helper that lost its signature, its Hardened Runtime flag or an architecture slice would ship
unseen. The roadmap also asks for a CLI open/reveal smoke and update-metadata verification.

`scripts/check_bundle.sh` is read-only (it never signs, notarizes or touches the Keychain) and
runs inside the packaged block of `test/e2e/run.sh --packaged` (`make e2e-app`, `make ci`).

## Criteria

- B1 every helper `package.sh` ships is present (afc, adb, torrentd, cli, ext-launch, admin-helper).
- B2 architectures: `lipo -archs` over every Mach-O (app, helpers, frameworks and nested code).
  Asserted only when `ARCHS` names more than one; otherwise reported. Universal is not the
  default build; that decision is the owner's.
- B3 every Mach-O passes `codesign --verify --strict`.
- B4 `codesign -d --verbose=2` shows the `runtime` flag on every Mach-O.
- B5 one signing identity (all ad-hoc, or one team) across the bundle.
- B6 the admin helper's code-signing identifier is `com.scarcrux.pathem.admin-helper`.
- B7 `SUFeedURL` is an https appcast URL and `SUPublicEDKey` is a real 32-byte key.
- C1 to C6 the bundled `pathem-cli`, through `--print`: a folder routes to open, a file to
  reveal, an explicit verb wins, a relative path resolves against the cwd, a missing path
  exits 1, bad usage exits 2. Delivery through Launch Services is not exercised here: the URL
  scheme may belong to an installed copy.
- L1 the packaged app stays alive for six seconds with `PATHEM_RELEASE_TEST=1`, writes its
  config into scratch and keeps the Sparkle updater off. This opens a window, so it runs only
  in the macOS VM: `scripts/vm_gui_run.sh packaged <outdir>` (it also reruns the CLI smoke
  there). The host `make e2e-app` records it as a SKIP, never a PASS.
- D1 appcast structure (https enclosure, numeric `sparkle:version`, `edSignature`, positive
  length, unique versions). With an app argument the newest item must not be older than the
  app's build and must agree on the minimum macOS. `dist/appcast.xml` exists only after
  `scripts/release.sh`; without it the packaged run records a SKIP, never a PASS.

## Controls (`scripts/check_bundle.sh self-test`)

Each check is run against a fixture that must go red before it is trusted: a single-arch
bundle claimed as universal, an unsigned helper, a helper signed without the Hardened Runtime,
a missing helper, a wrong admin identifier, the placeholder Sparkle key, a CLI that ignores
routing, and appcasts with no signature, zero length, plain http, a non-numeric version, a stale
version, a different minimum macOS, or broken XML. Green controls (single-arch with matching
or unset `ARCHS`, a universal bundle, a contract-honoring CLI, a good appcast) prove the
checker does not fail everything.

## Observed

Real packaged arm64 build: B1 to B7 and C1 to C6 pass with `ARCHS=arm64`. Asking the same
bundle for `arm64 x86_64` fails B2 for all seven executables, the real-bundle red control.
