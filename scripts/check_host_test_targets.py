#!/usr/bin/env python3
"""Static check: no test target that the host `swift test` runs may link or import the app.

Why: the pre-commit `swift test` hook runs on the owner's desktop. A test target that depends on
the `Pathem` executable target (a @testable import of the whole AppKit app), or that imports
AppKit/Cocoa/SwiftUI, can create windows, activate apps or hand URLs to LaunchServices inside the
host test process. Those tests belong in the macOS VM only. This check reads Package.swift and fails
for any test target that:
  - depends on the app target, directly or through local targets, or
  - has a source file importing AppKit, Cocoa, SwiftUI or the app module,
unless the target is named in one of two explicit lists in test/host_test_policy.json:
  vm_only        never run on the host; the hook passes `--skip <name>` for each (reason required)
  host_appkit_ok imports AppKit but is audited as headless on the host (reason required)

usage: scripts/check_host_test_targets.py [--root DIR] [--print-skip-args]
exit 0 clean, 1 findings. --print-skip-args prints `--skip A --skip B` for the vm_only list.
"""
import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
APP_TARGET = "Pathem"
POLICY = "test/host_test_policy.json"
IMPORT = re.compile(
    r"^\s*(?:@testable\s+|@preconcurrency\s+)?import\s+(AppKit|Cocoa|SwiftUI|Pathem)\b", re.M
)


def mask(text):
    """Blank comments and string literals so Package.swift parsing ignores them."""
    text = re.sub(r"/\*.*?\*/", lambda m: " " * len(m.group()), text, flags=re.S)
    text = re.sub(r"//[^\n]*", lambda m: " " * len(m.group()), text)
    return text


def balanced(text, open_idx):
    depth = 0
    for i in range(open_idx, len(text)):
        if text[i] == "(":
            depth += 1
        elif text[i] == ")":
            depth -= 1
            if depth == 0:
                return text[open_idx + 1 : i]
    raise ValueError("unbalanced parentheses in Package.swift")


KIND = re.compile(r"\.(testTarget|executableTarget|target)\s*\(")


def parse_targets(text):
    """Return {name: {kind, deps:[names], path}} for every target in a Package.swift."""
    clean = mask(text)
    out = {}
    for m in KIND.finditer(clean):
        body = balanced(clean, m.end() - 1)
        name = re.search(r'name:\s*"([^"]+)"', body)
        if not name:
            continue
        deps = []
        dm = re.search(r"dependencies:\s*\[", body)
        if dm:
            start = dm.end() - 1
            depth = 0
            for i in range(start, len(body)):
                depth += {"[": 1, "]": -1}.get(body[i], 0)
                if depth == 0:
                    deps = re.findall(r'"([^"]+)"', body[start : i + 1])
                    break
        path = re.search(r'path:\s*"([^"]+)"', body)
        out[name.group(1)] = {
            "kind": m.group(1),
            "deps": deps,
            "path": path.group(1) if path else None,
        }
    return out


def reaches_app(name, targets, seen=None):
    seen = seen if seen is not None else set()
    if name == APP_TARGET:
        return True
    if name in seen or name not in targets:
        return False
    seen.add(name)
    return any(reaches_app(d, targets, seen) for d in targets[name]["deps"])


def source_imports(root, name, info):
    base = root / (info["path"] or f"Tests/{name}")
    found = set()
    for f in sorted(base.rglob("*.swift")) if base.is_dir() else []:
        found.update(IMPORT.findall(mask(f.read_text(errors="replace"))))
    return found


def load_policy(root):
    p = root / POLICY
    data = json.loads(p.read_text()) if p.exists() else {}
    return data.get("vm_only", {}), data.get("host_appkit_ok", {})


def check(root):
    targets = parse_targets((root / "Package.swift").read_text())
    vm_only, appkit_ok = load_policy(root)
    problems, warnings = [], []
    for table in (vm_only, appkit_ok):
        for n, reason in table.items():
            if not str(reason).strip():
                problems.append(f"{POLICY}: '{n}' needs a reason")
    for name, info in targets.items():
        if info["kind"] != "testTarget" or name in vm_only:
            continue
        if reaches_app(name, targets):
            problems.append(
                f"{name}: depends on the '{APP_TARGET}' app target; it would run the app inside "
                f"the host test process. Add it to vm_only in {POLICY} (VM-only) or drop the dependency."
            )
        imps = source_imports(root, name, info)
        if imps and name not in appkit_ok:
            problems.append(
                f"{name}: imports {', '.join(sorted(imps))}; AppKit tests can open windows on the "
                f"host. Add it to vm_only (or host_appkit_ok with an audited reason) in {POLICY}."
            )
    for name in list(vm_only) + list(appkit_ok):
        if targets.get(name, {}).get("kind") != "testTarget":
            warnings.append(f"{POLICY}: '{name}' is not a test target in Package.swift (stale or not merged yet)")
    return problems, warnings, sorted(vm_only)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", type=pathlib.Path, default=ROOT)
    ap.add_argument("--print-skip-args", action="store_true")
    args = ap.parse_args()
    problems, warnings, vm = check(args.root)
    if args.print_skip_args:
        print(" ".join(f"--skip {n}" for n in vm))
        return 0
    for w in warnings:
        print(f"warning: {w}", file=sys.stderr)
    for p in problems:
        print(f"FAIL: {p}")
    if problems:
        return 1
    print("host test targets: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
