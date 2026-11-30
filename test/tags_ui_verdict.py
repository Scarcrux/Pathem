#!/usr/bin/env python3
"""Judge the F4 Tags UI runs fetched from the VM (docs/TAGS_UI_VERIFICATION.md).

OUTDIR/<run>/tags-<run>.log for run in clean, remove-noop, apply-nocolor. The clean run must have
no FAIL and a RESULT: PASS line; SKIP rows are reported as SKIP, never promoted. Each planted-bug
run must fail exactly its target check, so the design is shown able to go red.

    python3 test/tags_ui_verdict.py OUTDIR
"""
import pathlib
import re
import sys

CONTROLS = {
    'remove-noop': {'B2-removed-from-both-keeps-home'},
    'apply-nocolor': {'A2-both-files-carry-name-and-purple'},
}


def rows(log):
    out = []
    for line in log.splitlines():
        m = re.match(r'^TAGSUI: (PASS|FAIL|SKIP) (\S+)\s*(.*)$', line)
        if m:
            out.append((m.group(1), m.group(2), m.group(3)))
    return out


def judge(outdir):
    outdir = pathlib.Path(outdir)
    failed = 0
    for run in ['clean'] + list(CONTROLS):
        path = outdir / run / ('tags-%s.log' % run)
        if not path.exists():
            print('FAIL %-14s no log fetched (the VM run did not happen)' % run)
            failed += 1
            continue
        log = path.read_text(errors='replace')
        r = rows(log)
        red = {n for s, n, _ in r if s == 'FAIL'}
        if run == 'clean':
            for s, n, d in r:
                print('%s %s %s' % (s, n, d[:140]))
            ok = r and not red and re.search(r'^RESULT: PASS', log, re.M)
            print('%s clean run: %d rows, %d red' % ('PASS' if ok else 'FAIL', len(r), len(red)))
            failed += 0 if ok else 1
        else:
            expected = CONTROLS[run]
            ok = r and red == expected
            print('%s control %s: red=%s expected=%s' % ('PASS' if ok else 'FAIL', run, sorted(red), sorted(expected)))
            failed += 0 if ok else 1
    print('RESULT: %s' % ('FAIL' if failed else 'PASS'))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(judge(sys.argv[1]))
