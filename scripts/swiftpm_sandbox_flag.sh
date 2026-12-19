#!/usr/bin/env bash
# Print the SwiftPM flag a hook needs to run here, or nothing.
#
# SwiftPM compiles Package.swift inside its own sandbox-exec sandbox. When the
# hook already runs inside an outer sandbox (an agent chat's Seatbelt profile),
# macOS refuses the nested sandbox_apply and every swift build/test fails with
# "sandbox_apply: Operation not permitted". In that case only, print
# --disable-sandbox and a one-line disclosure on stderr. Outside a sandbox,
# print nothing, so SwiftPM keeps its own sandbox.
#
# PATHEM_SANDBOX_PROBE overrides the probe command (tests only).
set -u
probe=${PATHEM_SANDBOX_PROBE:-}
if [[ -n "$probe" ]]; then
    "$probe" >/dev/null 2>&1
else
    sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1
fi
if [[ $? -ne 0 ]]; then
    echo "swift-test: outer sandbox detected (nested sandbox_apply refused); running SwiftPM with --disable-sandbox" >&2
    echo "--disable-sandbox"
fi
