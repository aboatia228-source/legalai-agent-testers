#!/usr/bin/env python3
"""Walks a list of screen targets on the emulator and saves one screenshot per target.

SCREENS: one target per line, `name|action`. Actions:
  start            launch (or relaunch) the app
  tap:X,Y          tap a point
  back             KEYCODE_BACK
  wait:MS          wait
  swipe:X1,Y1,X2,Y2[,MS]   swipe

A target fails (and the run fails at the end, naming it) when:
  - the app is not the focused window after the action, or
  - the screen did not change from the previous one (the tap did nothing), or
  - the screenshot is blank.

Writes evidence/<n>-<slug>.png and evidence/manifest.json.
"""
import hashlib, json, os, re, subprocess, sys, time

PKG = os.environ.get('APP_ID', 'com.legalai.lawyerpro.main')
OUT = os.environ.get('SHOTS', 'evidence')
SETTLE = int(os.environ.get('SETTLE_MS', '2500'))
RAW = os.environ.get('SCREENS', '').strip()
os.makedirs(OUT, exist_ok=True)

def adb(*a, t=30):
    try:
        return subprocess.run(['adb', *a], capture_output=True, text=True, timeout=t).stdout
    except subprocess.TimeoutExpired:
        print(f'  adb timed out: {" ".join(a)}', flush=True)
        return ''

def shot(path):
    with open(path, 'wb') as f:
        f.write(subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True).stdout)

def fingerprint(path):
    """A cheap fingerprint: Pillow is on the runner; fall back to a byte hash."""
    try:
        from PIL import Image, ImageStat
        im = Image.open(path).convert('L').resize((32, 64))
        px = list(im.getdata())
        stat = ImageStat.Stat(im)
        mean = sum(px) / len(px)
        return {'hash': hashlib.sha1(bytes(px)).hexdigest()[:16], 'mean': round(mean, 2), 'sd': round(stat.stddev[0], 2)}
    except Exception as e:
        data = open(path, 'rb').read()
        return {'hash': hashlib.sha1(data).hexdigest()[:16], 'mean': None, 'sd': None, 'note': repr(e)}

def focused_package():
    out = adb('shell', 'dumpsys', 'window', 'displays')
    m = re.search(r'mCurrentFocus=Window\{[^}]*\s(\S+)/(\S+)\}', out)
    if m:
        return m.group(1)
    m = re.search(r'(\S+)/(\S+)\s*$', out, re.M)
    return m.group(1) if m else ''

def do(action):
    a = action.strip()
    if a == 'start':
        adb('shell', 'am', 'force-stop', PKG)
        time.sleep(1)
        adb('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1')
        return True
    if a == 'back':
        adb('shell', 'input', 'keyevent', 'KEYCODE_BACK'); return True
    if a.startswith('tap:'):
        x, y = a[4:].split(',')[:2]
        adb('shell', 'input', 'tap', x.strip(), y.strip()); return True
    if a.startswith('wait:'):
        time.sleep(int(a[5:]) / 1000); return True
    if a.startswith('swipe:'):
        parts = a[6:].split(',')
        ms = parts[4] if len(parts) > 4 else '400'
        adb('shell', 'input', 'swipe', parts[0], parts[1], parts[2], parts[3], ms); return True
    return False

def slug(s):
    s = re.sub(r'[^\w\u0600-\u06FF-]+', '-', s).strip('-')
    return s[:40] or 'screen'

def main():
    targets = []
    for line in RAW.splitlines():
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        name, _, action = line.partition('|')
        targets.append((name.strip(), (action or 'wait:0').strip()))
    if not targets:
        print('::error::no screen targets given'); return 2

    results, prev = [], None
    for i, (name, action) in enumerate(targets, start=1):
        path = os.path.join(OUT, f'{i:02d}-{slug(name)}.png')
        ok = do(action)
        time.sleep(SETTLE / 1000)
        shot(path)
        fp = fingerprint(path)
        fg = focused_package()
        reason = ''
        if not ok:
            reason = f'unknown action "{action}"'
        elif fg and PKG not in fg:
            reason = f'the app is not in front after the action (focused: {fg})'
        elif fp.get('sd') is not None and fp['sd'] < 2:
            reason = 'the screenshot is blank'
        elif prev and fp['hash'] == prev and not action.startswith('wait:'):
            reason = 'the screen did not change: the tap opened nothing'
        status = 'ok' if not reason else 'failed'
        print(f'[{i}/{len(targets)}] {name}: {status}{(" — " + reason) if reason else ""}', flush=True)
        results.append({'index': i, 'name': name, 'action': action, 'screenshot': path,
                        'status': status, 'reason': reason, 'fingerprint': fp, 'focused': fg})
        prev = fp['hash']

    with open(os.path.join(OUT, 'manifest.json'), 'w', encoding='utf-8') as f:
        json.dump({'app': PKG, 'settle_ms': SETTLE, 'screens': results}, f, ensure_ascii=False, indent=2)

    failed = [r for r in results if r['status'] != 'ok']
    print(f'\n{len(results) - len(failed)}/{len(results)} screens captured')
    if failed:
        for r in failed:
            print(f'::error::screen "{r["name"]}" did not open: {r["reason"]}')
        return 1
    return 0

if __name__ == '__main__':
    sys.exit(main())
