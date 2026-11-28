#!/usr/bin/env python3
"""Matcher tests on canned lsappinfo and ps output. Never launches Pathem."""
import pathlib
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import quiet_focus_match as m  # noqa: E402

BIN = "/work/repo/.build/debug/Pathem"
OWNER = "/Applications/Pathem.app/Contents/MacOS/Pathem"

# macOS 15 shape: key="value" pairs.
KV = '"pid"=%d\n"executablepath"="%s"\n'
# Newer shape: free-form line plus indented attributes.
FREE = ('"Pathem" ASN:0x0-0x6f06f: (in front) \n    bundleID="com.scarcrux.pathem"\n'
        '    bundle path="/x"\n    executable path="%s"\n'
        '    pid = %d !cgsConnection !signalled type=[ NULL ]  Arch=!!none \n')
NULLS = ('[ NULL ]  ASN:0x0-0x6f06f: (in front) \n    bundleID=[ NULL ] \n'
         '    executable path="%s"\n    pid = %d !cgsConnection\n')
PS = "  100 1\n  200 100\n  300 200\n  400 1\n  500 400\n"
TREE = m.descendants(100, PS)


class Matcher(unittest.TestCase):
    def test_descendants_walks_the_tree(self):
        self.assertEqual(TREE, {100, 200, 300})

    def test_launched_pid_is_a_steal_kv_and_freeform(self):
        self.assertEqual(m.classify(KV % (100, BIN), TREE, BIN), "steal")
        self.assertEqual(m.classify(FREE % (BIN, 100), TREE, BIN), "steal")

    def test_descendant_pid_is_a_steal(self):
        self.assertEqual(m.classify(FREE % ("/some/helper", 300), TREE, BIN), "steal")

    def test_exact_binary_path_is_a_steal_even_with_another_pid(self):
        self.assertEqual(m.classify(FREE % (BIN, 999), TREE, BIN), "steal")

    def test_owners_installed_pathem_is_not_a_steal(self):
        # Same display name and bundle id as the build under test, different pid and path.
        self.assertEqual(m.classify(FREE % (OWNER, 777), TREE, BIN), "other")
        self.assertEqual(m.classify(KV % (777, OWNER), TREE, BIN), "other")

    def test_other_app_is_not_a_steal(self):
        mail = "/System/Applications/Mail.app/Contents/MacOS/Mail"
        self.assertEqual(m.classify(NULLS % (mail, 20354), TREE, BIN), "other")

    def test_sibling_tree_pid_is_not_a_steal(self):
        self.assertEqual(m.classify(KV % (500, "/other/tool"), TREE, BIN), "other")

    def test_pid_only_and_path_only_still_identify(self):
        self.assertEqual(m.classify("pid = 200 x", TREE, BIN), "steal")
        self.assertEqual(m.classify("pid = 888 x", TREE, BIN), "other")
        self.assertEqual(m.classify('executable path="%s"' % OWNER, TREE, BIN), "other")

    def test_empty_or_unparseable_is_unknown_never_pass(self):
        for text in ["", "   \n", None, "garbage with no fields", "[ NULL ] ASN:0x0-0x1:"]:
            with self.subTest(text=text):
                self.assertEqual(m.classify(text, TREE, BIN), "unknown")


if __name__ == "__main__":
    unittest.main()
