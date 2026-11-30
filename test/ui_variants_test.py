"""Controls for the UI-variant pass: the verdict logic must go red on a bad log."""
import unittest

import ui_variants as uv

GOOD = """LAYOUTMATRIX: PASS predicate-1 ok
LAYOUTMATRIX: VARIANT appearance=light accent=default language=de resolved=Akzentfarbe
LAYOUTMATRIX: BEGIN default-list
LAYOUTMATRIX: PASS default-list check1
LAYOUTMATRIX: END default-list
RESULT: PASS (1/1)
"""


def variant(**kw):
    base = dict(appearance='light', accent='default', language='de')
    base.update(kw)
    return uv.Variant(**base)


class DeliveryTests(unittest.TestCase):
    def test_parses_the_variant_line(self):
        got = uv.parse_variant(GOOD)
        self.assertEqual((got['appearance'], got['accent'], got['language']), ('light', 'default', 'de'))

    def test_delivered_when_everything_matches(self):
        self.assertEqual(uv.verify(variant(), GOOD, 0), [])

    def test_missing_variant_line_is_red(self):
        log = GOOD.replace('VARIANT', 'OTHER')
        self.assertTrue(uv.verify(variant(), log, 0))

    def test_wrong_appearance_is_red(self):
        self.assertTrue(uv.verify(variant(appearance='dark'), GOOD, 0))

    def test_wrong_language_is_red(self):
        self.assertTrue(uv.verify(variant(language='ja'), GOOD, 0))

    def test_wrong_accent_is_red(self):
        self.assertTrue(uv.verify(variant(accent='#FF2D55'), GOOD, 0))

    def test_english_fallback_for_a_non_english_request_is_red(self):
        # The label did not change language: the catalog was not applied even if the
        # reported language code says so.
        log = GOOD.replace('resolved=Akzentfarbe', 'resolved=Accent color')
        self.assertTrue(uv.verify(variant(), log, 0))

    def test_a_failed_layout_check_is_red(self):
        log = GOOD.replace('PASS default-list check1', 'FAIL default-list check1')
        self.assertTrue(uv.verify(variant(), log, 0))

    def test_nonzero_exit_is_red(self):
        self.assertTrue(uv.verify(variant(), GOOD, 1))

    def test_no_result_line_is_red(self):
        self.assertTrue(uv.verify(variant(), GOOD.replace('RESULT: PASS (1/1)\n', ''), 0))

    def test_constraint_conflict_is_red(self):
        log = GOOD + 'Unable to simultaneously satisfy constraints.\n'
        self.assertTrue(uv.verify(variant(), log, 0))


class MatrixTests(unittest.TestCase):
    def test_matrix_covers_each_axis_without_pretending_to_be_full(self):
        cells = uv.matrix()
        self.assertEqual({v.appearance for v in cells}, {'light', 'dark'})
        self.assertGreaterEqual({v.language for v in cells}, {'en', 'de', 'ja'})
        self.assertIn('default', {v.accent for v in cells})
        self.assertTrue({v.accent for v in cells} - {'default'})
        self.assertEqual(len(cells), len(set(cells)))


class PlanTests(unittest.TestCase):
    def _write(self, d, name, log, status):
        import pathlib
        (pathlib.Path(d) / (name + '.log')).write_text(log)
        (pathlib.Path(d) / (name + '.exit')).write_text(str(status))

    def test_missing_logs_are_red_not_skipped(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(uv.verify_dir(d), 1)

    def test_module_has_no_host_launcher(self):
        self.assertFalse(hasattr(uv, 'run_variant'))

    def test_plan_ends_with_one_injected_control(self):
        lines = uv.plan_lines()
        self.assertEqual([l for l in lines if l.split('|')[4]], [lines[-1]])


if __name__ == '__main__':
    unittest.main()
