#!/usr/bin/env python3
"""Static audit: the Finder-parity file actions appear in every contextual surface (Mission 53.10).

For each required command id it checks three surfaces, by source:
  * the right-click menu's default entries (FileContextMenu.defaultEntries),
  * the command registry (palette and shortcuts: add("id", ...)),
  * the application File menu (PathemApp: a commandItem / "id" reference).
And that the ids which act on a selection are listed in selectionOnlyEntries, so the empty-space
menu hides them instead of showing them greyed out. Services is checked as the "@services" token.
Run against a fixture tree by passing --root; the self-test builds one with a gap and requires red.

usage: scripts/check_context_surfaces.py [--root DIR] [--self-test]
"""
import argparse
import pathlib
import re
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
# id -> whether it needs a selection (and so must be in selectionOnlyEntries)
REQUIRED = {
    'files.compress': True,
    'files.compress7z': True,
    'view.quickLook': True,
    'files.makeAlias': True,
    'files.showOriginal': True,
    'files.showPackageContents': True,
    'files.download': False,   # shown by the iCloud rule (CloudItemActions), not by selection alone
    'files.offload': False,
}
SOURCES = pathlib.Path('Sources/Pathem')


def block(text, start_marker, end_marker):
    a = text.index(start_marker)
    return text[a:text.index(end_marker, a)]


def audit(root):
    src = pathlib.Path(root) / SOURCES
    menu = (src / 'FileContextMenu.swift').read_text()
    registry = (src / 'BrowserViewController+CommandRegistry.swift').read_text()
    app = (src / 'PathemApp.swift').read_text()
    app_commands = set(re.findall(
        r'^\s*(?:\w+\.addItem\()?commandItem\("[^"\n]*",\s*"([^"\n]+)"',
        app, re.MULTILINE,
    ))
    entries = block(menu, 'static let defaultEntries', 'private static let viewCommands')
    selection_only = block(menu, 'selectionOnlyEntries: Set<String> = [', ']\n')
    problems = []
    for cid, needs_selection in REQUIRED.items():
        quoted = '"%s"' % cid
        if quoted not in entries:
            problems.append('%s missing from the right-click menu entries' % cid)
        if not re.search(r'add\(\s*' + re.escape(quoted), registry):
            problems.append('%s missing from the command registry' % cid)
        if cid not in app_commands:
            problems.append('%s missing from the application menus' % cid)
        if needs_selection and quoted not in selection_only:
            problems.append('%s acts on a selection but is not hidden in the empty-space menu' % cid)
    if '"@services"' not in entries:
        problems.append('Services (@services) missing from the right-click menu entries')
    return problems


def self_test():
    """A copy of the real sources with one id removed from each surface must go red each time."""
    failed = 0
    base = {name: (ROOT / SOURCES / name).read_text() for name in
            ['FileContextMenu.swift', 'BrowserViewController+CommandRegistry.swift', 'PathemApp.swift']}
    if audit(ROOT):
        print('SELF-TEST FAIL real tree already red: %s' % audit(ROOT))
        return 1
    cases = [
        ('PathemApp.swift',
         'fileMenu.addItem(commandItem("Show Package Contents", "files.showPackageContents"))',
         '// Omitted menu item: "files.showPackageContents"',
         'application menu item removed with command ID left in a comment'),
        ('FileContextMenu.swift', '"files.makeAlias", "files.copy", "files.copyPath"', '"files.copy", "files.copyPath"', 'right-click entry removed'),
        ('FileContextMenu.swift', '"files.makeAlias", "files.copy", "files.cut"', '"files.copy", "files.cut"', 'selection-only entry removed'),
        ('BrowserViewController+CommandRegistry.swift', '"files.compress7z", L("bvc.cmd', '"files.compress7zX", L("bvc.cmd', 'registry entry renamed'),
        ('FileContextMenu.swift', '"@services",\n    ]', ']', 'Services removed'),
    ]
    for name, old, new, label in cases:
        with tempfile.TemporaryDirectory() as d:
            target = pathlib.Path(d) / SOURCES
            target.mkdir(parents=True)
            for n, text in base.items():
                (target / n).write_text(text)
            mutated = base[name]
            if old not in mutated:
                print('SELF-TEST FAIL fixture anchor not found: %s' % label)
                failed += 1
                continue
            (target / name).write_text(mutated.replace(old, new, 1))
            problems = audit(d)
            if problems:
                print('CONTROL red as required: %s (%d finding(s))' % (label, len(problems)))
            else:
                print('CONTROL NOT RED: %s' % label)
                failed += 1
    return 1 if failed else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', default=str(ROOT))
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        status = self_test()
        print('RESULT: %s' % ('FAIL' if status else 'PASS'))
        return status
    problems = audit(args.root)
    for p in problems:
        print('FAIL ' + p)
    print('RESULT: %s' % ('FAIL (%d)' % len(problems) if problems else 'PASS'))
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
