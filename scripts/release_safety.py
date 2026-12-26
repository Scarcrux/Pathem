#!/usr/bin/env python3
"""Read-only, redacted candidate-tree/all-ref release safety gate; never publishes."""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

POLICY = Path(__file__).with_name("release-safety.toml")
# Reviewed history findings (gitleaks fingerprints: commit:file:rule:line), one per line, '#'
# comments allowed. Only all-ref-history findings can be baselined; the candidate tree never can.
HISTORY_BASELINE = Path(__file__).with_name("release-safety-history-baseline.txt")


def load_baseline(path):
    if path is None or not path.exists():
        return set()
    entries = set()
    for raw in path.read_text().splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.count(":") < 3 or not COMMIT.fullmatch(line.split(":", 1)[0]):
            raise SafetyFailure("invalid history baseline entry (details withheld)")
        entries.add(line)
    return entries
NOREPLY = re.compile(r"(?:[a-z0-9][a-z0-9+._\[\]-]*@users\.noreply\.github\.com|noreply@github\.com)\Z", re.I)
COMMIT = re.compile(r"[0-9a-f]{40}(?:[0-9a-f]{24})?\Z")


class SafetyFailure(Exception):
    """Only fixed, non-sensitive messages may escape this boundary."""


def git(repo, *args):
    result = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, timeout=30)
    if result.returncode:
        raise SafetyFailure("git inspection failed (details withheld)")
    return result.stdout


def ref_snapshot(repo):
    return git(repo, "rev-parse", "HEAD") + git(repo, "for-each-ref", "--format=%(refname)%00%(objectname)")


def candidates(repo):
    names = git(repo, "ls-files", "--cached", "--others", "--exclude-standard", "-z")
    return sorted(set(os.fsdecode(name) for name in names.split(b"\0") if name))


def file_bytes(path):
    if path.is_symlink():
        return os.fsencode(os.readlink(path))  # inspect the committed link, never its external target
    if not path.is_file():
        raise SafetyFailure("candidate file absent or not regular (path withheld)")
    return path.read_bytes()


def tree_snapshot(repo, destination):
    fingerprints = {}
    for name in candidates(repo):
        relative = Path(name)
        if relative.is_absolute() or ".." in relative.parts:
            raise SafetyFailure("unsafe candidate path (path withheld)")
        data = file_bytes(repo / relative)
        fingerprints[name] = hashlib.sha256(data).digest()
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        target.chmod(0o600)
    if not fingerprints:
        raise SafetyFailure("empty candidate tree")
    return fingerprints


def validate_report(status, data):
    if status not in (0, 1) or not isinstance(data, list):
        raise SafetyFailure("scanner failed or invalid report (details withheld)")
    if (status == 0) != (len(data) == 0):
        raise SafetyFailure("scanner exit/report mismatch")
    for finding in data:
        if not isinstance(finding, dict) or finding.get("Secret") != "REDACTED":
            raise SafetyFailure("scanner report missing full secret redaction")
        if not isinstance(finding.get("RuleID"), str) or not finding["RuleID"]:
            raise SafetyFailure("scanner report missing rule identity")
    return data


def scan(scanner, mode, target, scratch):
    report = scratch / (mode + "-report.json")
    report.touch(mode=0o600)
    ignore = scratch / "empty-ignore"
    ignore.touch(mode=0o600)
    command = [scanner, mode, ".", "--config", str(POLICY), "--redact=100",
               "--no-banner", "--no-color", "--report-format", "json", "--report-path", str(report),
               "--gitleaks-ignore-path", str(ignore), "--ignore-gitleaks-allow", "--timeout", "90"]
    if mode == "git":
        command += ["--log-opts=--all"]
    result = subprocess.run(command, cwd=target, capture_output=True, timeout=100)
    # Suppress logs, snippets and identities. Only summarise emits sanitized paths.
    try:
        data = json.loads(report.read_bytes())
    except (ValueError, OSError):
        raise SafetyFailure("scanner produced no valid JSON report") from None
    findings = validate_report(result.returncode, data)
    return [f for f in findings if not reviewed_notice(f, target, mode)]


def reviewed_notice(finding, target, mode):
    # Only the original Sparkle license attribution, even in older revisions.
    name = "THIRD_PARTY_NOTICES.md"
    if finding["RuleID"] != "personal-email-address" or finding.get("File") != name:
        return False
    if mode == "git":
        commit = finding.get("Commit", "")
        if not COMMIT.fullmatch(commit):
            return False
        content = git(target, "show", f"{commit}:{name}")
    else:
        content = file_bytes(target / name)
    lines = content.splitlines(keepends=True)
    line = finding.get("StartLine")
    return (type(line) is int and 1 <= line <= len(lines)
            and hashlib.sha256(lines[line - 1]).hexdigest()
            == "8a5cba08a70cfd5dbf2ad859d57bbe1c6dac974da4a5487b1dbd9535eb392036")


def authors(repo):
    records = git(repo, "log", "--all", "--format=%H%x00%an%x00%ae%x00%cn%x00%ce")
    failures = Counter()
    review_ids = set()
    count = 0
    for record in records.decode("utf-8", errors="strict").splitlines():
        fields = record.split("\0")
        if len(fields) != 5 or not COMMIT.fullmatch(fields[0]):
            raise SafetyFailure("invalid history metadata (details withheld)")
        count += 1
        for role, name, email in [("author", fields[1], fields[2]), ("committer", fields[3], fields[4])]:
            if not NOREPLY.fullmatch(email):
                failures[role + "-email"] += 1
                review_ids.add(fields[0])
            # This is a review boundary, not proof that every spaced name is a real person.
            if (not name or any(c.isspace() for c in name)) and name not in {"GitHub Actions"}:
                failures[role + "-name-review"] += 1
                review_ids.add(fields[0])
    if not count:
        raise SafetyFailure("empty history")
    return count, failures, review_ids


def summarise(scope, findings):
    print(f"RELEASESAFETY: {'FAIL' if findings else 'PASS'} {scope} findings={len(findings)}")
    for finding in findings:
        rule = finding["RuleID"]
        if rule not in {"personal-email-address", "absolute-user-path"}:
            rule = "credential-pattern"
        path = finding.get("File", "")
        line = finding.get("StartLine")
        # Withhold unsafe or token-like filenames and untrusted scanner fields.
        if (not re.fullmatch(r"[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*", path)
                or ".." in Path(path).parts or re.search(r"[A-Za-z0-9_-]{32}", path)):
            path = "[withheld]"
        if type(line) is not int or line < 1:
            line = "?"
        commit = finding.get("Commit")
        suffix = ""
        if scope == "all-ref-history" and isinstance(commit, str) and COMMIT.fullmatch(commit):
            suffix = f" commit={commit}"
        print(f"RELEASESAFETY: {scope} {path}:{line} rule={rule}{suffix}")


def audit(repo, scanner, baseline_path=None):
    repo = repo.resolve()
    scanner = shutil.which(scanner)
    if not scanner:
        raise SafetyFailure("gitleaks unavailable; install it before release")
    if git(repo, "rev-parse", "--is-shallow-repository").strip() != b"false":
        raise SafetyFailure("shallow history cannot establish release safety")
    scanner = os.path.abspath(scanner)
    refs = ref_snapshot(repo)
    with tempfile.TemporaryDirectory(prefix="pathem-release-safety-") as temporary:
        scratch = Path(temporary)
        scratch.chmod(0o700)
        tree = scratch / "candidate-tree"
        tree.mkdir(mode=0o700)
        fingerprints = tree_snapshot(repo, tree)
        current = scan(scanner, "dir", tree, scratch)
        history = scan(scanner, "git", repo, scratch)
        baseline = load_baseline(baseline_path)
        reviewed = [f for f in history if f.get("Fingerprint") in baseline]
        history = [f for f in history if f.get("Fingerprint") not in baseline]
        commit_count, metadata, review_ids = authors(repo)
        if ref_snapshot(repo) != refs or candidates(repo) != sorted(fingerprints):
            raise SafetyFailure("repository changed during scan; rerun on stable input")
        if any(hashlib.sha256(file_bytes(repo / name)).digest() != digest
               for name, digest in fingerprints.items()):
            raise SafetyFailure("candidate content changed during scan; rerun")
        print(f"RELEASESAFETY: delivered candidate-files={len(fingerprints)} history-commits={commit_count}")
        summarise("candidate-tree", current)
        summarise("all-ref-history", history)
        if baseline:
            # A baseline entry that no longer matches means history changed; say so, never fail on it.
            print(f"RELEASESAFETY: all-ref-history reviewed-baseline matched={len(reviewed)} "
                  f"unmatched={len(baseline) - len({f['Fingerprint'] for f in reviewed})}")
        print(f"RELEASESAFETY: {'FAIL' if metadata else 'PASS'} authorship findings={sum(metadata.values())}")
        for rule, count in sorted(metadata.items()):
            print(f"RELEASESAFETY: authorship rule={rule} count={count}")
        for commit in sorted(review_ids):
            print(f"RELEASESAFETY: authorship review-commit={commit}")
        passed = not current and not history and not metadata
        print("RELEASESAFETY: LIMIT bounded patterns only; manual identity/branding review still required")
        print(f"RESULT: {'PASS' if passed else 'FAIL'} release safety")
        return 0 if passed else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--scanner", default="gitleaks")
    parser.add_argument("--history-baseline", type=Path, default=None,
                        help="reviewed history fingerprints; defaults to this repo's own list "
                             "when auditing this repo, none otherwise")
    args = parser.parse_args()
    baseline = args.history_baseline
    if baseline is None and args.repo.resolve() == Path(__file__).resolve().parents[1]:
        baseline = HISTORY_BASELINE
    try:
        return audit(args.repo, args.scanner, baseline)
    except SafetyFailure as error:
        print(f"RESULT: FAIL release safety: {error}")
    except (OSError, subprocess.TimeoutExpired, UnicodeError, TypeError):
        print("RESULT: FAIL release safety: execution/I/O/timeout/schema error (details withheld)")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
