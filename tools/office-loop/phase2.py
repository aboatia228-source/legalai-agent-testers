#!/usr/bin/env python3
"""Phase 2, no uiautomator (the WebView's accessibility tree makes the dump hang).

office -> phone: the office adds a case; the phone's own pull must change the
home counter from 400 to 401, read off a screenshot.
phone -> office: record a session from the phone's quick-session sheet, then ask
the office whether the session count moved.
"""
import json, os, subprocess, time, urllib.request

OUT = os.environ.get('SHOTS', 'evidence')
SECRET = os.environ.get('OFFICE_UI_SECRET', '')
PKG = os.environ.get('APP_ID', 'com.legalai.lawyerpro.main')
OFFICE = 'http://127.0.0.1:3000'
LOG = []
MARK = os.environ.get('GITHUB_RUN_ID', 'run')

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

def swipe(x1, y1, x2, y2, ms=400, wait=2.0):
    adb('shell', 'input', 'swipe', str(x1), str(y1), str(x2), str(y2), str(ms)); time.sleep(wait)

def office(path, method='GET', body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(OFFICE + path, data=data, method=method,
                                 headers={'x-legalai-office-ui': SECRET, 'content-type': 'application/json'})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode('utf-8', 'replace'))

def counts():
    d = office('/api/sync')
    return len(d.get('clients') or []), len(d.get('cases') or []), len(d.get('sessions') or d.get('hearings') or [])

def main():
    c0, k0, s0 = counts()
    log(f'office before: clients={c0} cases={k0} sessions={s0}')

    # ---------- office -> phone ----------
    cases = office('/api/sync').get('cases') or []
    base = dict(cases[0]) if cases else {}
    marker = f'قضية من المكتب {MARK}'
    new_case = {
        'id': f'case_runner_{MARK}',
        'client': base.get('client') or 'عميل تجريبي',
        'opp': base.get('opp') or 'خصم تجريبي',
        'court': base.get('court') or 'محكمة بلقاس الجزئية',
        'sub': 'مدني',
        'case_number': f'9{MARK[-4:]}',
        'year': '2026',
        'status': 'متداولة',
        'notes': marker,
        'updatedAt': int(time.time() * 1000),
    }
    resp = office('/api/sync', 'POST', {'cases': [new_case], 'channel': 'office'})
    log('office added a case: ' + json.dumps(resp, ensure_ascii=False)[:200])
    time.sleep(30)  # the phone pulls on its own cycle
    adb('shell', 'input', 'keyevent', 'KEYCODE_HOME'); time.sleep(1)
    adb('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1'); time.sleep(12)
    shot('20-home-after-office-case.png')
    c1, k1, s1 = counts()
    log(f'office after the case: cases={k1}')

    # ---------- phone -> office ----------
    tap(550, 615, 4)          # «قيد جلسة بالاول» on the home card
    shot('21-quick-form.png')
    tap(540, 886, 1)          # رقم الدعوى / القضية
    adb('shell', 'input', 'text', f'9{MARK[-4:]}'); time.sleep(1)
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK'); time.sleep(1)
    shot('22-form-filled.png')
    swipe(540, 1900, 540, 900); swipe(540, 1900, 540, 900)
    shot('23-form-scrolled.png')
    tap(540, 2100, 3)         # the save control at the bottom of the sheet
    shot('24-after-save.png')
    time.sleep(20)            # let the push land
    c2, k2, s2 = counts()
    log(f'office after the phone action: sessions={s2} (was {s0})')
    log('phone -> office: ' + ('ARRIVED' if s2 > s0 else 'not seen at the office yet'))
    open(os.path.join(OUT, 'phase2-log.txt'), 'w', encoding='utf-8').write('\n'.join(LOG) + '\n')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
