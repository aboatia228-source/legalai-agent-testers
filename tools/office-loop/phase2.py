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
    shot('30-quick-form.png')
    tap(540, 688, 1)                       # اسم الموكل (required even without the asterisk)
    adb('shell', 'input', 'text', 'عميل اختبار'); time.sleep(2)
    tap(540, 886, 1)                       # رقم الدعوى / القضية
    adb('shell', 'input', 'text', '92375'); time.sleep(3)
    shot('31-typed.png')
    tap(540, 940, 3)                       # take the suggestion (fills client/court/date)
    shot('32-suggestion-taken.png')

    # no ESC and no BACK: on this sheet a BACK closes the whole form and the session is lost
    for step in range(1, 4):
        adb('shell', 'input', 'swipe', '540', '1700', '540', '900', '400'); time.sleep(1.5)
        shot(f'34-scrolled-{step}.png')

    # the sheet's own footer: «قيد الجلسة» (primary, on the left in RTL) and «إلغاء» (right)
    for attempt, spot in enumerate([(243, 2085), (250, 2090)], start=1):
        tap(*spot, wait=1.5)
        shot(f'35-save-{attempt}.png')
        time.sleep(12)
        s1 = sessions()
        log(f'save attempt {attempt} at {spot}: sessions at the office = {s1} (was {s0})')
        if s1 > s0:
            log('phone -> office: ARRIVED')
            shot('36-saved.png')
            break
        if attempt == 1:
            tap(550, 615, 4)          # reopen the sheet if the first tap closed it
            tap(540, 688, 1)
            adb('shell', 'input', 'text', 'عميل اختبار'); time.sleep(1.5)
            tap(540, 886, 1)
            adb('shell', 'input', 'text', '92376'); time.sleep(2)
            for _ in range(3):
                adb('shell', 'input', 'swipe', '540', '1700', '540', '900', '400'); time.sleep(1.2)
            shot('34b-scrolled-again.png')

    open(os.path.join(OUT, 'phase2-log.txt'), 'w', encoding='utf-8').write('\n'.join(LOG) + '\n')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
