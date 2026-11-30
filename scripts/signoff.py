#!/usr/bin/env python3
"""Sign-off recorder (Mission 53.8).

Turns one `make e2e-env` run, plus the automated UI variant pass, into a dated PASS/SKIP/FAIL
table under docs/signoff/, and lists every leg that only a human or specific hardware can
sign off. The rules are deliberately one-way:

  * A SKIP row stays SKIP. Nothing here converts it, and a boundary that is merely detected
    (an attached disk, a USB phone) is annotated "detection only", never read as exercised.
  * A manual leg is PENDING until a person records it in docs/signoff/manual-legs.json with
    who, when and a note. PASS without all three is rejected.
  * Exit status is 1 when any row is FAIL, or when no rows could be parsed.

    scripts/signoff.py from-log LOG|--no-env [--ui-log LOG] [--ui-venue TEXT] [--env-venue TEXT]
    scripts/signoff.py legs                      # print the manual checklist

Nothing here launches Pathem. Window-opening legs run only in the macOS VM
(scripts/vm_gui_run.sh variants), and the environmental run opens windows too, so the recorder
takes their logs and labels the venue each row came from. With --no-env the environmental run
is recorded as one SKIP row ("not run in this session"), never as a pass.
"""
import argparse
import dataclasses
import datetime
import json
import pathlib
import platform
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT_DIR = ROOT / 'docs' / 'signoff'
RECORD = OUT_DIR / 'manual-legs.json'
STATUSES = ('PASS', 'SKIP', 'FAIL')
MANUAL_STATUSES = ('PASS', 'SKIP', 'FAIL')

# id, what a human does. Order is the order of the checklist.
MANUAL_LEGS = [
    ('external-ax', 'External accessibility tree: with Accessibility granted to the terminal, run test/environmental/accessibility_probe.swift against a running app and walk every view with VoiceOver'),
    ('icloud-online-only', 'Online-only iCloud: set PATHEM_ICLOUD_EVICTION_LIVE=1 and PATHEM_ICLOUD_ROOT on a Mac signed in to iCloud Drive; confirm Download Now / Remove Download on a real item'),
    ('removable-storage', 'Removable storage: with a disposable external disk, copy, move, eject and re-mount in Pathem; confirm Eject in the sidebar, file menu and empty-space menu'),
    ('iphone-usb', 'iPhone over USB: unlocked and trusted; browse, pull and push through the AFC client'),
    ('android-usb', 'Android over USB: USB debugging on; browse and transfer through the ADB client'),
    ('transmission', 'Transmission interop: set PATHEM_TRANSMISSION_DAEMON and PATHEM_TRANSMISSION_REMOTE and run make e2e-env'),
    ('dht-router', 'Public DHT and router port mapping: set PATHEM_DHT_LIVE=1 and PATHEM_ROUTER_LIVE=1 on a home network'),
    ('spotlight-optins', 'Spotlight and provider opt-ins: set PATHEM_SPOTLIGHT_LIVE, PATHEM_SPOTLIGHT_SCOPE and PATHEM_PROVIDER_TREE_ROOT on an indexed volume'),
    ('second-mac', 'Second Mac: install the notarized build on a clean Mac (first launch, Full Disk Access guide, update check)'),
    ('voiceover-walk', 'VoiceOver without the pointer: both panes, sidebar, toolbar, transfer queue, settings, conflict dialog'),
    ('native-locale-review', 'Native speaker review of fr, de, es, ja, zh-Hans: first run, menus, settings, errors, truncation'),
    ('reduce-motion-runtime', 'Reduce Motion on in System Settings: relaunch and confirm nothing animates (static guard covers only code sites)'),
]
LEG_IDS = [leg for leg, _ in MANUAL_LEGS]

# Environmental row name (lowercase substring) to the manual leg that closes it.
ROW_TO_LEG = [
    ('accessibility', 'external-ax'),
    ('icloud', 'icloud-online-only'),
    ('external storage', 'removable-storage'),
    ('mobile device', 'iphone-usb'),
    ('transmission', 'transmission'),
    ('dht', 'dht-router'),
    ('router', 'dht-router'),
    ('spotlight', 'spotlight-optins'),
    ('provider', 'spotlight-optins'),
]
# These PASS rows only prove a device is visible, not that Pathem used it.
DETECTION_ONLY = ('physical external storage', 'physical mobile device')

ANSI = re.compile(r'\x1b\[[0-9;]*m')
ROW = re.compile(r'^\s{2}(PASS|SKIP|FAIL)\s{2}(.+?)(?:\s{2,}(.*))?$')


class SignoffError(Exception):
    pass


@dataclasses.dataclass
class Row:
    status: str
    name: str
    detail: str = ''
    source: str = 'e2e-env'


def parse_env_log(text, source='e2e-env'):
    rows = []
    for raw in text.splitlines():
        m = ROW.match(ANSI.sub('', raw).rstrip())
        if m:
            rows.append(Row(m.group(1), m.group(2).strip(), (m.group(3) or '').strip(), source))
    if not rows:
        raise SignoffError('no PASS/SKIP/FAIL rows found in the log; refusing to record an empty run')
    return rows


def parse_ui_log(text, venue='VM'):
    """Rows from `test/ui_variants.py verify-dir` (PASS/FAIL <name>, control lines included)."""
    rows = []
    for raw in text.splitlines():
        m = re.match(r'^(PASS|FAIL)\s+(\S+)\s*(.*)$', raw)
        if m:
            detail = (m.group(3).strip() + ' [' + venue + ']').strip()
            rows.append(Row(m.group(1), 'ui variant ' + m.group(2), detail, 'ui-variants'))
    if not rows:
        raise SignoffError('no variant rows found in the UI log')
    return rows


def tally(rows):
    counts = {s: 0 for s in STATUSES}
    for row in rows:
        counts[row.status] += 1
    return counts


def manual_leg_for(row):
    if row.status == 'PASS':
        return None
    lowered = row.name.lower()
    for needle, leg in ROW_TO_LEG:
        if needle in lowered:
            return leg
    return None


def validate_record(record):
    for leg, entry in record.items():
        if leg not in LEG_IDS:
            raise SignoffError('unknown manual leg %r' % leg)
        if entry.get('status') not in MANUAL_STATUSES:
            raise SignoffError('%s: status must be one of %s' % (leg, ', '.join(MANUAL_STATUSES)))
        for field in ('by', 'date', 'note'):
            if not str(entry.get(field, '')).strip():
                raise SignoffError('%s: a recorded status needs %r' % (leg, field))


def manual_table(record):
    validate_record(record)
    table = []
    for leg, text in MANUAL_LEGS:
        entry = record.get(leg)
        table.append({'id': leg, 'what': text,
                      'status': entry['status'] if entry else 'PENDING',
                      'by': entry['by'] if entry else '', 'date': entry['date'] if entry else '',
                      'note': entry['note'] if entry else ''})
    return table


def exit_status(rows, ui_rows):
    return 1 if any(r.status == 'FAIL' for r in list(rows) + list(ui_rows)) else 0


def _cell(text):
    return text.replace('|', '\\|').replace('\n', ' ')


def render(date, commit, host, rows, ui_rows, manual):
    all_rows = list(rows) + list(ui_rows)
    c = tally(all_rows)
    lines = [
        '# Sign-off %s' % date, '',
        'Build `%s` on %s. Generated by `scripts/signoff.py`; do not edit the tables by hand.' % (commit, host), '',
        '**Automated rows: %d PASS, %d SKIP, %d FAIL.** A SKIP is a boundary that was absent or not opted in. '
        'It is not a pass and stays open below.' % (c['PASS'], c['SKIP'], c['FAIL']), '',
        '## Environmental run (`make e2e-env`) and UI variants', '',
        '| Status | Check | Detail | Needs manual leg |', '|---|---|---|---|']
    for row in all_rows:
        detail = row.detail
        if row.status == 'PASS' and row.name in DETECTION_ONLY:
            detail = (detail + ' (detection only, not exercised)').strip()
        leg = manual_leg_for(row) or ''
        if row.name in DETECTION_ONLY and not leg:
            leg = 'removable-storage' if 'storage' in row.name else 'iphone-usb'
        lines.append('| %s | %s | %s | %s |' % (row.status, _cell(row.name), _cell(detail), leg))
    lines += ['', '## Manual legs', '',
              'PENDING means nobody has recorded it. Record in `docs/signoff/manual-legs.json`.', '',
              '| Status | Leg | Recorded by | Date | Note |', '|---|---|---|---|---|']
    for leg in manual:
        lines.append('| %s | `%s` %s | %s | %s | %s |' % (
            leg['status'], leg['id'], _cell(leg['what']), _cell(leg['by']), leg['date'], _cell(leg['note'])))
    return '\n'.join(lines) + '\n'


def write(out_dir, date, doc):
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / ('SIGNOFF-%s.md' % date)
    path.write_text(doc)
    return path


def _git_commit():
    try:
        out = subprocess.check_output(['git', '-C', str(ROOT), 'rev-parse', '--short', 'HEAD'], text=True).strip()
        dirty = subprocess.run(['git', '-C', str(ROOT), 'diff', '--quiet', 'HEAD']).returncode != 0
        return out + ('-dirty' if dirty else '')
    except Exception:
        return 'unknown'


def _record():
    if not RECORD.exists():
        return {}
    return json.loads(RECORD.read_text())


def record_from(env_text, ui_text, date, env_venue='host, run by the owner', ui_venue='VM commandem-tahoe27-qa'):
    if env_text is None:
        rows = [Row('SKIP', 'environmental run (make e2e-env)',
                    'not run in this session; opens windows, so not on the host', 'e2e-env')]
    else:
        rows = parse_env_log(env_text)
        for row in rows:
            row.detail = (row.detail + ' [' + env_venue + ']').strip()
    ui_rows = parse_ui_log(ui_text, ui_venue) if ui_text else []
    host = 'macOS %s (%s)' % (platform.mac_ver()[0] or 'unknown', platform.machine())
    doc = render(date, _git_commit(), host, rows, ui_rows, manual_table(_record()))
    path = write(OUT_DIR, date, doc)
    print(doc)
    print('Wrote %s' % path)
    return exit_status(rows, ui_rows)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest='cmd', required=True)
    log = sub.add_parser('from-log')
    log.add_argument('log', nargs='?')
    log.add_argument('--no-env', action='store_true')
    log.add_argument('--ui-log')
    log.add_argument('--ui-venue', default='VM commandem-tahoe27-qa')
    log.add_argument('--env-venue', default='host, run by the owner')
    log.add_argument('--date')
    sub.add_parser('legs')
    a = p.parse_args()
    if a.cmd == 'legs':
        for leg, text in MANUAL_LEGS:
            print('- [ ] %s: %s' % (leg, text))
        return 0
    if bool(a.log) == bool(a.no_env):
        p.error('give either an environmental LOG or --no-env')
    date = a.date or datetime.date.today().isoformat()
    try:
        env = None if a.no_env else pathlib.Path(a.log).read_text()
        ui = pathlib.Path(a.ui_log).read_text() if a.ui_log else ''
        return record_from(env, ui, date, a.env_venue, a.ui_venue)
    except SignoffError as error:
        print('RESULT: FAIL ' + str(error))
        return 1


if __name__ == '__main__':
    sys.exit(main())
