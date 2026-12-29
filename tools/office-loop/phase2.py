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
    tap(540, 886, 1)                       # رقم الدعوى / القضية
    adb('shell', 'input', 'text', '92375'); time.sleep(3)
    shot('31-typed.png')
    tap(540, 940, 3)                       # take the suggestion (fills client/court/date)
    shot('32-suggestion-taken.png')
    adb('shell', 'input', 'keyevent', '111'); time.sleep(1.5)   # ESC: close the keyboard
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK'); time.sleep(1.5)
    shot('33-keyboard-closed.png')

    for attempt in (1, 2, 3):
        swipe(1900, 900); swipe(1900, 900)
        shot(f'34-scrolled-{attempt}.png')
        tap(540, 2130, 4)
        shot(f'35-after-save-{attempt}.png')
        time.sleep(8)
        s1 = sessions()
        log(f'attempt {attempt}: sessions at the office = {s1} (was {s0})')
        if s1 > s0:
            log('phone -> office: ARRIVED')
            break
    else:
        log('phone -> office: not seen at the office')

    open(os.path.join(OUT, 'phase2-log.txt'), 'w', encoding='utf-8').write('\n'.join(LOG) + '\n')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
