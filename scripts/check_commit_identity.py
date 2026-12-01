#!/usr/bin/env python3
"""Refuse commits that would add a second contributor to the public repo.

GitHub lists a contributor for every author email it can tie to an account and
for every Co-Authored-By trailer. Pathem has exactly one: Scarcrux, through the
GitHub noreply address. On 2026-12-01 the public history had to be rewritten
because three commits were authored as codex@users.noreply.github.com and one
carried a Claude co-author trailer, which listed "codex" and "claude" as
contributors.

Modes:
  check_commit_identity.py MESSAGE_FILE     commit-msg hook: the pending commit
  check_commit_identity.py --range A..B     every commit in a range (make ci)

The pending commit's identity comes from `git var GIT_AUTHOR_IDENT` and
`GIT_COMMITTER_IDENT`, which already reflect --author and the environment.
"""

import re
import subprocess
import sys

ALLOWED_NAME = "Scarcrux"
ALLOWED_EMAIL = "scarcrux@users.noreply.github.com"
TRAILER = re.compile(r"^\s*co-authored-by\s*:", re.IGNORECASE | re.MULTILINE)


def ident_problems(kind: str, name: str, email: str) -> list[str]:
    problems = []
    if name != ALLOWED_NAME:
        problems.append(f"{kind} name is {name!r}, expected {ALLOWED_NAME!r}")
    if email.lower() != ALLOWED_EMAIL:
        problems.append(f"{kind} email is {email!r}, expected {ALLOWED_EMAIL!r}")
    return problems


def message_problems(message: str) -> list[str]:
    # Comment lines are stripped by git before the commit is written.
    body = "\n".join(l for l in message.splitlines() if not l.startswith("#"))
    if TRAILER.search(body):
        return ["message has a Co-Authored-By trailer; remove it"]
    return []


def parse_ident(raw: str) -> tuple[str, str]:
    match = re.match(r"^(.*?) <([^>]*)>", raw.strip())
    if not match:
        return raw.strip(), ""
    return match.group(1), match.group(2)


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def check_pending(message_file: str) -> list[str]:
    problems = []
    for kind, var in (("author", "GIT_AUTHOR_IDENT"), ("committer", "GIT_COMMITTER_IDENT")):
        problems += ident_problems(kind, *parse_ident(git("var", var)))
    with open(message_file, encoding="utf-8", errors="replace") as handle:
        problems += message_problems(handle.read())
    return problems


def check_range(spec: str) -> list[str]:
    problems = []
    out = git("log", "--format=%H%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%B%x1e", spec)
    for record in filter(str.strip, out.split("\x1e")):
        sha, an, ae, cn, ce, body = record.strip("\n").split("\x1f", 5)
        found = ident_problems("author", an, ae) + ident_problems("committer", cn, ce)
        found += message_problems(body)
        problems += [f"{sha[:10]}: {p}" for p in found]
    return problems


def main(argv: list[str]) -> int:
    if len(argv) == 3 and argv[1] == "--range":
        problems = check_range(argv[2])
    elif len(argv) == 2:
        problems = check_pending(argv[1])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    for p in problems:
        print(f"commit identity: {p}", file=sys.stderr)
    if problems:
        print(
            "Pathem commits must be authored and committed as "
            f"{ALLOWED_NAME} <{ALLOWED_EMAIL}> with no co-author trailers.",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
