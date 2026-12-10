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


def findings(root):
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
        print("Activity inventory PASS (archives, commands, drag menu, apps, selection transforms, shelf, item creation, transfers, and Trash)")
    return bool(problems)


if __name__ == "__main__":
    raise SystemExit(main())
