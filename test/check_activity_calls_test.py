import subprocess
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CHECKER = ROOT / "scripts/check_activity_calls.py"


class ActivityInventoryTests(unittest.TestCase):
    def test_new_unlogged_mutation_fails_and_logging_clears_it(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "Sources/Pathem"
            source.mkdir(parents=True)
            for surface in ("CommandSurfaces", "GitAndApps", "MediaTools", "Rename", "SelectionInspection", "SelectionTransforms", "Shelf", "ItemCreation", "Transfers", "TrashLedger"):
                (source / f"BrowserViewController+{surface}.swift").touch()
            drop_menu = source / "BrowserViewController+DropMenu.swift"
            archive = source / "BrowserViewController+Archives.swift"
            archive.touch()
            drop_menu.write_text("""extension BrowserViewController {
    func delegated() {
        dropFiles(items, move: true, into: folder)
    }

    @objc private func addedCommand() {
        try FileOperations.makeFolder(in: folder)
    }
}
""")

            def check():
                return subprocess.run(
                    [sys.executable, str(CHECKER), "--root", str(root)],
                    capture_output=True, text=True, check=False,
                )

            red = check()
            self.assertEqual(red.returncode, 1)
            self.assertIn("addedCommand mutates files without recording activity", red.stdout)
            self.assertNotIn("delegated", red.stdout)
            original = drop_menu.read_text()
            for placeholder in (
                '// Self.recordActivity("create", sources: [], completed: 1)',
                '/* Self.recordActivity("create", sources: [], completed: 1) */',
                'let example = "Self.recordActivity("',
            ):
                with self.subTest(placeholder=placeholder):
                    drop_menu.write_text(original.replace(
                        "        try FileOperations.makeFolder(in: folder)",
                        f"        try FileOperations.makeFolder(in: folder)\n        {placeholder}",
                    ))
                    omitted = check()
                    self.assertEqual(omitted.returncode, 1, omitted.stdout + omitted.stderr)
                    self.assertIn("addedCommand mutates files without recording activity", omitted.stdout)
            drop_menu.write_text(original)
            drop_menu.write_text(drop_menu.read_text().replace(
                "        try FileOperations.makeFolder(in: folder)",
                '        try FileOperations.makeFolder(in: folder)\n'
                '        Self.recordActivity("create", sources: [], completed: 1)',
            ))
            green = check()
            self.assertEqual(green.returncode, 0, green.stdout + green.stderr)

            drop_menu.write_text(original.replace(
                "FileOperations.makeFolder(in: folder)",
                "FileOperations.copy(urls: items, into: folder)",
            ))
            copy_red = check()
            self.assertEqual(copy_red.returncode, 1, copy_red.stdout + copy_red.stderr)
            self.assertIn("addedCommand mutates files without recording activity", copy_red.stdout)

            for call in (
                "fm.copyItem",
                "FileManager.default.copyItem",
                "fm\n            .moveItem",
                "FileManager.default.createDirectory",
            ):
                with self.subTest(file_manager_call=call):
                    drop_menu.write_text(original.replace(
                        "FileOperations.makeFolder(in: folder)",
                        f"{call}(at: input, to: output)",
                    ))
                    result = check()
                    self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                    self.assertIn("addedCommand mutates files without recording activity", result.stdout)

            drop_menu.write_text("")
            for call in ("compressKeepingBoth", "extract", "extractHere", "repack"):
                with self.subTest(archive_call=call):
                    archive.write_text(
                        f"    func archiveCommand() {{\n        try Archiver.{call}(input)\n    }}\n"
                    )
                    result = check()
                    self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                    self.assertIn("archiveCommand mutates files without recording activity", result.stdout)


    def test_named_caller_outside_the_browser_must_log(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "Sources/Pathem"
            source.mkdir(parents=True)
            for surface in ("Archives", "CommandSurfaces", "DropMenu", "GitAndApps", "MediaTools", "Rename", "SelectionInspection", "SelectionTransforms", "Shelf", "ItemCreation", "Transfers", "TrashLedger"):
                (source / f"BrowserViewController+{surface}.swift").touch()
            cleanup = source / "CleanupController.swift"
            body = "final class C {\n    @objc private func trashChecked() {\n        %s\n    }\n    private func finishDeleteNow() {\n        recordActivity(\"x\")\n    }\n}\n"

            def check():
                return subprocess.run(
                    [sys.executable, str(CHECKER), "--root", str(root)],
                    capture_output=True, text=True, check=False,
                )

            cleanup.write_text(body % "// recordActivity(")
            red = check()
            self.assertEqual(red.returncode, 1, red.stdout + red.stderr)
            self.assertIn("trashChecked changes files", red.stdout)
            cleanup.write_text(body % 'BrowserViewController.recordActivity("trash")')
            self.assertEqual(check().returncode, 0)


if __name__ == "__main__":
    unittest.main()
