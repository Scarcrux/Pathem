"""Tests for scripts/swiftpm_sandbox_flag.sh.

The flag must appear only when a nested sandbox is refused, and never
outside a sandbox, so SwiftPM keeps its own manifest sandbox on a normal
host. PATHEM_SANDBOX_PROBE stands in for the sandbox-exec probe.
"""

import os
import subprocess
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), "..", "scripts", "swiftpm_sandbox_flag.sh")


def run(probe):
    env = dict(os.environ, PATHEM_SANDBOX_PROBE=probe)
    return subprocess.run(["bash", SCRIPT], env=env, capture_output=True, text=True, check=True)


class SwiftPMSandboxFlagTest(unittest.TestCase):
    def test_no_flag_outside_a_sandbox(self):
        result = run("/usr/bin/true")
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")

    def test_flag_and_disclosure_inside_a_sandbox(self):
        result = run("/usr/bin/false")
        self.assertEqual(result.stdout.strip(), "--disable-sandbox")
        self.assertIn("outer sandbox detected", result.stderr)
        self.assertEqual(len(result.stderr.strip().splitlines()), 1)


if __name__ == "__main__":
    unittest.main()
