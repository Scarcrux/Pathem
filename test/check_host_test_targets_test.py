#!/usr/bin/env python3
"""Tests for scripts/check_host_test_targets.py on fixture packages (no build, no app launch)."""
import json
import pathlib
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import check_host_test_targets as c  # noqa: E402

PKG = """
let package = Package(name: "Fixture", targets: [
    .target(name: "Engine"),
    .target(name: "Glue", dependencies: ["Engine", "Pathem"]),
    .executableTarget(name: "Pathem", dependencies: ["Engine"]),
    .testTarget(name: "EngineTests", dependencies: ["Engine"]),
    %s
])
"""


def fixture(extra, sources=None, policy=None):
    tmp = tempfile.TemporaryDirectory()
    root = pathlib.Path(tmp.name)
    (root / "Package.swift").write_text(PKG % extra)
    for rel, text in (sources or {"Tests/EngineTests/a.swift": "import Foundation\n"}).items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
    if policy is not None:
        (root / "test").mkdir()
        (root / "test/host_test_policy.json").write_text(json.dumps(policy))
    return tmp, root


def run(extra="", sources=None, policy=None):
    tmp, root = fixture(extra, sources, policy)
    with tmp:
        return c.check(root)


class HostTestTargets(unittest.TestCase):
    def test_clean_package_is_green(self):
        problems, _, _ = run()
        self.assertEqual(problems, [])

    def test_direct_app_dependency_is_red(self):
        problems, _, _ = run('.testTarget(name: "AppTests", dependencies: ["Pathem"]),')
        self.assertTrue(any("AppTests" in p and "app target" in p for p in problems))

    def test_transitive_app_dependency_is_red(self):
        problems, _, _ = run('.testTarget(name: "GlueTests", dependencies: ["Glue"]),')
        self.assertTrue(any("GlueTests" in p and "app target" in p for p in problems))

    def test_appkit_import_is_red(self):
        problems, _, _ = run(
            sources={"Tests/EngineTests/a.swift": "import XCTest\n@testable import AppKit\n"}
        )
        self.assertTrue(any("EngineTests" in p and "AppKit" in p for p in problems))

    def test_import_in_comment_or_string_is_ignored(self):
        problems, _, _ = run(
            sources={"Tests/EngineTests/a.swift": '// import AppKit\nlet s = "import Cocoa"\n'}
        )
        self.assertEqual(problems, [])

    def test_vm_only_listing_makes_it_green_and_skipped(self):
        policy = {"vm_only": {"AppTests": "links the app"}}
        tmp, root = fixture('.testTarget(name: "AppTests", dependencies: ["Pathem"]),', policy=policy)
        with tmp:
            problems, _, vm = c.check(root)
        self.assertEqual(problems, [])
        self.assertEqual(vm, ["AppTests"])

    def test_listing_without_reason_is_red(self):
        problems, _, _ = run(policy={"vm_only": {"AppTests": " "}})
        self.assertTrue(any("needs a reason" in p for p in problems))

    def test_audited_appkit_exception(self):
        problems, _, _ = run(
            sources={"Tests/EngineTests/a.swift": "import AppKit\n"},
            policy={"host_appkit_ok": {"EngineTests": "headless"}},
        )
        self.assertEqual(problems, [])

    def test_real_repository_is_green(self):
        problems, _, _ = c.check(ROOT)
        self.assertEqual(problems, [])


if __name__ == "__main__":
    unittest.main()
