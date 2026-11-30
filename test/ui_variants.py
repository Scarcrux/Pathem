#!/usr/bin/env python3
"""Locale, light/dark and accent UI pass over the layout-matrix machinery (Mission 53.8).

This module never launches the app. The window-opening runs happen only inside the macOS
VM through scripts/vm_gui_run.sh variants, which launches the debug app once per variant in
the three-cell layout sample (the same geometry checks as test/layout_matrix_sample.py) with
PATHEM_NO_ACTIVATE=1, the appearance and accent passed to the matrix and the language passed
as -AppleLanguages. The native side prints a VARIANT line with what it applied; `verify`
compares that to the request, so a variant that was never delivered is red rather than
silently the default. Reduced motion is covered separately by scripts/check_reduced_motion.py.

    python3 test/ui_variants.py plan                 # variant lines for the VM driver
    python3 test/ui_variants.py verify-dir DIR       # judge the logs the VM driver fetched
"""
import dataclasses
import pathlib
import re
import sys

INJECT_CONTROL = ('light', 'default', 'de', 'terminal-collapse')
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


def plan_lines():
    """name|appearance|accent|language|inject, one per run, control last."""
    lines = ['%s|%s|%s|%s|' % (v.name(), v.appearance, v.accent, v.language) for v in matrix()]
    a, acc, lang, inject = INJECT_CONTROL
    lines.append('control-%s-%s|%s|%s|%s|%s' % (lang, a, a, acc, lang, inject))
    return lines


def verify_dir(directory):
    """Judge fetched logs: <name>.log plus <name>.exit. Missing logs are red, never skipped."""
    directory = pathlib.Path(directory)
    failed = 0
    for line in plan_lines():
        name, appearance, accent, language, inject = line.split('|')
        variant = Variant(appearance, accent, language)
        log_path, exit_path = directory / (name + '.log'), directory / (name + '.exit')
        if not log_path.exists() or not exit_path.exists():
            failed += 1
            print('FAIL %-26s no log fetched (the VM run did not happen)' % name)
            continue
        log, status = log_path.read_text(errors='replace'), int(exit_path.read_text().strip() or 99)
        problems = verify(variant, log, status)
        if inject:
            # The injected defect must turn the named cell red; any other outcome is a broken control.
            ok = any('default-list-terminal check1' in p for p in problems) and parse_variant(log) is not None
            print('%s %-26s control: injected %s %s' % (
                'PASS' if ok else 'FAIL', name, inject, 'went red as required' if ok else 'DID NOT GO RED'))
            failed += 0 if ok else 1
        elif problems:
            failed += 1
            print('FAIL %-26s' % name)
            for p in problems[:6]:
                print('     ' + p)
        else:
            print('PASS %-26s' % name)
    print('RESULT: %s (%d red)' % ('FAIL' if failed else 'PASS', failed))
    return 1 if failed else 0


if __name__ == '__main__':
    if sys.argv[1:2] == ['plan']:
        print('\n'.join(plan_lines()))
    elif sys.argv[1:2] == ['verify-dir'] and len(sys.argv) == 3:
        sys.exit(verify_dir(sys.argv[2]))
    else:
        sys.exit('usage: ui_variants.py plan | verify-dir DIR')
