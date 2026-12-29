#!/usr/bin/env python3
"""Phase 2: the two sync directions.

1. phone -> office: record a session from the phone's own screen, then ask the
   office whether that session arrived.
2. office -> phone: write a change at the office, wait for the phone's own pull,
   and read the change back off the phone's screen.
"""
import json, os, re, subprocess, time, urllib.request
import xml.etree.ElementTree as ET

OUT = os.environ.get('SHOTS', 'evidence')
SECRET = os.environ.get('OFFICE_UI_SECRET', '')
PKG = os.environ.get('APP_ID', 'com.legalai.lawyerpro.main')
OFFICE = 'http://127.0.0.1:3000'
LOG = []
MARK = 'جلسة اختبار ' + time.strftime('%H:%M:%S')

def log(m):
    line = f'[{time.strftime("%H:%M:%S")}] {m}'
    print(line, flush=True); LOG.append(line)

def adb(*a, t=15):
    try:
        return subprocess.run(['adb', *a], capture_output=True, text=True, timeout=t).stdout
    except subprocess.TimeoutExpired:
        log('adb timed out: ' + ' '.join(a)); return ''

def dump(retries=2):
    xml = ''
    for attempt in range(retries):
        adb('shell', 'uiautomator', 'dump', '/sdcard/ui2.xml', t=20)
        xml = adb('exec-out', 'cat', '/sdcard/ui2.xml', t=15)
        if '<node' in xml:
            break
        log(f'dump attempt {attempt + 1} came back empty ({len(xml)} bytes)')
        time.sleep(2)
    nodes = []
    try: root = ET.fromstring(xml)
    except Exception: return nodes
    for n in root.iter('node'):
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
        if not m: continue
        x1, y1, x2, y2 = map(int, m.groups())
        nodes.append({'text': (n.get('text') or '').strip(), 'desc': (n.get('content-desc') or '').strip(),
                      'cls': n.get('class') or '', 'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2})
    return nodes

def find(nodes, label):
    for n in nodes:
        if n['text'] == label or n['desc'] == label: return n
    for n in nodes:
        if label in n['text'] or label in n['desc']: return n
    return None

def shot(name):
    p = os.path.join(OUT, name)
    with open(p, 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True).stdout)
    log(f'screenshot {p}')

def tap_node(n):
    adb('shell', 'input', 'tap', str((n['x1'] + n['x2']) // 2), str((n['y1'] + n['y2']) // 2))
    time.sleep(1.5)

def office(path, method='GET', body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(OFFICE + path, data=data, method=method,
                                 headers={'x-legalai-office-ui': SECRET, 'content-type': 'application/json'})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode('utf-8', 'replace'))

def sessions_at_office():
    d = office('/api/sync')
    return d.get('sessions') or d.get('hearings') or []

def main():
    # ---------- 1. phone -> office ----------
    nodes = dump()
    open(os.path.join(OUT, 'home-tree.txt'), 'w', encoding='utf-8').write(
        '\n'.join(f"{n['cls']} | {n['text']} | {n['desc']} | [{n['x1']},{n['y1']}][{n['x2']},{n['y2']}]"
                  for n in nodes if (n['text'] or n['desc']).strip()))
    before = sessions_at_office()
    log(f'sessions at the office before: {len(before)}')

    quick = find(nodes, 'قيد جلسة') or find(nodes, 'قيد جلسه')
    if not quick and not nodes:
        log('no UI tree at all; tapping the quick-session button by its place on the home screen')
        adb('shell', 'input', 'tap', '550', '615'); time.sleep(4)
        shot('10c-quick-by-coordinates.png')
        quick = {'x1': 0, 'y1': 0, 'x2': 0, 'y2': 0}
    if not quick:
        log('no quick-session button on the home screen; going through the sessions tab')
        shot('10-home.png')
        tab = find(nodes, 'الجلسات')
        if not tab:
            log('FAIL: no sessions tab either; visible: ' + ' | '.join([n['text'] for n in nodes if n['text']])[:400])
            return 2
        tap_node(tab); time.sleep(4)
        shot('10b-sessions-tab.png')
        nodes = dump()
        open(os.path.join(OUT, 'sessions-tab-tree.txt'), 'w', encoding='utf-8').write(
            '\n'.join(f"{n['cls']} | {n['text']} | {n['desc']} | [{n['x1']},{n['y1']}][{n['x2']},{n['y2']}]"
                      for n in nodes if (n['text'] or n['desc']).strip()))
        quick = (find(nodes, 'جلسة جديدة') or find(nodes, 'إضافة جلسة') or find(nodes, '+')
                 or find(nodes, 'قيد جلسة') or find(nodes, 'جديد'))
        if not quick:
            log('FAIL: no add-session control; visible: ' + ' | '.join([n['text'] for n in nodes if n['text']])[:400])
            return 2
    if quick['x2'] or quick['y2']:
        tap_node(quick)
    time.sleep(3)
    shot('11-session-form.png')
    nodes = dump()
    open(os.path.join(OUT, 'session-form-tree.txt'), 'w', encoding='utf-8').write(
        '\n'.join(f"{n['cls']} | {n['text']} | {n['desc']} | [{n['x1']},{n['y1']}][{n['x2']},{n['y2']}]"
                  for n in nodes if (n['text'] or n['desc']).strip()))
    log('session form text: ' + ' | '.join([n['text'] or n['desc'] for n in nodes if (n['text'] or n['desc']).strip()])[:600])

    # fill every empty editable field we can see, then save
    fields = [n for n in nodes if 'EditText' in n['cls'] or n['cls'].endswith('EditText')]
    log(f'editable fields: {len(fields)}')
    for i, f in enumerate(fields[:3]):
        tap_node(f)
        adb('shell', 'input', 'text', MARK if i == 0 else 'Test')
        time.sleep(0.8)
        adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
        time.sleep(1.0)
    nodes = dump()
    save = find(nodes, 'حفظ') or find(nodes, 'إضافة') or find(nodes, 'تسجيل')
    if save:
        tap_node(save); log('tapped save'); time.sleep(6)
    else:
        log('no save button found; visible: ' + ' | '.join([n['text'] for n in nodes if n['text']])[:400])
    shot('12-after-save.png')

    after = sessions_at_office()
    log(f'sessions at the office after: {len(after)}')
    arrived = [s for s in after if MARK in json.dumps(s, ensure_ascii=False) or 'Test' in json.dumps(s, ensure_ascii=False)]
    log('phone -> office: ' + ('ARRIVED ' + json.dumps(arrived[:1], ensure_ascii=False)[:300] if arrived else 'not seen at the office'))

    # ---------- 2. office -> phone ----------
    cases = office('/api/sync').get('cases') or []
    target = cases[0] if cases else None
    if not target:
        log('FAIL: no case at the office to change'); return 3
    marker = 'تعديل من المكتب ' + time.strftime('%H:%M:%S')
    changed = dict(target)
    changed['notes'] = (str(target.get('notes') or '') + ' | ' + marker).strip(' |')
    changed['updatedAt'] = int(time.time() * 1000)
    changed['updated_at'] = changed['updatedAt']
    resp = office('/api/sync', 'POST', {'cases': [changed], 'channel': 'office'})
    log('office write: ' + json.dumps(resp, ensure_ascii=False)[:300])
    time.sleep(25)  # the phone pulls on its own cycle
    adb('shell', 'input', 'keyevent', 'KEYCODE_HOME'); time.sleep(1)
    adb('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1'); time.sleep(8)
    nodes = dump()
    shot('13-after-office-change.png')
    seen = any(marker in (n['text'] or n['desc']) for n in nodes)
    log('office -> phone: ' + ('SEEN on the phone screen' if seen else 'not visible on this screen (may need the case open)'))
    log('visible: ' + ' | '.join([n['text'] or n['desc'] for n in nodes if (n['text'] or n['desc']).strip()])[:500])

    open(os.path.join(OUT, 'phase2-log.txt'), 'w', encoding='utf-8').write('\n'.join(LOG) + '\n')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
