import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "check_commit_identity.py"
GOOD = ("Scarcrux", "scarcrux@users.noreply.github.com")


def run(cwd, *args, env=None):
    return subprocess.run(
        [sys.executable, str(SCRIPT), *args], cwd=cwd, env=env, capture_output=True, text=True
    )


class CommitIdentityTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = self.tmp.name
        subprocess.run(["git", "init", "-q", self.repo], check=True)
        # Hooks from the developer's global config must not run in the fixture.
        subprocess.run(["git", "-C", self.repo, "config", "core.hooksPath", "/dev/null"], check=True)

    def tearDown(self):
        self.tmp.cleanup()

    def env(self, author=GOOD, committer=GOOD):
        env = dict(os.environ)
        env.update(
            GIT_AUTHOR_NAME=author[0], GIT_AUTHOR_EMAIL=author[1],
            GIT_COMMITTER_NAME=committer[0], GIT_COMMITTER_EMAIL=committer[1],
        )
        return env

    def message(self, text):
        path = Path(self.repo) / "MSG"
        path.write_text(text)
        return str(path)

    def commit(self, text, author=GOOD, committer=GOOD):
        subprocess.run(
            ["git", "-C", self.repo, "commit", "-q", "--allow-empty", "-m", text],
            env=self.env(author, committer), check=True,
        )

    def test_pending_good_identity_passes(self):
        result = run(self.repo, self.message("fix: a thing\n"), env=self.env())
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_pending_uppercase_noreply_passes(self):
        result = run(self.repo, self.message("fix: x\n"),
                     env=self.env(("Scarcrux", "Scarcrux@users.noreply.github.com")))
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_pending_codex_author_fails(self):
        result = run(self.repo, self.message("fix: x\n"),
                     env=self.env(("Codex", "codex@users.noreply.github.com")))
        self.assertEqual(result.returncode, 1)
        self.assertIn("author email", result.stderr)

    def test_pending_codex_name_with_good_email_fails(self):
        result = run(self.repo, self.message("fix: x\n"),
                     env=self.env(("Codex", GOOD[1])))
        self.assertEqual(result.returncode, 1)
        self.assertIn("author name", result.stderr)

    def test_pending_wrong_committer_fails(self):
        result = run(self.repo, self.message("fix: x\n"),
                     env=self.env(committer=("Someone", "someone@example.com")))
        self.assertEqual(result.returncode, 1)
        self.assertIn("committer", result.stderr)

    def test_pending_coauthor_trailer_fails(self):
        text = "fix: x\n\nBody.\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n"
        result = run(self.repo, self.message(text), env=self.env())
        self.assertEqual(result.returncode, 1)
        self.assertIn("Co-Authored-By", result.stderr)

    def test_pending_lowercase_trailer_fails(self):
        result = run(self.repo, self.message("fix: x\n\nco-authored-by: A <a@b.c>\n"), env=self.env())
        self.assertEqual(result.returncode, 1)

    def test_pending_commented_trailer_is_ignored(self):
        result = run(self.repo, self.message("fix: x\n# Co-Authored-By: template\n"), env=self.env())
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_range_reports_each_bad_commit(self):
        self.commit("first")
        base = subprocess.run(["git", "-C", self.repo, "rev-parse", "HEAD"],
                              capture_output=True, text=True, check=True).stdout.strip()
        self.commit("good")
        self.commit("bad author", author=("Codex", "codex@users.noreply.github.com"))
        self.commit("bad trailer\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
        result = run(self.repo, "--range", f"{base}..HEAD")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr.count("author email"), 1)
        self.assertEqual(result.stderr.count("Co-Authored-By trailer"), 1)

    def test_range_clean_passes(self):
        self.commit("first")
        self.commit("second")
        result = run(self.repo, "--range", "HEAD~1..HEAD")
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
