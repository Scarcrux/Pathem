#!/usr/bin/env bash
#
# Run the window-opening legs of Mission 53 in the macOS 27 VM, never on the host desktop.
#
#   scripts/vm_gui_run.sh variants OUTDIR
#       Locale / light-dark / accent layout pass (test/ui_variants.py plan). Each variant
#       launches the debug app with PATHEM_NO_ACTIVATE=1 under a watchdog; the logs are fetched
#       to OUTDIR for `python3 test/ui_variants.py verify-dir OUTDIR` on the host.
#   scripts/vm_gui_run.sh tags OUTDIR
#       F4 Tags UI verification (docs/TAGS_UI_VERIFICATION.md): one clean run plus two planted-bug
#       controls, in the dev VM. Renders land in OUTDIR/<run>/.
#   scripts/vm_gui_run.sh packaged OUTDIR
#       Packaged app launch probe (release app stays alive) and the bundled CLI open/reveal
#       smoke. Requires .build/Pathem.app from scripts/package.sh.
#
# Gate: takes the shared VM gate lock (Commandem vm-gate-guard) for this block only, starts
# the VM only if it is stopped and fewer than two VMs run, and stops it only if this script
# started it and no other gate run holds or waits on the lock. If the guest GUI session is not
# ready within 180 s it STOPS; it never clicks or unlocks anything. Processes are killed by
# captured PID, never by pattern.
set -u
mode="${1:-}"; out="${2:-}"
[[ "$mode" == variants || "$mode" == packaged || "$mode" == tags ]] && [[ -n "$out" ]] || { sed -n '3,15p' "$0" >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# The tags verification uses the dev VM (1920x1200, activating mode is safe in a VM).
if [[ "$mode" == tags ]]; then VM="${PATHEM_VM:-pathem-tahoe27-dev}"; else VM="${PATHEM_VM:-commandem-tahoe27-qa}"; fi
mkdir -p "$out"
# Stage everything BEFORE waiting on the gate, so a later host build cannot change what runs.
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

# Guest driver: one launch per line, watchdog by captured PID.
cat >"$stage/guest.sh" <<'GUEST'
#!/bin/bash
# usage: guest.sh variants|packaged   (runs inside the guest GUI session)
root="$HOME/lane3-gui"; st="$root/stage"; out="$root/out"
launch_watched() { # name timeout cmd... ; env passed via the environment
  local name="$1" tmo="$2"; shift 2
  "$@" >"$out/$name.log" 2>&1 &
  local pid=$! end=$(( $(date +%s) + tmo ))
  while kill -0 "$pid" 2>/dev/null && [ "$(date +%s)" -lt "$end" ]; do sleep 0.5; done
  if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; echo timeout >>"$out/$name.log"; wait "$pid" 2>/dev/null; echo 124 >"$out/$name.exit"
  else wait "$pid"; echo $? >"$out/$name.exit"; fi
}
case "$1" in
variants)
  while IFS='|' read -r name appearance accent language inject; do
    [ -n "$name" ] || continue
    tmp="$(getconf DARWIN_USER_TEMP_DIR)/lane3-$name-$$"; mkdir -p "$tmp"
    envs=(PATHEM_NO_ACTIVATE=1 PATHEM_LAYOUT_MATRIX_TEST=1 PATHEM_DEMO=1 PATHEM_RELEASE_TEST=1 PATHEM_DEMO_TORRENTS=1
          PATHEM_CONFIG_DIR="$tmp/config" PATHEM_DEMO_ROOT="$tmp/demo" PATHEM_LAYOUT_MATRIX_OUT="$tmp"
          PATHEM_LAYOUT_MATRIX_APPEARANCE="$appearance")
    [ "$accent" != default ] && envs+=(PATHEM_LAYOUT_MATRIX_ACCENT="$accent")
    [ -n "$inject" ] && envs+=(PATHEM_LAYOUT_MATRIX_INJECT="$inject")
    launch_watched "$name" 120 env "${envs[@]}" "$st/Pathem" -AppleLanguages "($language)"
    rm -rf "$tmp"
  done <"$root/plan.txt"
  ;;
tags)
  for run in clean remove-noop apply-nocolor; do
    d="$out/$run"; mkdir -p "$d"
    tmp="$(getconf DARWIN_USER_TEMP_DIR)/lane3-tags-$run-$$"; mkdir -p "$tmp"
    envs=(PATHEM_TAGS_UI_TEST=1 PATHEM_DEMO=1 PATHEM_RELEASE_TEST=1 PATHEM_CONFIG_DIR="$tmp/config"
          PATHEM_DEMO_ROOT="$tmp/demo" PATHEM_TAGS_UI_OUT="$d")
    [ "$run" != clean ] && envs+=(PATHEM_TAGS_UI_INJECT="$run")
    launch_watched "tags-$run" 420 env "${envs[@]}" "$st/Pathem"
    mv "$out/tags-$run.log" "$out/tags-$run.exit" "$d/" 2>/dev/null
    rm -rf "$tmp"
  done
  ;;
packaged)
  [ -d "$st/Pathem.app" ] || ditto -x -k "$st/Pathem.app.zip" "$st"
  app="$st/Pathem.app"
  codesign --verify --strict --deep "$app" >"$out/codesign.res" 2>&1; echo "codesign verify exit $?" >>"$out/codesign.res"
  probe() { # tag app-bundle ; writes <tag>.log and appends RESULT lines to launch.res
    local tag="$1" bundle="$2"
    local cfg; cfg="$(getconf DARWIN_USER_TEMP_DIR)/lane3-pk-$tag-$$"; mkdir -p "$cfg"
    env PATHEM_RELEASE_TEST=1 PATHEM_CONFIG_DIR="$cfg/config" "$bundle/Contents/MacOS/Pathem" >"$out/$tag.log" 2>&1 &
    local pid=$! alive=0
    for _ in $(seq 1 24); do if kill -0 "$pid" 2>/dev/null; then alive=1; sleep 0.25; else alive=0; break; fi; done
    if [ "$alive" = 1 ]; then echo "PASS $tag: stayed alive 6 s" >>"$out/launch.res"
    elif grep -q "different Team IDs" "$out/$tag.log"; then echo "REJECTED $tag: dyld library validation (ad-hoc signatures carry no Team ID)" >>"$out/launch.res"
    else echo "FAIL $tag: exited early" >>"$out/launch.res"; fi
    kill -TERM "$pid" 2>/dev/null; for _ in 1 2 3 4 5 6; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    # The probe shares the owner bundle ID: it must write its config into scratch and keep the
    # Sparkle updater off, or it would touch real defaults.
    if [ "$alive" = 1 ]; then
      [ -f "$cfg/config/prefs.json" ] || echo "FAIL $tag: no prefs.json in the scratch config" >>"$out/launch.res"
      grep -q '^UPDATER: disabled for release test$' "$out/$tag.log" || echo "FAIL $tag: updater was not disabled" >>"$out/launch.res"
    fi
    rm -rf "$cfg"
  }
  : >"$out/launch.res"
  probe asis "$app"
  # The bundle as built is ad-hoc signed; a clean Mac may refuse to load its ad-hoc frameworks.
  # A copy whose main executable disables library validation shows whether the rest of the bundle
  # (resources, helpers, frameworks) launches. It does NOT stand in for a Developer ID launch.
  rm -rf "$st/relaxed" && mkdir "$st/relaxed" && ditto "$app" "$st/relaxed/Pathem.app"
  cat >"$st/ent.plist" <<'EOF2'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>
EOF2
  codesign --force --options runtime --sign - --entitlements "$st/ent.plist" "$st/relaxed/Pathem.app/Contents/MacOS/Pathem" >/dev/null 2>&1
  probe relaxed "$st/relaxed/Pathem.app"
  "$st/check_bundle.sh" cli "$app" >"$out/cli.res" 2>&1
  ;;
esac
GUEST
chmod +x "$stage/guest.sh"

case "$mode" in
variants|tags)
  bin="$ROOT/.build/debug"
  [[ -x "$bin/Pathem" ]] || { echo "build the debug app first ($bin/Pathem missing)"; exit 1; }
  for item in Pathem Pathem_Pathem.bundle Sparkle.framework SwiftTerm_SwiftTerm.bundle; do cp -R "$bin/$item" "$stage/"; done
  [[ "$mode" == variants ]] && python3 "$ROOT/test/ui_variants.py" plan >"$stage/plan.txt"
  ;;
packaged)
  [[ -d "$ROOT/.build/Pathem.app" ]] || { echo "package first (.build/Pathem.app missing)"; exit 1; }
  # ditto keeps the code signatures and framework symlinks intact (a plain tar did not).
  ditto -c -k --keepParent "$ROOT/.build/Pathem.app" "$stage/Pathem.app.zip"
  cp "$ROOT/scripts/check_bundle.sh" "$stage/"
  ;;
esac
export COMMANDEM_VM_GATE_WAIT="${COMMANDEM_VM_GATE_WAIT:-7200}" VM_GATE_PGREP_PATTERN='live-snapshots-vm.sh|vm-run.sh|noact27/block.sh|lane-vm|vm_gui_run.sh'
. ~/Code/Commandem/scripts/vm-gate-guard.sh
vm_gate_acquire "$VM" || { echo "GATE FAILED"; exit 75; }
started=0
cleanup() {
  vm_gate_release
  if [[ "$started" == 1 ]]; then
    if pgrep -f "$VM_GATE_PGREP_PATTERN" | grep -vx "$$" | grep -q .; then echo "VM left running: another gate run is active"
    else tart stop "$VM" >/dev/null 2>&1; echo "VM stopped (started here, no other gate run)"; fi
  fi
  rm -rf "${stage:-/nonexistent}"
}
trap cleanup EXIT
key=~/Library/Application\ Support/commandem/vm-tahoe27/id_ed25519
state="$(tart list | awk -v n="$VM" '$1=="local"&&$2==n{print $NF}')"
if [[ "$state" != running ]]; then
  while [[ "$(tart list | awk '$1=="local"&&$NF=="running"' | wc -l | tr -d ' ')" -ge 2 ]]; do echo "two VMs running, waiting"; sleep 20; done
  started=1
  nohup tart run --no-graphics "$VM" >"$out/tart-run.log" 2>&1 &
fi
ip="$(tart ip --wait 180 "$VM")" || { echo "no ip"; exit 1; }
sshopts=(-i "$key" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
vssh() { ssh "${sshopts[@]}" admin@"$ip" "$@"; }
for _ in $(seq 1 60); do vssh true 2>/dev/null && break; sleep 3; done
vssh true || { echo "ssh failed"; exit 1; }
gui_deadline=$((SECONDS + 180)); why=""
while :; do
  if ! vssh 'pgrep -q Finder || pgrep -q Dock' >/dev/null 2>&1; then why="no Finder/Dock"
  elif ! vssh '[ "$(stat -f %Su /dev/console)" = "$(id -un)" ]' >/dev/null 2>&1; then why="console not admin"
  elif ! vssh '! ioreg -n Root -d1 -a | grep -q CGSSessionScreenIsLocked && ! pgrep -q ScreenSaverEngine' >/dev/null 2>&1; then why="locked"
  else why=""; break; fi
  [[ $SECONDS -lt $gui_deadline ]] || { echo "GUI not ready: $why; STOP"; exit 1; }
  sleep 4
done
vssh 'osascript -e "set volume output muted true" -e "set volume alert volume 0"' >/dev/null 2>&1 || true
uid="$(vssh id -u)"

guest_dir='~/lane3-gui'
vssh "rm -rf $guest_dir && mkdir -p $guest_dir/stage $guest_dir/out"
# Ship the stage, the plan and the driver.
tar cf - -C "$stage" . | vssh "tar xf - -C $guest_dir/stage"
[[ -f "$stage/plan.txt" ]] && vssh "mv $guest_dir/stage/plan.txt $guest_dir/plan.txt"
vssh "xattr -cr $guest_dir; chmod +x $guest_dir/stage/guest.sh; [ -f $guest_dir/stage/Pathem ] && codesign --force --sign - $guest_dir/stage/Pathem; true" >/dev/null 2>&1
echo "GUEST run: $mode"
vssh "sudo -n launchctl asuser $uid sudo -n -u admin -H $guest_dir/stage/guest.sh $mode" 2>&1 | tail -20
vssh "cd $guest_dir/out && tar cf - ." | tar xf - -C "$out"
vssh 'sync' >/dev/null 2>&1
echo "fetched to $out"

if [[ "$mode" == packaged ]]; then
  cat "$out/codesign.res" "$out/launch.res" "$out/cli.res" 2>/dev/null
  # Red on any FAIL. An as-built launch that dyld rejected is reported as REJECTED (a finding,
  # not a pass); the bundle only counts as launching when the relaxed copy stays alive.
  ! grep -q '^FAIL' "$out/launch.res" 2>/dev/null && grep -q '^PASS relaxed' "$out/launch.res" 2>/dev/null \
    && grep -q '^RESULT: PASS' "$out/cli.res" 2>/dev/null
  status=$?
  grep -q '^PASS asis' "$out/launch.res" 2>/dev/null || echo "NOTE: the as-built ad-hoc bundle did not launch as-is; Developer ID launch is not exercised"
  exit $status
fi
if [[ "$mode" == tags ]]; then
  python3 "$ROOT/test/tags_ui_verdict.py" "$out"
  exit $?
fi
python3 "$ROOT/test/ui_variants.py" verify-dir "$out"
