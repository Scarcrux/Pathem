#!/usr/bin/env python3
"""Tests for scripts/check_activation_calls.py on synthetic source trees (no app launch)."""
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import check_activation_calls as c  # noqa: E402


def tree(files):
    tmp = tempfile.TemporaryDirectory()
    base = pathlib.Path(tmp.name) / "Sources/Pathem"
    base.mkdir(parents=True)
    for name, text in files.items():
        (base / name).write_text(text)
    return tmp, pathlib.Path(tmp.name)


def problems(files, allow=None):
    tmp, root = tree(files)
    with tmp:
        return c.check(root, allow or {})


class ActivationCheck(unittest.TestCase):
    def test_bare_launch_activate_is_red(self):
        self.assertTrue(problems({"PathemApp.swift": "app.activate(ignoringOtherApps: true)\n"}))

    def test_nsapp_activate_is_red(self):
        self.assertTrue(problems({"A.swift": "NSApp.activate(ignoringOtherApps: true)\n"}))

    def test_any_receiver_with_ignoringOtherApps_is_red(self):
        self.assertTrue(problems({"A.swift": "NSRunningApplication.current.activate(options: [])\n"}))
        self.assertTrue(problems({"A.swift": "thing.activate(ignoringOtherApps: true)\n"}))

    def test_key_window_calls_are_red(self):
        for call in ["w.makeKeyAndOrderFront(nil)", "w.makeKey()", "w.makeKeyWindow()",
                     "w.orderFront(nil)", "w.orderFrontRegardless()"]:
            with self.subTest(call=call):
                self.assertTrue(problems({"A.swift": call + "\n"}))

    def test_wrapper_calls_are_green(self):
        src = "AutomationActivation.activate(app)\nwindow.presentForAutomation()\n"
        self.assertEqual(problems({"PathemApp.swift": src}), [])

    def test_wrapper_file_is_exempt(self):
        src = "app.activate(ignoringOtherApps: true)\nwindow.makeKeyAndOrderFront(nil)\n"
        self.assertEqual(problems({"AutomationActivation.swift": src}), [])

    def test_layout_constraint_and_unrelated_activate_are_green(self):
        src = "NSLayoutConstraint.activate([a])\ndrawer.activate()\nfunc activate() {}\n"
        self.assertEqual(problems({"A.swift": src}), [])

    def test_comments_and_strings_are_ignored(self):
        src = ('// app.activate(ignoringOtherApps: true)\n/* w.makeKey() */\n'
               'let s = "w.makeKeyAndOrderFront(nil)"\n')
        self.assertEqual(problems({"A.swift": src}), [])

    def test_allowlist_covers_exact_count_only(self):
        src = "w.makeKeyAndOrderFront(nil)\n"
        key = ("Sources/Pathem/A.swift", "key")
        self.assertEqual(problems({"A.swift": src}, {key: (1, "reason")}), [])
        two = src * 2
        self.assertTrue(problems({"A.swift": two}, {key: (1, "reason")}))

    def test_stale_allowlist_entry_is_red(self):
        key = ("Sources/Pathem/A.swift", "key")
        self.assertTrue(problems({"A.swift": "let x = 1\n"}, {key: (1, "reason")}))

    def test_real_tree_is_green(self):
        result = subprocess.run([sys.executable, str(ROOT / "scripts/check_activation_calls.py")],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout)


if __name__ == "__main__":
    unittest.main()
