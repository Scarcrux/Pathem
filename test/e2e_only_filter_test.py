"""Controls for the PATHEM_E2E_ONLY targeted-rerun filter (QLB-6); never execute the E2E app.

A filtered run must say so loudly, must fail when the filter matches nothing, must be
refused on the gate/CI path, and the VM helper must shell-quote the value.
"""
from pathlib import Path
import os
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
RUN = ROOT / 'test/e2e/run.sh'
VM = ROOT / 'scripts/vm_e2e_run.sh'


def function_source(source, name):
    start = source.index(name + '() {')
    end = source.index('\n}\n', start) + 3
    return source[start:end]


class E2EOnlyFilter(unittest.TestCase):
    def harness(self, body, env_extra):
        source = RUN.read_text()
        script = 'pass=0; fail=0; skip=0\n' + ''.join(
            function_source(source, name)
            for name in ('e2e_filter_guard', 'e2e_filter_skips', 'e2e_summary')
        ) + body
        env = {k: v for k, v in os.environ.items() if k not in ('CI', 'PATHEM_E2E_GATE', 'PATHEM_E2E_ONLY')}
        env.update(env_extra)
        return subprocess.run(['bash', '-c', script], capture_output=True, text=True, env=env)

    RUN_THREE = (
        'e2e_filter_guard || exit $?\n'
        'try() { e2e_filter_skips "$1" && return 0; pass=$((pass+1)); }\n'
        'try "alpha launch"; try "beta drop"; try "alpha quit"\n'
        'e2e_summary\n'
    )

    def test_filter_prints_loud_count_line(self):
        r = self.harness(self.RUN_THREE, {'PATHEM_E2E_ONLY': 'alpha'})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('FILTER ACTIVE: 2 of 3 scenarios', r.stdout)

    def test_filter_matching_nothing_fails(self):
        r = self.harness(self.RUN_THREE, {'PATHEM_E2E_ONLY': 'nomatch'})
        self.assertNotEqual(r.returncode, 0, r.stdout)
        self.assertIn('FILTER ACTIVE: 0 of 3 scenarios', r.stdout)
        self.assertIn('RESULT: FAIL', r.stdout)

    def test_no_filter_prints_no_filter_line(self):
        r = self.harness(self.RUN_THREE, {})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn('FILTER ACTIVE', r.stdout)
        self.assertIn('3 passed', r.stdout)

    def test_filter_refused_on_gate_path(self):
        for env in ({'PATHEM_E2E_ONLY': 'alpha', 'CI': 'true'},
                    {'PATHEM_E2E_ONLY': 'alpha', 'PATHEM_E2E_GATE': '1'}):
            r = self.harness(self.RUN_THREE, env)
            self.assertNotEqual(r.returncode, 0, r.stdout)
            self.assertIn('PATHEM_E2E_ONLY is refused', r.stderr)

    def test_ci_target_marks_gate_path(self):
        makefile = (ROOT / 'Makefile').read_text()
        self.assertIn('PATHEM_E2E_GATE=1 test/e2e/run.sh\n', makefile)
        self.assertIn('PATHEM_E2E_GATE=1 test/e2e/run.sh --packaged\n', makefile)

    def test_vm_helper_quotes_filter(self):
        source = VM.read_text()
        self.assertNotIn("'${PATHEM_E2E_ONLY:-}'", source)
        self.assertIn('printf %q "${PATHEM_E2E_ONLY:-}"', source)


if __name__ == '__main__':
    unittest.main()
