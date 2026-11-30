#!/usr/bin/env python3
"""Reduced-motion guard (Mission 53.8).

Pathem declares no explicit animation today, and macOS offers no way to flip Reduce Motion
for one process in an automated run. So the honest automated check is static: any Swift file
that uses an animation API must also consult accessibilityDisplayShouldReduceMotion, and a
file that does not is a failure. Zero animation sites is reported as such, not as a pass of a
runtime test that never ran.

    python3 scripts/check_reduced_motion.py [Sources]
"""
import pathlib
import re
import sys

ANIMATION = re.compile(
    r'NSAnimationContext|CABasicAnimation|CAKeyframeAnimation|CASpringAnimation|CATransition|'
    r'NSViewAnimation|\banimator\(\)|\bwithAnimation\b|\.animation\(|\.transition\(')
GUARD = 'accessibilityDisplayShouldReduceMotion'


def code_lines(text):
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped.startswith('//'):
            yield line


def scan(root):
    """Return (unguarded files, guarded files) that use an animation API."""
    unguarded, guarded = [], []
    for path in sorted(pathlib.Path(root).rglob('*.swift')):
        text = path.read_text(errors='replace')
        if not any(ANIMATION.search(line) for line in code_lines(text)):
            continue
        (guarded if GUARD in text else unguarded).append(str(path))
    return unguarded, guarded


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else 'Sources')
    unguarded, guarded = scan(root)
    for path in unguarded:
        print('FAIL animation without a Reduce Motion check: ' + path)
    for path in guarded:
        print('NOTE animation guarded by Reduce Motion: ' + path)
    if unguarded:
        print('RESULT: FAIL (%d)' % len(unguarded))
        return 1
    print('RESULT: PASS %d animation site file(s), all guarded; runtime Reduce Motion toggling is a manual leg'
          % len(guarded))
    return 0


if __name__ == '__main__':
    sys.exit(main())
