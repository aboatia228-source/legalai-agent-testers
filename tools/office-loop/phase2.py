#!/usr/bin/env python3
"""Phase 2b: phone -> office only (office -> phone was proven by the 400 -> 401 counter).

Records a session from the phone's quick-session sheet: type a case number, take
the suggestion, dismiss the keyboard, scroll, save, then ask the office whether
the session count moved.
"""
import json, os, subprocess, time, urllib.request

OUT = os.environ.get('SHOTS', 'evidence')
SECRET = os.environ.get('OFFICE_UI_SECRET', '')
OFFICE = 'http://127.0.0.1:3000'
LOG = []

def log(m):
    line = f'[{time.strftime("%H:%M:%S")}] {m}'
    print(line, flush=True); LOG.append(line)

def adb(*a, t=25):
    try:
        return subprocess.run(['adb', *a], capture_output=True, text=True, timeout=t).stdout
    except subprocess.TimeoutExpired:
        log('adb timed out: ' + ' '.join(a)); return ''

def shot(name):
    p = os.path.join(OUT, name)
    with open(p, 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True).stdout)
    log(f'screenshot {p}')

def tap(x, y, wait=2.0):
    adb('shell', 'input', 'tap', str(x), str(y)); time.sleep(wait)

def swipe(y1, y2, wait=1.5):
    adb('shell', 'input', 'swipe', '540', str(y1), '540', str(y2), '400'); time.sleep(wait)

def office(path, method='GET', body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(OFFICE + path, data=data, method=method,
                                 headers={'x-legalai-office-ui': SECRET, 'content-type': 'application/json'})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode('utf-8', 'replace'))

def sessions():
    d = office('/api/sync')
    return len(d.get('sessions') or d.get('hearings') or [])

def main():
    s0 = sessions()
    log(f'sessions at the office before: {s0}')

    tap(550, 615, 4)                       # «قيد جلسة بالاول»
    shot('40-quick-form.png')
    # no typing: the sheet wants a client and a case picked from its own lists
    # one dropdown carries both: each case row names its client, so picking a case
    # fills the client too — no typing, no Arabic through adb
    tap(540, 886, 2)                       # رقم الدعوى / القضية: first tap focuses
    tap(540, 886, 3)                       # second tap opens the list of the office's cases
    shot('41-case-dropdown.png')
    tap(540, 1090, 3)                      # first case in the list
    shot('42-case-picked.png')
    tap(624, 1798, 2)                      # CANCEL, if a native date picker opened instead
    shot('42-case-picked.png')
    for step in range(1, 4):
        adb('shell', 'input', 'swipe', '540', '1700', '540', '900', '400'); time.sleep(2.0)
    shot('45-scrolled.png')
    time.sleep(3)                          # let the scroll settle before tapping
    for attempt, spot in enumerate([(243, 2085), (243, 2085)], start=1):
        tap(*spot, wait=1.5)
        shot(f'46-save-{attempt}.png')
        time.sleep(12)
        s1 = sessions()
        log(f'save attempt {attempt} at {spot}: sessions at the office = {s1} (was {s0})')
        if s1 > s0:
            log('phone -> office: ARRIVED')
            shot('47-saved.png')
            break

    open(os.path.join(OUT, 'phase2-log.txt'), 'w', encoding='utf-8').write('\n'.join(LOG) + '\n')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
