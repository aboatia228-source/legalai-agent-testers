#!/usr/bin/env python3
"""Drives the paired phone through the real pairing flow with adb only (no model).

Flow: launch -> type the office address -> type the pairing code the office issued
-> tap "اربط الجهاز بالمكتب" -> wait for the pairing screen to go away -> dump what
the app shows next, with screenshots at each step.
"""
import os, re, subprocess, sys, time
import xml.etree.ElementTree as ET

ADDRESS = os.environ.get('OFFICE_ADDRESS', '10.0.2.2:3000')
CODE = os.environ['PAIRING_CODE']
PKG = os.environ.get('APP_ID', 'com.legalai.lawyerpro.main')
OUT = os.environ.get('SHOTS', 'evidence')
os.makedirs(OUT, exist_ok=True)
LOG = []

def log(msg):
    line = f'[{time.strftime("%H:%M:%S")}] {msg}'
    print(line, flush=True)
    LOG.append(line)

def sh(cmd, timeout=60):
    return subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, text=True, timeout=timeout)

def adb(*args):
    return sh(['adb', *args]).stdout

def dump():
    adb('shell', 'uiautomator', 'dump', '/sdcard/ui.xml')
    xml = adb('exec-out', 'cat', '/sdcard/ui.xml')
    nodes = []
    try:
        root = ET.fromstring(xml)
    except Exception:
        return nodes
    for n in root.iter('node'):
        b = n.get('bounds') or ''
        m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', b)
        if not m:
            continue
        x1, y1, x2, y2 = map(int, m.groups())
        nodes.append({
            'text': (n.get('text') or '').strip(),
            'desc': (n.get('content-desc') or '').strip(),
            'cls': n.get('class') or '',
            'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2,
        })
    return nodes

def texts(nodes):
    return [n['text'] or n['desc'] for n in nodes if (n['text'] or n['desc']).strip()]

def find(nodes, label):
    for n in nodes:
        if label in n['text'] or label in n['desc']:
            return n
    return None

def wait_for(label, seconds=45):
    end = time.time() + seconds
    while time.time() < end:
        nodes = dump()
        if find(nodes, label):
            return nodes
        time.sleep(2)
    return dump()

def shot(name):
    p = os.path.join(OUT, name)
    with open(p, 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True).stdout)
    log(f'screenshot {p} ({os.path.getsize(p)} bytes)')

def tap(x, y):
    adb('shell', 'input', 'tap', str(x), str(y))
    time.sleep(1.2)

def clear_and_type(x, y, value):
    tap(x, y)
    adb('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END')
    for _ in range(40):
        adb('shell', 'input', 'keyevent', 'KEYCODE_DEL')
    adb('shell', 'input', 'text', value)
    time.sleep(1.0)
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')  # hide the keyboard
    time.sleep(1.0)

def field_below(nodes, label, gap=140):
    n = find(nodes, label)
    if not n:
        return None
    cx = (n['x1'] + n['x2']) // 2
    return cx, n['y2'] + gap

def main():
    log(f'package={PKG} address={ADDRESS} code={CODE[:2]}***')
    adb('shell', 'am', 'force-stop', PKG)
    adb('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1')
    nodes = wait_for('عنوان جهاز المكتب', 60)
    if not find(nodes, 'عنوان جهاز المكتب'):
        log('FAIL: the pairing screen never appeared; visible text: ' + ' | '.join(texts(nodes))[:400])
        shot('00-no-pairing-screen.png')
        return 2
    log('pairing screen is up')
    shot('01-pairing-screen.png')

    pos = field_below(dump(), 'عنوان جهاز المكتب')
    if not pos:
        log('FAIL: no address field')
        return 2
    log(f'address field at {pos}')
    clear_and_type(*pos, ADDRESS)

    pos = field_below(dump(), 'كود الربط')
    if not pos:
        log('FAIL: no code field')
        return 2
    log(f'code field at {pos}')
    clear_and_type(*pos, CODE)
    shot('02-filled.png')

    nodes = dump()
    btn = find(nodes, 'اربط الجهاز بالمكتب')
    if not btn:
        log('FAIL: no pair button; visible text: ' + ' | '.join(texts(nodes))[:400])
        shot('02b-no-button.png')
        return 2
    tap((btn['x1'] + btn['x2']) // 2, (btn['y1'] + btn['y2']) // 2)
    log('tapped the pair button')

    # the pairing screen going away is the app's own signal that pairing landed
    end = time.time() + 90
    paired = False
    while time.time() < end:
        nodes = dump()
        if not find(nodes, 'اربط الجهاز بالمكتب'):
            paired = True
            break
        time.sleep(3)
    time.sleep(3)
    nodes = dump()
    shot('03-after-pair.png')
    log('paired screen visible: ' + ('yes' if paired else 'no'))
    log('visible text after pairing: ' + ' | '.join(texts(nodes))[:800])
    with open(os.path.join(OUT, 'after-pair-tree.txt'), 'w', encoding='utf-8') as f:
        for n in nodes:
            if (n['text'] or n['desc']).strip():
                f.write(f"{n['cls']} | {n['text']} | {n['desc']} | [{n['x1']},{n['y1']}][{n['x2']},{n['y2']}]\n")
    with open(os.path.join(OUT, 'drive-log.txt'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(LOG) + '\n')
    return 0 if paired else 3

if __name__ == '__main__':
    sys.exit(main())
