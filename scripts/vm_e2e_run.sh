#!/bin/bash
# Build on the host, then run both E2E legs in an isolated macOS 27 guest.
set -euo pipefail
umask 077
driver="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$driver")/.."

if [[ "${1:-}" == --build-stage ]]; then
    stage="${2:?missing staging directory}"
    swift="$(xcrun --toolchain XcodeDefault --find swift)"
    export PATH="$(dirname "$swift"):$PATH"
    export COMMANDEM_SWIFT_JOBS=4 SWIFT_BUILD_JOBS=4
    unset NOTARY_PROFILE INSTALL PUBLISH
    swift build --build-system native --jobs 4 -Xswiftc -D \
        -Xswiftc "PATHEM_CI_WARNING_INVENTORY_$(uuidgen | tr -d '-')" >"$stage/debug-build.log" 2>&1 \
        || { tail -80 "$stage/debug-build.log"; exit 1; }
    python3 scripts/check_warnings.py "$stage/debug-build.log"
    debug="$(swift build --build-system native --show-bin-path)"
    mkdir -p "$stage/checkout/.build/debug"
    for item in "$debug"/Pathem "$debug"/pathem-* "$debug"/*.bundle "$debug"/*.framework; do
        if [[ -d "$item" && ( "$item" == *.bundle || "$item" == *.framework ) ]] ||
            [[ -f "$item" && -x "$item" ]]; then
            ditto "$item" "$stage/checkout/.build/debug/${item##*/}"
        fi
    done
    xcrun --toolchain XcodeDefault swiftc -swift-version 6 test/e2e/capture_quality.swift \
        -o "$stage/checkout/.build/capture-quality" >"$stage/capture-build.log" 2>&1 \
        || { tail -30 "$stage/capture-build.log"; exit 1; }
    python3 scripts/check_warnings.py "$stage/capture-build.log"
    scripts/package.sh >"$stage/package-build.log" 2>&1 \
        || { tail -80 "$stage/package-build.log"; exit 1; }
    python3 scripts/check_warnings.py "$stage/package-build.log"
    ditto -c -k --keepParent .build/Pathem.app "$stage/checkout/.build/Pathem.app.zip"
    release="$(swift build --build-system native -c release --show-bin-path)"
    cp "$release/pathem-theme-catalog" "$stage/checkout/.build/"
    (cd "$stage/checkout/.build" && shasum -a 256 Pathem.app.zip capture-quality pathem-theme-catalog debug/Pathem >e2e-sha256)
    exit
fi

leg=both
if [[ "${1:-}" == --run-stage ]]; then
    stage="${2:?missing staged checkout}"
    out="$(dirname "$stage")"
    leg="${3:-both}"
    case "$leg" in debug|packaged|both) ;; *) exit 2 ;; esac
else
    out="${1:?usage: scripts/vm_e2e_run.sh OUTDIR}"
    mkdir -p "$out"
    out="$(cd "$out" && pwd)"
    stage="$(mktemp -d "$out/stage.XXXXXXXX")"
    mkdir "$stage/checkout"
    # Copy only tracked source, including the current workbench's changes.
    git ls-files -z | tar -cf - --null -T - | tar -xf - -C "$stage/checkout"
    git rev-parse HEAD >"$out/source-head"
    env -u COMMANDEM_SLOT_DETACH commandem slot run --label pathem-vm-e2e-build -- "$driver" --build-stage "$stage"
fi
test -s "$stage/checkout/.build/e2e-sha256"

vm=pathem-tahoe27-dev
owner="pathem-e2e-$$"
disk="${PATHEM_VM_E2E_DISK:-$HOME/.tart/scratch-gate/gate.img}"
test -f "$disk"
source "${COMMANDEM_VM_GATE_SCRIPT:-$HOME/Code/Commandem/scripts/vm-gate-guard.sh}"
vm_gate_acquire "$vm"
leased=0
boot=""
front_guard=""
cleanup() {
    if [[ -n "$front_guard" ]]; then kill "$front_guard" 2>/dev/null || true; fi
    if [[ -n "$boot" ]]; then tart stop "$vm" || true; wait "$boot" 2>/dev/null || true; fi
    if [[ "$leased" == 1 ]]; then commandem vm lease release "$vm" --owner "$owner"; fi
    vm_gate_release
}
trap cleanup EXIT
test "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -lt 40
test "$(tart list | awk '$NF=="running"{n++} END{print n+0}')" -lt 2
test "$(tart list | awk -v n="$vm" '$2==n{print $NF}')" = stopped
commandem vm lease take "$vm" --owner "$owner" --for-project Pathem --purpose "Prebuilt release E2E" --pid $$ --ttl 1h
leased=1
tart run "$vm" --no-graphics --vnc-experimental --no-clipboard --disk "$disk" >"$out/tart.log" 2>&1 &
boot=$!
(
    while kill -0 "$boot" 2>/dev/null; do
        front="$(lsappinfo front 2>/dev/null || true)"
        owner_pid="$(lsappinfo info -only pid "$front" 2>/dev/null || true)"
        if [[ "$owner_pid" =~ (^|[^0-9])$boot([^0-9]|$) ]]; then
            kill -TERM "$boot"
            exit 1
        fi
        sleep 0.2
    done
) &
front_guard=$!
ip="$(tart ip --wait 120 "$vm")"
key="${PATHEM_VM_SSH_KEY:-$HOME/Library/Application Support/commandem/vm-tahoe27/id_ed25519}"
vssh() {
    ssh -i "$key" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 \
        -o ServerAliveInterval=5 -o ServerAliveCountMax=3 \
        -o StrictHostKeyChecking=accept-new admin@"$ip" "$@"
}
ready=0
for _ in $(seq 1 35); do
    if vssh 'test "$(stat -f %Su /dev/console)" = "$(id -un)" && pgrep -qx Finder && pgrep -qx Dock && diskutil info /Volumes/GateData >/dev/null' </dev/null; then
        ready=1
        break
    fi
    sleep 4
done
test "$ready" = 1 || { echo "Guest desktop or GateData unavailable" >&2; exit 1; }
guest="$(vssh 'mktemp -d /Volumes/GateData/pathem-e2e.XXXXXXXX')"
tar -cf - -C "$stage/checkout" . | vssh "tar -xf - -C '$guest'"
uid="$(vssh id -u)"
vssh "cd '$guest/.build' && cat e2e-sha256 && shasum -c e2e-sha256 && ditto -x -k Pathem.app.zip ."
# The filter is free text: shell-quote it for the remote command line (an empty value
# quotes to '' and keeps the argument position).
only_quoted="$(printf %q "${PATHEM_E2E_ONLY:-}")"
vssh "sudo -n launchctl asuser '$uid' sudo -n -u admin -H /bin/bash -s -- '$guest' '$leg' $only_quoted" <<'GUEST' | tee "$out/guest-e2e.log"
set -uo pipefail
cd "$1" || exit 1
# sudo starts the guest shell without TMPDIR. Pathem rejects config paths
# outside Foundation's per-user temporary directory.
TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" || exit 1
[[ -d "$TMPDIR" && -w "$TMPDIR" ]] || exit 1
export TMPDIR
# Tells the UI suites they run on the VM runner, where a vm-only skip is a failure.
export PATHEM_VM_RUNNER=1
# Optional targeted rerun: only e2e scenarios whose name contains this text.
[[ -z "${3:-}" ]] || export PATHEM_E2E_ONLY="$3"
debug=0
packaged=0
if [[ "$2" != debug ]]; then
    env PATHEM_E2E_PREBUILT_APP="$PWD/.build/Pathem.app" \
        PATHEM_E2E_PREBUILT_CATALOG="$PWD/.build/pathem-theme-catalog" \
        test/e2e/run.sh --packaged || packaged=$?
fi
if [[ "$2" != packaged ]]; then
    env PATHEM_E2E_PREBUILT_BIN="$PWD/.build/debug/Pathem" \
        PATHEM_E2E_PREBUILT_CAPTURE_CHECKER="$PWD/.build/capture-quality" \
        test/e2e/run.sh || debug=$?
fi
printf 'E2E selection: %s; exits: debug=%s packaged=%s\n' "$2" "$debug" "$packaged"
[[ "$debug" == 0 && "$packaged" == 0 ]]
GUEST
