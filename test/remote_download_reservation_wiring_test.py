"""Check that the browser uses a single batch reservation before creating queue jobs."""

from pathlib import Path
import re
import unittest


def uses_batch_reservation(source: str) -> bool:
    download = source.split("func downloadSelectedRemote()", 1)[-1].split("func uploadFiles(", 1)[0]
    return re.search(
        r"var destinations = RemoteDownloadDestination\(in: dir\)"
        r"\s+let items = entries\.compactMap[^\n]+\n"
        r"(?:(?!TransferQueueController\.Item\().)*?"
        r"guard let local = destinations\.reserve\(for: entry\.name\) else \{ return nil \}"
        r"(?:(?!TransferQueueController\.Item\().)*?"
        r"RemoteDownloadPublication\(destination: local\)",
        download,
        re.S,
    ) is not None


class DownloadReservationWiringTests(unittest.TestCase):
    def test_browser_reserves_before_creating_provider_jobs(self):
        root = Path(__file__).resolve().parents[1]
        source = (root / "Sources/Pathem/BrowserViewController+RemoteTransfer.swift").read_text()
        bypass = source.replace(
            "destinations.reserve(for: entry.name)",
            "RemoteDownloadDestination.safeLocalName(entry.name).map { dir.appendingPathComponent($0) }",
        )
        self.assertNotEqual(bypass, source, "The negative control must remove the reservation call")
        self.assertFalse(uses_batch_reservation(bypass), "A free path lookup is no reservation")
        self.assertTrue(uses_batch_reservation(source))


if __name__ == "__main__":
    unittest.main()
