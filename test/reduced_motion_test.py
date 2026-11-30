"""Controls for the reduced-motion guard: it must fail an unguarded animation."""
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'scripts'))
import check_reduced_motion as g


def scan(files):
    with tempfile.TemporaryDirectory() as d:
        root = pathlib.Path(d)
        for name, text in files.items():
            (root / name).write_text(text)
        return g.scan(root)


class GuardTests(unittest.TestCase):
    def test_no_animation_is_clean(self):
        self.assertEqual(scan({'a.swift': 'let x = 1\n'}), ([], []))

    def test_unguarded_animator_is_red(self):
        bad, _ = scan({'a.swift': 'view.animator().alphaValue = 0\n'})
        self.assertEqual(len(bad), 1)

    def test_unguarded_core_animation_is_red(self):
        bad, _ = scan({'a.swift': 'let a = CABasicAnimation(keyPath: "x")\n'})
        self.assertEqual(len(bad), 1)

    def test_unguarded_swiftui_animation_is_red(self):
        bad, _ = scan({'a.swift': 'withAnimation { open.toggle() }\n'})
        self.assertEqual(len(bad), 1)

    def test_guarded_file_is_listed_but_green(self):
        text = ('if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {\n'
                '  NSAnimationContext.runAnimationGroup { _ in }\n}\n')
        bad, guarded = scan({'a.swift': text})
        self.assertEqual((bad, len(guarded)), ([], 1))

    def test_comments_do_not_count(self):
        self.assertEqual(scan({'a.swift': '// uses animator() someday\n'}), ([], []))


if __name__ == '__main__':
    unittest.main()
