import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

import capture_usable

ROOT = pathlib.Path(__file__).resolve().parents[1]


class CaptureUsable(unittest.TestCase):
    def test_blank_capture_is_rejected_although_it_is_large(self):
        with tempfile.TemporaryDirectory() as folder:
            blank = pathlib.Path(folder) / 'blank.png'
            blank.write_bytes(capture_usable.flat_png())
            # The old check was `st_size > 1000`; this is the proof that it was a weak gate.
            self.assertGreater(blank.stat().st_size, 1000)
            ok, reason = capture_usable.usable(blank)
            self.assertFalse(ok, reason)
            self.assertIn('flat-capture', reason)

    def test_a_real_render_is_accepted(self):
        images = sorted((ROOT / 'test/visual-baselines').glob('*/list-dark.png'))
        if not images:
            self.skipTest('no recorded baseline image to use as a known-good capture')
        ok, reason = capture_usable.usable(images[0])
        self.assertTrue(ok, reason)

    def test_corrupt_png_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            bad = pathlib.Path(folder) / 'bad.png'
            bad.write_bytes(b'\x89PNG not really')
            self.assertFalse(capture_usable.usable(bad)[0])


SURFACES = ('list-dark', 'icon-dark', 'rename-sheet', 'terminal-list-dark', 'tree-dark',
            'list-light', 'sidebar-compact-dark', 'settings-general')
REAL_SET = next(iter(sorted((ROOT / 'test/visual-baselines').glob('macos*'))), None)
REAL_KEY = json.loads((REAL_SET / 'manifest.json').read_text())['key'] if REAL_SET else None


def run_check(root, baseline_dir, render_dir, key):
    """scripts/visual-baselines.sh check, with a render hook that copies render_dir images.

    The hook stands in for the VM render: no application is launched and no window opens.
    """
    hook = root / 'render-hook'
    hook.write_text(
        '#!/bin/bash\nset -eu\n'
        'for image in "$FIXTURE_RENDERS/"*.png; do\n'
        '  cp "$image" "$1/$(basename "$image" .png).0.png"\n'
        'done\n'
        'printf "VISUALBASELINE: KEY %s\\n" "$FIXTURE_KEY" > "$1.log"\n')
    hook.chmod(0o700)
    env = dict(os.environ, VISUAL_BASELINE_RENDER_HOOK=str(hook),
               VISUAL_BASELINE_DIR=str(baseline_dir), FIXTURE_RENDERS=str(render_dir),
               FIXTURE_KEY=key, VISUAL_BASELINE_FORCE_KEY='')
    return subprocess.run(['bash', str(ROOT / 'scripts/visual-baselines.sh'), 'check'], env=env,
                          capture_output=True, text=True, timeout=300)


def synthetic_set(root, key, blank_baseline=True):
    """A baseline set and a render folder; both flat unless told otherwise."""
    baseline = root / 'baselines' / key
    renders = root / 'renders'
    baseline.mkdir(parents=True)
    renders.mkdir()
    (baseline / 'manifest.json').write_text(json.dumps({'key': key}))
    blank = capture_usable.flat_png()
    for surface in SURFACES:
        (baseline / f'{surface}.png').write_bytes(blank)
        (renders / f'{surface}.png').write_bytes(blank)
    return baseline.parent, baseline, renders


class BaselineCheckSanity(unittest.TestCase):
    """The pixel-sanity stage between a render and its comparison (docs/VISUAL_BASELINES.md)."""

    def test_blank_render_against_blank_baseline_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            base_dir, _, renders = synthetic_set(root, 'synthetic-blank')
            result = run_check(root, base_dir, renders, 'synthetic-blank')
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertNotIn('RESULT: PASS', result.stdout)
            self.assertIn('flat-capture', result.stdout)

    @unittest.skipUnless(REAL_SET, 'no recorded baseline set')
    def test_approved_baselines_still_pass(self):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            result = run_check(root, REAL_SET.parent, REAL_SET, REAL_KEY)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('RESULT: PASS 8 surfaces match', result.stdout)

    @unittest.skipUnless(REAL_SET, 'no recorded baseline set')
    def test_one_flat_render_among_good_ones_fails_and_names_it(self):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            renders = root / 'renders'
            shutil.copytree(REAL_SET, renders)
            (renders / 'manifest.json').unlink()
            (renders / 'tree-dark.png').write_bytes(capture_usable.flat_png(1920, 1304))
            result = run_check(root, REAL_SET.parent, renders, REAL_KEY)
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn('tree-dark', result.stdout)
            self.assertNotIn('RESULT: PASS', result.stdout)

    @unittest.skipUnless(REAL_SET, 'no recorded baseline set')
    def test_one_corrupt_render_fails_and_names_it(self):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            renders = root / 'renders'
            shutil.copytree(REAL_SET, renders)
            (renders / 'manifest.json').unlink()
            (renders / 'list-light.png').write_bytes(b'\x89PNG corrupt')
            result = run_check(root, REAL_SET.parent, renders, REAL_KEY)
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn('list-light', result.stdout)
            self.assertNotIn('RESULT: PASS', result.stdout)

    @unittest.skipUnless(REAL_SET, 'no recorded baseline set')
    def test_flat_baseline_fails_even_with_a_good_render(self):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            base_dir = root / 'baselines'
            shutil.copytree(REAL_SET, base_dir / REAL_KEY)
            (base_dir / REAL_KEY / 'settings-general.png').write_bytes(
                capture_usable.flat_png(1486, 1258))
            renders = root / 'renders'
            shutil.copytree(REAL_SET, renders)
            (renders / 'manifest.json').unlink()
            result = run_check(root, base_dir, renders, REAL_KEY)
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn('settings-general', result.stdout)
            self.assertNotIn('RESULT: PASS', result.stdout)

    def test_no_render_hook_on_a_host_refuses_to_launch(self):
        if subprocess.run(['/usr/sbin/sysctl', '-n', 'kern.hv_vmm_present'],
                          capture_output=True, text=True).stdout.strip() == '1':
            self.skipTest('running inside a VM, where a direct launch is allowed')
        env = {k: v for k, v in os.environ.items() if k != 'VISUAL_BASELINE_RENDER_HOOK'}
        result = subprocess.run(['bash', str(ROOT / 'scripts/visual-baselines.sh'), 'check'],
                                env=env, capture_output=True, text=True, timeout=300)
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn('require a VM', result.stdout)


class Tier2Sanity(unittest.TestCase):
    """scripts/site-shots.sh --compare-only: blank captures and references must not agree."""

    def run_compare(self, capture, reference):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            captures = root / 'captures'
            refs = root / 'refs' / 'tier2-fake'
            captures.mkdir()
            refs.mkdir(parents=True)
            (captures / 'list.png').write_bytes(capture)
            (refs / 'list.png').write_bytes(reference)
            env = dict(os.environ, VISUAL_TIER2_DIR=str(root / 'refs'),
                       VISUAL_TIER2_FORCE_KEY='tier2-fake')
            return subprocess.run(['zsh', str(ROOT / 'scripts/site-shots.sh'),
                                   '--compare-only', str(captures), 'list'],
                                  env=env, capture_output=True, text=True, timeout=300)

    def test_blank_capture_against_blank_reference_fails(self):
        blank = capture_usable.flat_png(1920, 1304)
        result = self.run_compare(blank, blank)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn('RESULT: PASS', result.stdout)
        self.assertIn('flat-capture', result.stdout)

    def test_no_reference_set_keeps_skip_exit_code(self):
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            (root / 'captures').mkdir()
            env = dict(os.environ, VISUAL_TIER2_DIR=str(root / 'refs'),
                       VISUAL_TIER2_FORCE_KEY='tier2-none')
            result = subprocess.run(['zsh', str(ROOT / 'scripts/site-shots.sh'),
                                     '--compare-only', str(root / 'captures'), 'list'],
                                    env=env, capture_output=True, text=True, timeout=300)
        self.assertEqual(result.returncode, 3, result.stdout)
        self.assertIn('RESULT: SKIP tier 2', result.stdout)

    @unittest.skipUnless(REAL_SET, 'no recorded baseline set')
    def test_real_capture_against_itself_passes(self):
        real = (REAL_SET / 'list-dark.png').read_bytes()
        result = self.run_compare(real, real)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('RESULT: PASS tier 2', result.stdout)


if __name__ == '__main__':
    unittest.main()
