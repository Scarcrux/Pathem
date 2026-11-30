#!/usr/bin/env python3
"""Locale, light/dark and accent UI pass over the layout-matrix machinery (Mission 53.8).

Launches the debug app once per variant in the three-cell layout sample (the same geometry
checks as test/layout_matrix_sample.py) with the appearance and accent passed to the matrix and
the language passed as -AppleLanguages. The native side prints a VARIANT line with what it
actually applied; `verify` compares that to the request, so a variant that was never delivered
is red rather than silently the default. Reduced motion is covered separately by
scripts/check_reduced_motion.py (Pathem has no explicit animation to toggle at run time).

    python3 test/ui_variants.py [--only lang=de,appearance=light]
"""
import argparse
import dataclasses
import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
BIN = ROOT / '.build/debug/Pathem'
ACCENT = '#FF2D55'
# The label the native side resolves through the catalog (key prefs.accentLabel).
ACCENT_LABEL = {'en': 'Accent color', 'de': 'Akzentfarbe', 'ja': 'アクセントカラー'}


@dataclasses.dataclass(frozen=True)
class Variant:
    appearance: str
    accent: str
    language: str

    def name(self):
        return '%s-%s-%s' % (self.language, self.appearance, 'default' if self.accent == 'default' else 'accent')


def matrix():
    """Every language in both appearances with the default accent, plus a custom accent in
    both appearances in English. A covering set, not the full cross product."""
    cells = [Variant(a, 'default', l) for l in ('en', 'de', 'ja') for a in ('light', 'dark')]
    cells += [Variant(a, ACCENT, 'en') for a in ('light', 'dark')]
    return cells


def parse_variant(log):
    m = re.search(r'^LAYOUTMATRIX: VARIANT appearance=(\S+) accent=(\S+) language=(\S+) resolved=(.*)$', log, re.M)
    if not m:
        return None
    return dict(appearance=m.group(1), accent=m.group(2), language=m.group(3), resolved=m.group(4).strip())


def verify(variant, log, exit_status):
    """Return a list of reasons the run is red; empty means green."""
    problems = []
    got = parse_variant(log)
    if got is None:
        problems.append('no VARIANT line: the treatment was not delivered')
    else:
        for key in ('appearance', 'accent', 'language'):
            want = getattr(variant, key)
            # The language request is a base code; the catalog may report a regional match.
            if key == 'language':
                ok = got[key].split('-')[0] == want
            elif key == 'accent':
                ok = got[key].lower() == want.lower()
            else:
                ok = got[key] == want
            if not ok:
                problems.append('%s requested %s but applied %s' % (key, want, got[key]))
        english = ACCENT_LABEL['en']
        if variant.language != 'en' and got['resolved'] == english:
            problems.append('catalog not applied: label still reads %r for %s' % (english, variant.language))
        expected = ACCENT_LABEL.get(variant.language)
        if expected and got['resolved'] != expected:
            problems.append('label %r, expected %r' % (got['resolved'], expected))
    for line in log.splitlines():
        if line.startswith('LAYOUTMATRIX: FAIL'):
            problems.append(line)
    if re.search(r'Unable to simultaneously satisfy constraints|Unable to activate constraint', log):
        problems.append('AppKit constraint conflict logged')
    if not re.search(r'^RESULT: PASS \(\d+/\d+\)$', log, re.M):
        problems.append('no passing RESULT line')
    if exit_status != 0:
        problems.append('exit status %s' % exit_status)
    return problems


def run_variant(variant, inject=None):
    temp = pathlib.Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip())
    scratch = pathlib.Path(tempfile.mkdtemp(prefix='pathem-variant-', dir=temp))
    env = dict(os.environ, PATHEM_LAYOUT_MATRIX_TEST='1', PATHEM_DEMO='1', PATHEM_RELEASE_TEST='1',
               PATHEM_CONFIG_DIR=str(scratch / 'config'), PATHEM_DEMO_ROOT=str(scratch / 'demo'),
               PATHEM_LAYOUT_MATRIX_OUT=str(scratch), PATHEM_DEMO_TORRENTS='1',
               PATHEM_LAYOUT_MATRIX_APPEARANCE=variant.appearance)
    env.pop('PATHEM_LAYOUT_MATRIX_INJECT', None)
    env.pop('PATHEM_LAYOUT_MATRIX_FULL', None)
    if variant.accent != 'default':
        env['PATHEM_LAYOUT_MATRIX_ACCENT'] = variant.accent
    if inject:
        env['PATHEM_LAYOUT_MATRIX_INJECT'] = inject
    started = time.monotonic()
    # Launched as a child with a hard timeout; the process is never matched by name.
    run = subprocess.run([str(BIN), '-AppleLanguages', '(%s)' % variant.language], env=env,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
    log = run.stdout.decode(errors='replace')
    (scratch / 'native.log').write_text(log)
    return log, run.returncode, time.monotonic() - started, scratch


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--control', action='store_true',
                        help='also run one injected defect under a variant; it must go red')
    parser.add_argument('--only', help='comma list of key=value filters (language, appearance)')
    args = parser.parse_args()
    cells = matrix()
    if args.only:
        wanted = dict(p.split('=') for p in args.only.split(','))
        cells = [c for c in cells if all(getattr(c, k) == v for k, v in wanted.items())]
    if not BIN.exists():
        raise SystemExit('RESULT: FAIL build the debug app first (%s missing)' % BIN)
    failed = 0
    for variant in cells:
        log, status, seconds, scratch = run_variant(variant)
        problems = verify(variant, log, status)
        if problems:
            failed += 1
            print('FAIL %-22s %.1fs  receipts %s' % (variant.name(), seconds, scratch))
            for p in problems[:6]:
                print('     ' + p)
        else:
            shutil.rmtree(scratch, ignore_errors=True)
            print('PASS %-22s %.1fs' % (variant.name(), seconds))
    if args.control:
        control = Variant('light', 'default', 'de')
        log, status, seconds, scratch = run_variant(control, inject='terminal-collapse')
        problems = verify(control, log, status)
        if problems and any('default-list-terminal check1' in p for p in problems):
            shutil.rmtree(scratch, ignore_errors=True)
            print('CONTROL red as required: terminal-collapse injected under de/light')
        else:
            failed += 1
            print('CONTROL NOT RED: injected defect passed under a variant; receipts %s' % scratch)
    print('RESULT: %s (%d variant(s) red)' % ('FAIL' if failed else 'PASS', failed))
    raise SystemExit(1 if failed else 0)


if __name__ == '__main__':
    main()
