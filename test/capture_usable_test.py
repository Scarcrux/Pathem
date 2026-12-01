import pathlib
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


if __name__ == '__main__':
    unittest.main()
