#!/usr/bin/env python3
"""Static check: no bare app-activation or key-window call in Sources/Pathem outside an allowlist.

Why: the no-activate test mode (PATHEM_NO_ACTIVATE=1, see AutomationActivation.swift) only holds
if every activation and key-window request that automation or a test launch can reach goes through
AutomationActivation.activate / NSWindow.presentForAutomation. One bare `app.activate(...)` at
launch defeated the mode once. This check is lexical and conservative: any call of these shapes
that is not the wrapper must be listed in ALLOWLIST with a reason, as an exact per-file count.

Shapes flagged (comments and string literals are masked first):
  activate   NSApp.activate(, app.activate(, NSApplication.shared.activate(, any receiver.activate(
             whose arguments name ignoringOtherApps/from/options. NSLayoutConstraint.activate and
             unrelated `activate()` methods are not activation calls and are ignored.
  key        makeKeyAndOrderFront(, makeKey(, makeKeyWindow, orderFront(, orderFrontRegardless(

AutomationActivation.swift is the one place the real calls live and is exempt.

Both directions fail: a call count above the allowlist (new bare call) and a count below it (stale
entry, tighten it), so the list cannot silently rot.

usage: scripts/check_activation_calls.py [--root DIR]    exit 0 clean, 1 findings
"""
import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
WRAPPER_FILE = "AutomationActivation.swift"

ACTIVATE = re.compile(
    r"(?<![\w.])(?:NSApp|NSApplication\.shared|app|application|NSRunningApplication\.current)"
    r"\s*\.\s*activate\s*\("
    r"|\.\s*activate\s*\(\s*(?:ignoringOtherApps|from|options)\b"
    r"|\bactivateIgnoringOtherApps\b"
)
KEY = re.compile(
    r"\bmakeKeyAndOrderFront\s*\(|\bmakeKey\s*\(|\bmakeKeyWindow\b"
    r"|\borderFrontRegardless\s*\(|\borderFront\s*\("
)

# Product UI that the user opens (menus, shortcuts, buttons), pinned by test/transient_inventory.json.
# These make a window key inside an app the user already activated; none calls activate itself.
USER_PANEL = "user-opened product panel (pinned by transient_inventory); user already active"
# User-opened window whose same code path already calls AutomationActivation.activate.
WRAPPED = "user-opened window; activation in the same path goes through AutomationActivation"
# (file, kind): (count, reason). Anything not listed must use the wrapper.
ALLOWLIST = {
    ("Sources/Pathem/ACLEditorController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/AICommandBar.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/ArchiveContentsController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/AutomationRulesController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/BatchCreateController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/BatchRenameController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/BrowserViewController+ExternalOpen.swift", "key"): (3, WRAPPED),
    ("Sources/Pathem/BrowserViewController+QuickLook.swift", "key"): (1, 'shared QLPreviewPanel toggled by the user Space key; no activate'),
    ("Sources/Pathem/ChangelogWindowController.swift", "key"): (1, WRAPPED),
    ("Sources/Pathem/CleanupController.swift", "key"): (2, USER_PANEL),
    ("Sources/Pathem/ClipboardViewerController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/CommandPalette.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/CommitController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/ConnectionsController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/CropController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/DiffViewerController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/DockMenu.swift", "key"): (3, WRAPPED),
    ("Sources/Pathem/DuplicatesController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/ExternalCommandOutputController.swift", "key"): (3, USER_PANEL),
    ("Sources/Pathem/ExternalCommandsController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/FindInFilesController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/FullDiskAccessGuide.swift", "key"): (2, 'first-run permission guide the user dismisses; no activate'),
    ("Sources/Pathem/GlobalSearchController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/InfoInspectorController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/MarkupController.swift", "key"): (1, WRAPPED),
    ("Sources/Pathem/MetadataEditorController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/PhotosBrowserController.swift", "key"): (1, WRAPPED),
    ("Sources/Pathem/ProcessViewerController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/SettingsWindowController.swift", "key"): (2, USER_PANEL),
    ("Sources/Pathem/SidebarController.swift", "key"): (1, 'restores key window after a user selection inside the already-active app; no activate'),
    ("Sources/Pathem/SizeBrowserController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/SlideshowController.swift", "key"): (1, WRAPPED),
    ("Sources/Pathem/TabSwitcher.swift", "key"): (1, 'non-key HUD panel (orderFront, not key) shown from the user tab-switch shortcut'),
    ("Sources/Pathem/TemplatesController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/TorrentFilesController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/TorrentsWindowController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/TransferProgress.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/TransferQueueController.swift", "key"): (2, USER_PANEL),
    ("Sources/Pathem/TransientSurfaceSample.swift", "key"): (1, 'UI-test harness injects a non-key stray window; orderFront never activates the app'),
    ("Sources/Pathem/TrimController.swift", "key"): (1, WRAPPED),
    ("Sources/Pathem/UndoHistoryController.swift", "key"): (1, USER_PANEL),
    ("Sources/Pathem/XattrController.swift", "key"): (1, USER_PANEL),
}


def mask(source):
    """Blank comments and string literal contents, keeping offsets and newlines."""
    out = list(source)

    def blank(a, b):
        for n in range(a, b):
            if source[n] != "\n":
                out[n] = " "

    for m in re.finditer(r"/\*.*?\*/", source, re.S):
        blank(m.start(), m.end())
    for m in re.finditer(r'"""(?:\\.|[^\\])*?"""', source, re.S):
        blank(m.start(), m.end())
    for m in re.finditer(r'"(?:\\.|[^"\\\n])*"', source):
        blank(m.start(), m.end())
    for m in re.finditer(r"//[^\n]*", source):
        blank(m.start(), m.end())
    return "".join(out)


def scan(root):
    """Return {(relative file, kind): [line numbers]} for every flagged call."""
    found = {}
    for path in sorted((root / "Sources/Pathem").rglob("*.swift")):
        if path.name == WRAPPER_FILE:
            continue
        rel = str(path.relative_to(root))
        masked = mask(path.read_text(encoding="utf-8", errors="replace"))
        for number, line in enumerate(masked.splitlines(), 1):
            if ACTIVATE.search(line):
                found.setdefault((rel, "activate"), []).append(number)
            if KEY.search(line):
                found.setdefault((rel, "key"), []).append(number)
    return found


def check(root, allowlist):
    problems = []
    found = scan(root)
    for key, lines in sorted(found.items()):
        allowed = allowlist.get(key, (0, ""))[0]
        if len(lines) > allowed:
            problems.append(
                f"{key[0]}: {len(lines)} bare {key[1]} call(s) at line(s) "
                f"{', '.join(map(str, lines))}, allowlist has {allowed}. Route through "
                f"AutomationActivation.activate / presentForAutomation, or allowlist with a reason."
            )
    for key, (count, _reason) in sorted(allowlist.items()):
        have = len(found.get(key, []))
        if have < count:
            problems.append(f"{key[0]}: allowlist says {count} {key[1]} call(s) but found {have}; tighten it.")
    return problems


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(ROOT))
    args = parser.parse_args()
    problems = check(pathlib.Path(args.root), ALLOWLIST)
    for p in problems:
        print("FAIL", p)
    if problems:
        return 1
    print(f"activation-calls: OK ({sum(c for c, _ in ALLOWLIST.values())} allowlisted, rest via AutomationActivation)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
