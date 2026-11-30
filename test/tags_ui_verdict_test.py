import pathlib
import tempfile
import unittest

import tags_ui_verdict as v

CLEAN = 'TAGSUI: PASS A1 x\nTAGSUI: SKIP E1-real-spotlight no index\nRESULT: PASS (1 passed, 1 skipped, 0 failed)\n'


def write(d, run, text):
    p = pathlib.Path(d) / run
    p.mkdir(parents=True, exist_ok=True)
    (p / ('tags-%s.log' % run)).write_text(text)


class VerdictTests(unittest.TestCase):
    def full(self, d, noop='B2-removed-from-both-keeps-home', nocolor='A2-both-files-carry-name-and-purple'):
        write(d, 'clean', CLEAN)
        write(d, 'remove-noop', 'TAGSUI: PASS A1 x\nTAGSUI: FAIL %s y\nRESULT: FAIL\n' % noop)
        write(d, 'apply-nocolor', 'TAGSUI: PASS A1 x\nTAGSUI: FAIL %s y\nRESULT: FAIL\n' % nocolor)

    def test_expected_shape_passes_and_skip_is_not_red(self):
        with tempfile.TemporaryDirectory() as d:
            self.full(d)
            self.assertEqual(v.judge(d), 0)

    def test_a_green_planted_bug_run_is_a_broken_design(self):
        with tempfile.TemporaryDirectory() as d:
            self.full(d)
            write(d, 'remove-noop', 'TAGSUI: PASS B2 x\nRESULT: PASS\n')
            self.assertEqual(v.judge(d), 1)

    def test_a_control_failing_the_wrong_check_is_red(self):
        with tempfile.TemporaryDirectory() as d:
            self.full(d, nocolor='A1-sheet-has-name-and-eight-colors')
            self.assertEqual(v.judge(d), 1)

    def test_a_failing_clean_run_is_red(self):
        with tempfile.TemporaryDirectory() as d:
            self.full(d)
            write(d, 'clean', CLEAN.replace('PASS A1', 'FAIL A1'))
            self.assertEqual(v.judge(d), 1)

    def test_missing_runs_are_red(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(v.judge(d), 1)


if __name__ == '__main__':
    unittest.main()
