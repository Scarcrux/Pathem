#!/bin/sh
# Offscreen check for the frozen Name column (Mission 69): builds a real NSTableView in an
# NSScrollView with no NSApplication and no window, scrolls it sideways and asserts the pinned
# cell and header stay put. Host-safe. Also runs two known-bad controls that MUST fail, so the
# check is never trusted unless it has been seen red.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cp "$root/Sources/Pathem/FrozenNameColumn.swift" "$out/FrozenNameColumn.swift"
cp "$root/test/frozen_column/main.swift" "$out/main.swift"
swiftc -o "$out/check" "$out/FrozenNameColumn.swift" "$out/main.swift"
"$out/check"
for plant in unpin noshield; do
  if "$out/check" --plant "$plant" >/dev/null 2>&1; then
    echo "CONTROL FAILED: planted '$plant' did not turn the check red" >&2
    exit 1
  fi
  echo "control '$plant' correctly red"
done
