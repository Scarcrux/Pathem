#!/usr/bin/env python3
"""Decide whether the frontmost app is the test process, for scripts/ui_test_quiet.sh.

Identity is the process, never a name: the frontmost app counts as a steal only if its pid is the
pid the script launched or one of that pid's descendants, or its executable path is exactly the
built binary under test. Display name and bundle id are deliberately ignored: an installed
/Applications/Pathem.app that the owner is using has the same name and bundle id as the build under
test and must not count as a steal.

Verdicts: steal, other, unknown. "unknown" (empty output, no pid and no executable path could be
parsed) is INCONCLUSIVE for the caller, never a pass.

CLI (used by the shell script, one sample per call):
  quiet_focus_match.py sample ROOT_PID BINARY_PATH     prints steal|other|unknown
The pure functions below take text, so tests feed canned lsappinfo and ps output.
"""
import os
import re
import subprocess
import sys

PID = re.compile(r'(?i)"?\bpid"?\s*=\s*(\d+)')
EXEC_PATH = re.compile(r'(?i)"?\bexecutable ?path"?\s*=\s*"([^"]*)"')


def parse_front(text):
    """Return (pid or None, executable path or None) from `lsappinfo info` text."""
    pid = PID.search(text or "")
    path = EXEC_PATH.search(text or "")
    return (int(pid.group(1)) if pid else None, path.group(1) if path else None)


def descendants(root_pid, ps_text):
    """Set of root_pid plus every descendant, from `ps -axo pid=,ppid=` text."""
    children = {}
    for line in ps_text.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():
            children.setdefault(int(parts[1]), []).append(int(parts[0]))
    tree, todo = {root_pid}, [root_pid]
    while todo:
        for child in children.get(todo.pop(), []):
            if child not in tree:
                tree.add(child)
                todo.append(child)
    return tree


def classify(front_text, tree, binary_path):
    pid, path = parse_front(front_text)
    if pid is None and path is None:
        return "unknown"
    if pid is not None and pid in tree:
        return "steal"
    if path is not None and os.path.realpath(path) == os.path.realpath(binary_path):
        return "steal"
    return "other"


def sample(root_pid, binary_path):
    front = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    front = front.rstrip(":")  # newer lsappinfo rejects the trailing colon it prints itself
    if not front:
        return "unknown"
    info = subprocess.run(
        ["lsappinfo", "info", "-only", "pid", "-only", "executablepath", front],
        capture_output=True, text=True).stdout
    ps = subprocess.run(["ps", "-axo", "pid=,ppid="], capture_output=True, text=True).stdout
    return classify(info, descendants(root_pid, ps), binary_path)


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "sample":
        print(sample(int(sys.argv[2]), sys.argv[3]))
    else:
        sys.exit(__doc__)
