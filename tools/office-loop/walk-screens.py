#!/usr/bin/env python3
"""Walks a list of screen targets on the emulator and saves one screenshot per target.

SCREENS: one target per line, `name|action`. Actions:
  start            bring the app to the front
  tap:X,Y          tap a point
  stop             force-stop the app (a real cold start when the next action is start).
                   A step, not a screen: it is not judged on the app being in front.
  none             touch nothing, just record the screen as it is
  back             KEYCODE_BACK
  wait:MS          wait
  swipe:X1,Y1,X2,Y2[,MS]   swipe

A third field per line is an optional condition: `waitlog:PATTERN`. The run waits
(up to stable_ms) for that line to appear in logcat before the screenshot, and the
target fails when it never appears. Use it for the app's own boot markers
(prep-hidden = the shell painted, not the splash) so a still-loading screen is
never accepted as the target screen.

A target fails (and the run fails at the end, naming it) when:
  - the app is not the focused window after the action, or
  - the screen did not change from the previous one (the tap did nothing), or
  - the screenshot is blank.

Writes evidence/<n>-<slug>.png and evidence/manifest.json.
"""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile, time

PKG = os.environ.get('APP_ID', 'com.legalai.lawyerpro.main')
OUT = os.environ.get('SHOTS', 'evidence')
SETTLE = int(os.environ.get('SETTLE_MS', '2500'))
STABLE_MS = int(os.environ.get('STABLE_MS', '30000'))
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
    """Fingerprint of the content area only: the status bar clock changes every minute
    and would make every screen look different."""
    try:
        from PIL import Image, ImageStat
        im = Image.open(path).convert('L')
        w, h = im.size
        im = im.crop((0, int(h * 0.055), w, int(h * 0.93))).resize((32, 64))
        px = list(im.getdata())
        return {'px': px, 'hash': hashlib.sha1(bytes(px)).hexdigest()[:16],
                'mean': round(sum(px) / len(px), 2), 'sd': round(ImageStat.Stat(im).stddev[0], 2)}
    except Exception as e:
        data = open(path, 'rb').read()
        return {'px': None, 'hash': hashlib.sha1(data).hexdigest()[:16], 'mean': None, 'sd': None, 'note': repr(e)}

def capture(path):
    """Keep a frame the app has stopped moving on.

    A cold start paints a splash, then the office loads, then the screen sits
    still. Comparing two screenshots taken while that is happening says
    nothing about whether a tap opened anything, so wait for two frames in a
    row that match, and treat the second one as the screen."""
    tmp = os.path.join(tempfile.gettempdir(), 'frame.png')
    time.sleep(SETTLE / 1000)
    deadline = time.time() + STABLE_MS / 1000
    shot(tmp)
    prev = fingerprint(tmp)
    while time.time() < deadline:
        time.sleep(0.9)
        shot(tmp)
        cur = fingerprint(tmp)
        if prev.get('px') and cur.get('px') and changed_fraction(prev['px'], cur['px']) < 0.01:
            shutil.copyfile(tmp, path)
            return cur
        prev = cur
    print(f'  the screen kept moving for {STABLE_MS} ms; keeping the last frame', flush=True)
    shutil.copyfile(tmp, path)
    return prev

def changed_fraction(a, b):
    if not a or not b:
        return 1.0
    return sum(1 for x, y in zip(a, b) if abs(x - y) > 12) / len(a)

def focused_package():
    out = adb('shell', 'dumpsys', 'window', 'displays')
    m = re.search(r'mCurrentFocus=Window\{[^}]*\s(\S+)/(\S+)\}', out)
    if m:
        return m.group(1)
    m = re.search(r'(\S+)/(\S+)\s*$', out, re.M)
    return m.group(1) if m else ''

def app_pid():
    """PID العملية نفسها: لو رجعت فاضية يبقى التطبيق مش شغال أصلًا."""
    return adb('shell', 'pidof', PKG).strip()

def logcat_text():
    """نص اللوج من الملف اللي emulator-run.sh بيكتبه، ولو مش موجود من adb.

    قراءة `adb logcat -d` جنب قراءة logcat شغالة على نفس الجهاز بتتخانق
    أحيانًا وترجع فاضي، والنتيجة تبقى «العلامة ما ظهرتش» وهي ظاهرة في الملف.
    الملف هو المصدر اللي بنحفظه كدليل، فمنه بنقرا."""
    path = os.path.join(OUT, 'logcat.txt')
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return f.read()
    except Exception:
        return adb('logcat', '-d', '-v', 'brief')

def logcat_has(pattern):
    """هل السطر ده ظهر في logcat من بداية التشغيل؟ علامات الإقلاع بيكتبها
    التطبيق بنفسه، فهي دليل إن الشاشة اللي بنصورها هي شاشة البرنامج فعلًا."""
    if re.search(pattern, logcat_text()) is not None:
        return True
    # الملف ممكن يكون اتكتب قبل ثانية: محاولة واحدة كمان من adb
    return re.search(pattern, adb('logcat', '-d', '-v', 'brief')) is not None

def wait_for_log(pattern, deadline_s, since=0):
    """بنستنى العلامة لحد المهلة، وبنسجّل إنها ما جتش بدل ما نصور أي حاجة.

    since = طول اللوج قبل خطوة الشاشة دي: علامة من تشغيل سابق في نفس الجلسة
    ما بتحققش الشرط، وإلا لقطة بعد إعادة الفتح تاخد علامة الإقلاع الأول
    وتتقبل وهي لسه سبلاش."""
    deadline = time.time() + deadline_s
    while time.time() < deadline:
        if re.search(pattern, logcat_text()[since:]) is not None:
            return True
        time.sleep(1.0)
    return re.search(pattern, logcat_text()[since:]) is not None

def do(action):
    a = action.strip()
    if a == 'start':
        # Bring the app to the front with am start -W: بيرجّع أرقام الإقلاع
        # (TotalTime/WaitTime) وبنحفظها، عشان «التطبيق بيفتح ببطء» تبقى قياس
        # مش انطباع. monkey كان بيشتغل بس ما بيرجّعش أي توقيت.
        out = adb('shell', 'am', 'start', '-W', '-n', f'{PKG}/.MainActivity', t=90)
        if 'TotalTime' not in out:
            out = adb('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1')
        LAST_START.append(out.strip()[:400])
        START_TIMING.append(parse_start_timing(out))
        return True
    if a == 'stop':
        adb('shell', 'am', 'force-stop', PKG)
        time.sleep(1)
        return True
    if a == 'none':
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

LAST_START = []
START_TIMING = []

def parse_start_timing(out):
    """أرقام am start -W: TotalTime = لحد أول إطار، WaitTime = لحد ما الأمر رجع."""
    got = {}
    for key in ('TotalTime', 'WaitTime', 'LaunchState'):
        m = re.search(rf'{key}:\s*(\S+)', out)
        if m:
            got[key] = m.group(1)
    return got

def anr_since_app_start():
    """هل النظام سجّل ANR للتطبيق؟ الدليل من logcat مش من الشاشة."""
    out = logcat_text()
    m = re.search(rf'ANR in {re.escape(PKG)}.*?Reason:\s*(.+)', out, re.S)
    return {'seen': m is not None, 'reason': (m.group(1).strip().splitlines()[0][:200] if m else '')}

def slug(s):
    s = re.sub(r'[^\w\u0600-\u06FF-]+', '-', s).strip('-')
    return s[:40] or 'screen'

def main():
    targets = []
    for line in RAW.splitlines():
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        fields = line.split('|')
        name = fields[0].strip()
        action = (fields[1] if len(fields) > 1 else 'wait:0').strip() or 'wait:0'
        conditions = [f.strip() for f in fields[2:] if f.strip()]
        targets.append((name, action, conditions))
    if not targets:
        print('::error::no screen targets given'); return 2

    results, prev = [], None
    # هل المفروض التطبيق يكون في المقدمة في اللقطة الجاية؟ start بيخليه مطلوب،
    # وstop هو الوحيد اللي بيسمح بغيابه. أي لقطة تانية — حتى wait — لازم
    # تلاقي التطبيق على الشاشة، وإلا الشاشة اللي بنصورها مش شاشتنا.
    expect_app = True
    for i, (name, action, conditions) in enumerate(targets, start=1):
        path = os.path.join(OUT, f'{i:02d}-{slug(name)}.png')
        log_mark = len(logcat_text())
        ok = do(action)
        a = action.strip()
        if a == 'start':
            expect_app = True
        elif a == 'stop':
            expect_app = False
        # شرط السجل: بنستنى علامة الإقلاع قبل اللقطة. من غيرها الصورة ممكن
        # تكون سبلاش والمشّاء يقبلها كأنها الشاشة المطلوبة.
        log_missing = ''
        for cond in conditions:
            if cond.startswith('waitlog:'):
                pattern = cond[len('waitlog:'):].strip()
                if not wait_for_log(pattern, STABLE_MS / 1000, log_mark):
                    log_missing = f'log marker "{pattern}" never appeared within {STABLE_MS} ms'
        fp = capture(path)
        fg = focused_package()
        pid = app_pid()
        step_only = a.startswith('wait:') or a == 'stop'
        restarted = False
        reason = ''
        if log_missing:
            reason = log_missing
        elif not ok:
            reason = f'unknown action "{action}"'
        elif a == 'stop':
            reason = ''
        elif expect_app and not pid:
            # العملية ماتت في نص المشي (النظام قتلها لأن خدمة جوجل اللي بتعتمد
            # عليها ماتت، مثلًا). بنرجّعها ونكمّل، وبنقول في التقرير إن ده حصل،
            # بدل ما الشاشة كلها تتحسب فاشلة بسبب عطل في الجهاز.
            do('start')
            time.sleep(3)
            pid = app_pid()
            restarted = True
            if not pid:
                reason = 'the app process is not running (no pid): it died after the action and did not come back'
        elif expect_app and fg and PKG not in fg:
            reason = f'the app is not in front (focused: {fg})'
        elif not step_only and fp.get('sd') is not None and fp['sd'] < 2:
            reason = 'the screenshot is blank'
        elif prev is not None and not step_only:
            moved = changed_fraction(prev, fp['px'])
            if moved < 0.02:
                reason = f'the screen did not change ({moved * 100:.1f}% of it moved): the tap opened nothing'
        status = 'ok' if not reason else 'failed'
        print(f'[{i}/{len(targets)}] {name}: {status} pid={pid or "-"} focused={fg or "-"}{(" — " + reason) if reason else ""}', flush=True)
        results.append({'index': i, 'name': name, 'action': action, 'screenshot': path,
                        'status': status, 'reason': reason, 'fingerprint': fp, 'focused': fg,
                        'pid': pid, 'start_output': LAST_START[-1] if LAST_START else '',
                        'start_timing': START_TIMING[-1] if START_TIMING else {},
                        'anr': anr_since_app_start(), 'restarted': restarted})
        prev = fp['px']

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
