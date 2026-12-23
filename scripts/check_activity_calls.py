#!/usr/bin/env python3
"""Require an activity entry for direct mutations in audited browser extensions."""

import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "test"))
from transient_inventory import mask

SOURCES = ("Archives", "CommandSurfaces", "DropMenu", "GitAndApps", "MediaTools", "Rename", "SelectionInspection", "SelectionTransforms", "Shelf", "ItemCreation", "Transfers", "TrashLedger")
MUTATION = re.compile(
    r"\b(?:FileOperations\.(?:makeFolder|makeFile|copy|move|makeLinks|duplicate|rename|undo|redo|trash|untrash)"
    r"|BatchRename\.perform|BatchCreate\.create|BulkAttributes\.apply|Backup\.(?:backup|offload)|DiskImage\.createEncrypted|MediaConverter\.convert|FileSplitter\.(?:split|merge)|template\.instantiate"
    r"|Archiver\.(?:compressItems|compressKeepingBoth|extract|extractHere|repack)"
    r"|Self\.buildPDF|ImageConverter\.rotate"
    r"|(?:fm|FileManager\s*\.\s*default)\s*\.\s*(?:copyItem|createDirectory|trashItem|moveItem|removeItem))\s*\("
)
DECLARATION = re.compile(r"^    (?:@objc )?(?:private )?func (\w+)\(", re.MULTILINE)

# Flows outside the browser extensions that change user files. Each named function must
# log, whether or not it calls a mutation the pattern above knows.
CALLERS = (
    ("CleanupController.swift", "trashChecked"),
    ("CleanupController.swift", "finishDeleteNow"),
    ("DownloadSuggestionsController.swift", "apply"),
    ("AutomationManager.swift", "logActivity"),
    ("MetadataEditorController.swift", "applyClicked"),
)
ANY_FUNC = re.compile(r"^    (?:[@\w()]+ )*func (\w+)\(", re.MULTILINE)


def caller_findings(root):
    for name, function in CALLERS:
        source = root / "Sources/Pathem" / name
        if not source.exists():
            continue
        text = mask(source.read_text())
        declarations = list(ANY_FUNC.finditer(text))
        bodies = [
            text[d.end():declarations[i + 1].start() if i + 1 < len(declarations) else len(text)]
            for i, d in enumerate(declarations) if d[1] == function
        ]
        if not any(re.search(r"\brecordActivity\(", body) for body in bodies):
            yield f"{name}: {function} changes files without recording activity"


def findings(root):
    yield from caller_findings(root)
    for surface in SOURCES:
        source = root / f"Sources/Pathem/BrowserViewController+{surface}.swift"
        text = mask(source.read_text())
        declarations = list(DECLARATION.finditer(text))
        for index, declaration in enumerate(declarations):
            end = declarations[index + 1].start() if index + 1 < len(declarations) else len(text)
            body = text[declaration.end():end]
            # Local trash combines ordinary and elevated results before recording once.
            if surface == "TrashLedger" and declaration[1] == "performLocalTrash":
                if "finishLocalTrash(urls, result:" in body:
                    continue
            if MUTATION.search(body) and not re.search(r"\bSelf\.recordActivity\(", body):
                yield f"{source.name}: {declaration[1]} mutates files without recording activity"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    problems = list(findings(parser.parse_args().root))
    for problem in problems:
        print(problem)
    if not problems:
        print("Activity inventory PASS (archives, commands, drag menu, apps, selection transforms, shelf, item creation, transfers, Trash, cleanup, suggestions, automation, and metadata)")
    return bool(problems)


if __name__ == "__main__":
    raise SystemExit(main())
