"""Check the file types macOS uses to offer Pathem's Services."""

import plistlib
import unittest
from pathlib import Path


class ServicesRegistrationTests(unittest.TestCase):
    def test_file_services_accept_modern_and_legacy_selections(self):
        path = Path(__file__).resolve().parents[1] / "Packaging" / "Info.plist"
        with path.open("rb") as stream:
            services = plistlib.load(stream)["NSServices"]

        for message in ("openInPathem", "revealInPathem", "previewInPathem"):
            with self.subTest(message=message):
                matches = [s for s in services if s["NSMessage"] == message]
                self.assertEqual(len(matches), 1)
                types = matches[0]["NSSendTypes"]
                self.assertIn("public.file-url", types)
                self.assertIn("NSFilenamesPboardType", types)


if __name__ == "__main__":
    unittest.main()
