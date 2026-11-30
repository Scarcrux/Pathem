# Sign-off records

`scripts/signoff.py` turns an environmental run and the UI variant pass into
`SIGNOFF-YYYY-MM-DD.md` here. Rules:

- A SKIP stays SKIP. A boundary that was merely detected is marked "detection only".
- Nothing here launches Pathem. The window-opening legs run in the macOS VM
  (`scripts/vm_gui_run.sh variants <outdir>`, then `python3 test/ui_variants.py verify-dir <outdir>`),
  and the environmental run (`make e2e-env`) is run by a person where windows are allowed.
- Record a run with
  `scripts/signoff.py from-log <env log> --ui-log <verify-dir output>`, or `--no-env` when the
  environmental run was not done (it is then one SKIP row).
- Manual legs (external AX, online-only iCloud, removable storage, iPhone and Android over USB,
  Transmission, DHT and router, Spotlight and provider opt-ins, second Mac, VoiceOver, native
  locale review, Reduce Motion) stay PENDING until a person adds them to `manual-legs.json`:

  ```json
  {"external-ax": {"status": "PASS", "by": "owner", "date": "2026-12-01", "note": "what was done"}}
  ```

  A recorded status needs who, when and a note; an unknown leg or status is rejected.
- `scripts/signoff.py legs` prints the checklist.
- Reduced motion has a static guard (`scripts/check_reduced_motion.py`): Pathem declares no
  explicit animation today, so the guard reports zero sites; the runtime leg stays manual.
