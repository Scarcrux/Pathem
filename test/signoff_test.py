"""Controls for the sign-off recorder: SKIP must never be promoted, FAIL must stay loud."""
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'scripts'))
import signoff as s

ENV_LOG = (
    "==> Host boundaries\n"
    "  \x1b[32mPASS\x1b[0m  cross-volume + image lifecycle        \x1b[2mattached and ejected\x1b[0m\n"
    "  \x1b[33mSKIP\x1b[0m  external accessibility tree           \x1b[2mAccessibility not granted\x1b[0m\n"
    "  \x1b[31mFAIL\x1b[0m  loopback FTP + SFTP CRUD              boom\n"
    "        tail line that is not a row\n"
    "  \x1b[33mSKIP\x1b[0m  online-only iCloud move               no opt-in\n"
)


class ParseTests(unittest.TestCase):
    def test_rows_keep_their_statuses(self):
        rows = s.parse_env_log(ENV_LOG)
        self.assertEqual([r.status for r in rows], ['PASS', 'SKIP', 'FAIL', 'SKIP'])
        self.assertEqual(rows[1].name, 'external accessibility tree')
        self.assertEqual(rows[1].detail, 'Accessibility not granted')

    def test_skip_is_never_counted_as_pass(self):
        counts = s.tally(s.parse_env_log(ENV_LOG))
        self.assertEqual(counts, {'PASS': 1, 'SKIP': 2, 'FAIL': 1})

    def test_empty_log_is_an_error_not_a_pass(self):
        with self.assertRaises(s.SignoffError):
            s.parse_env_log('==> Building\n')

    def test_a_skip_row_names_its_manual_leg(self):
        rows = s.parse_env_log(ENV_LOG)
        self.assertEqual(s.manual_leg_for(rows[1]), 'external-ax')
        self.assertEqual(s.manual_leg_for(rows[3]), 'icloud-online-only')
        self.assertIsNone(s.manual_leg_for(rows[0]))


class ManualTests(unittest.TestCase):
    def test_unrecorded_legs_are_pending(self):
        table = s.manual_table({})
        self.assertTrue(table)
        self.assertTrue(all(row['status'] == 'PENDING' for row in table))

    def test_pass_needs_who_when_and_a_note(self):
        with self.assertRaises(s.SignoffError):
            s.validate_record({'external-ax': {'status': 'PASS'}})
        s.validate_record({'external-ax': {'status': 'PASS', 'by': 'owner', 'date': '2026-11-28',
                                           'note': 'VoiceOver walked every view'}})

    def test_unknown_leg_and_unknown_status_are_rejected(self):
        with self.assertRaises(s.SignoffError):
            s.validate_record({'no-such-leg': {'status': 'SKIP', 'note': 'x', 'by': 'o', 'date': '2026-11-28'}})
        with self.assertRaises(s.SignoffError):
            s.validate_record({'external-ax': {'status': 'MAYBE', 'note': 'x', 'by': 'o', 'date': '2026-11-28'}})

    def test_recorded_status_shows_in_table(self):
        rec = {'dht-router': {'status': 'SKIP', 'by': 'owner', 'date': '2026-11-28', 'note': 'no network'}}
        table = {r['id']: r for r in s.manual_table(rec)}
        self.assertEqual(table['dht-router']['status'], 'SKIP')


class VenueTests(unittest.TestCase):
    UI = ('PASS en-light-default\nFAIL de-dark-default\n'
          'PASS control-de-light control: injected terminal-collapse went red as required\n')

    def test_ui_rows_carry_their_venue(self):
        rows = s.parse_ui_log(self.UI, 'VM x')
        self.assertEqual([r.status for r in rows], ['PASS', 'FAIL', 'PASS'])
        self.assertTrue(all('[VM x]' in r.detail for r in rows))

    def test_no_env_is_one_skip_row_never_a_pass(self):
        import contextlib
        import io
        with tempfile.TemporaryDirectory() as d:
            s.OUT_DIR = pathlib.Path(d)
            s.RECORD = pathlib.Path(d) / 'none.json'
            with contextlib.redirect_stdout(io.StringIO()):
                status = s.record_from(None, '', '2026-11-30')
            doc = (pathlib.Path(d) / 'SIGNOFF-2026-11-30.md').read_text()
        self.assertEqual(status, 0)
        self.assertIn('| SKIP | environmental run (make e2e-env) |', doc)
        self.assertNotIn('| PASS |', doc)

    def test_a_failing_ui_row_fails_the_run(self):
        self.assertEqual(s.exit_status([], s.parse_ui_log(self.UI)), 1)

    def test_recorder_cannot_launch_anything(self):
        src = pathlib.Path(s.__file__).read_text()
        self.assertNotIn('environmental/run.sh', src)
        self.assertNotIn('Popen', src)


class RenderTests(unittest.TestCase):
    def test_document_carries_skips_and_fails_verbatim(self):
        rows = s.parse_env_log(ENV_LOG)
        doc = s.render('2026-11-28', 'abc1234', 'macOS 27.0', rows, [], s.manual_table({}))
        self.assertIn('| SKIP | external accessibility tree |', doc)
        self.assertIn('| FAIL | loopback FTP + SFTP CRUD |', doc)
        self.assertNotIn('| PASS | external accessibility tree', doc)
        self.assertIn('1 PASS, 2 SKIP, 1 FAIL', doc)

    def test_exit_status_reflects_fail_only(self):
        rows = s.parse_env_log(ENV_LOG)
        self.assertEqual(s.exit_status(rows, []), 1)
        self.assertEqual(s.exit_status([r for r in rows if r.status != 'FAIL'], []), 0)

    def test_write_is_idempotent_for_the_same_day(self):
        rows = s.parse_env_log(ENV_LOG)
        with tempfile.TemporaryDirectory() as d:
            doc = s.render('2026-11-28', 'abc', 'os', rows, [], s.manual_table({}))
            path = s.write(pathlib.Path(d), '2026-11-28', doc)
            self.assertEqual(path.name, 'SIGNOFF-2026-11-28.md')
            s.write(pathlib.Path(d), '2026-11-28', doc)
            self.assertEqual(len(list(pathlib.Path(d).glob('SIGNOFF-*'))), 1)


if __name__ == '__main__':
    unittest.main()
