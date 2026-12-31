#!/usr/bin/env python3
"""Drive a phone's UI by reading the accessibility dump instead of guessing coordinates.

Coordinates measured from a screenshot are wrong the moment the layout, the font
scale or the image target changes. The dump gives the real bounds of the node
that carries the text, so a tap lands on the control itself.

Usage:
  ui.py SERIAL dump                    print every visible text (debugging)
  ui.py SERIAL tap TEXT                tap the node whose text/desc contains TEXT
  ui.py SERIAL wait TEXT [SECONDS]     wait until such a node exists
  ui.py SERIAL gone TEXT [SECONDS]     wait until no such node exists
  ui.py SERIAL type VALUE              type into the focused field
  ui.py SERIAL shot PATH               screencap to a local path
"""
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET


def adb(serial, *args):
    return subprocess.run(["adb", "-s", serial, *args], capture_output=True, text=True)


def dump_xml(serial, need_text=True):
    """شجرة الوصولية، مع إعادة محاولة لو رجعت فاضية من النصوص.

    الـWebView بيرجّع أحيانًا الشجرة بالجذر بس (من غير ولا نص) وساعتها أي بحث
    بيرجع «مش موجود» وهو موجود. المحاولة التانية بتجيبها كاملة.
    """
    for _ in range(10):
        adb(serial, "shell", "uiautomator", "dump", "/sdcard/ui.xml")
        out = adb(serial, "shell", "cat", "/sdcard/ui.xml").stdout
        match = re.search(r"<hierarchy.*</hierarchy>", out, re.S)
        if match:
            xml = match.group(0)
            if not need_text or 'text="' in xml.replace('text=""', ''):
                return xml
        time.sleep(0.5)
    return ""


def nodes(serial):
    xml = dump_xml(serial)
    if not xml:
        return []
    found = []
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    for node in root.iter("node"):
        bounds = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
        if not bounds:
            continue
        x1, y1, x2, y2 = (int(v) for v in bounds.groups())
        found.append(
            {
                "text": node.get("text", "") or "",
                "desc": node.get("content-desc", "") or "",
                "cls": node.get("class", "") or "",
                "x": (x1 + x2) // 2,
                "y": (y1 + y2) // 2,
                "w": x2 - x1,
                "h": y2 - y1,
            }
        )
    return found


def matches(node, needle):
    return needle in node["text"] or needle in node["desc"]


def find(serial, needle):
    """أصغر عقدة فيها النص هي اللي بتتلمس.

    WebView بيرمي النص كله في content-desc على العقدة الجذرية كمان، فلو لمّسنا
    أول نتيجة (اللي هي الجذر) بنلمس وسط الشاشة ومفيش حاجة بتحصل — وده اللي
    ضيّع أول تشغيل: الكارت فضل على سؤال الدور ومحدش جاوب.
    """
    hits = [n for n in nodes(serial) if matches(n, needle)]
    if not hits:
        return None
    # المطابقة الكاملة الأول: نص الزرار نفسه، مش جملة فيها نفس الكلمات.
    # اللمس على جملة شرح ما بيعملش حاجة — وده اللي ضيّع التشغيل اللي قبله:
    # «تليفون المدير العام» موجود في سطر الشرح تحت العنوان، واللمس وقع عليه.
    exact = [n for n in hits if n["text"].strip() == needle.strip()]
    if not exact:
        exact = [n for n in hits if n["desc"].strip() == needle.strip()]
    pool = exact or hits
    pool.sort(key=lambda n: (n["w"] * n["h"], n["y"]))
    return pool[0]


def find_class(serial, needle, widget):
    """زرار/خانة بالنص، من غير ما نلمس سطر شرح فيه نفس الكلمات.

    شجرة الـWebView بتجمّع نص الزرار كله في عقدة واحدة من نوع Button، وسطر
    الشرح تحته TextView — فالتمييز بالنوع هو اللي بيمنع اللمس الغلط.
    """
    hits = [n for n in nodes(serial) if matches(n, needle) and n["cls"].endswith(widget)]
    if not hits:
        return None
    hits.sort(key=lambda n: (n["w"] * n["h"], n["y"]))
    return hits[0]


_TOUCH_CACHE = {}


def touch_device(serial):
    """جهاز اللمس وإحداثياته القصوى، مرة واحدة لكل جهاز."""
    if serial in _TOUCH_CACHE:
        return _TOUCH_CACHE[serial]
    listing = adb(serial, "shell", "getevent", "-pl").stdout
    device = None
    max_x = max_y = None
    current = None
    for line in listing.splitlines():
        line = line.strip()
        if line.startswith("add device"):
            current = {"path": line.split()[-1], "has_mt": False}
            if device is None:
                device = current
        elif current is not None and "ABS_MT_POSITION_X" in line:
            current["has_mt"] = True
        elif current is not None and line.startswith("0035") and "max" in line:
            try:
                current["max_x"] = int(line.split("max")[1].split(",")[0])
            except Exception:
                pass
        elif current is not None and line.startswith("0036") and "max" in line:
            try:
                current["max_y"] = int(line.split("max")[1].split(",")[0])
            except Exception:
                pass
    for block in [b for b in [current] if b]:
        pass
    # آخر جهاز فيه ABS_MT هو شاشة اللمس عادةً
    blocks = []
    current = None
    for line in listing.splitlines():
        line = line.strip()
        if line.startswith("add device"):
            current = {"path": line.split()[-1], "has_mt": False, "max_x": None, "max_y": None}
            blocks.append(current)
        elif current is not None and "ABS_MT_POSITION_X" in line:
            current["has_mt"] = True
        elif current is not None and line.startswith("0035") and "max" in line:
            try:
                current["max_x"] = int(line.split("max")[1].split(",")[0])
            except Exception:
                pass
        elif current is not None and line.startswith("0036") and "max" in line:
            try:
                current["max_y"] = int(line.split("max")[1].split(",")[0])
            except Exception:
                pass
    touch = None
    for block in blocks:
        if block["has_mt"] and block["max_x"] and block["max_y"]:
            touch = block
    size = adb(serial, "shell", "wm", "size").stdout
    width, height = 1080, 2400
    match = re.search(r"(\d+)x(\d+)", size)
    if match:
        width, height = int(match.group(1)), int(match.group(2))
    _TOUCH_CACHE[serial] = (touch, width, height)
    return _TOUCH_CACHE[serial]


def sendevent_tap(serial, x, y):
    """لمسة حقيقية: تسلسل ABS_MT كامل في أمر واحد.

    `input tap` و`input swipe` بيتفسروا غلط على محاكي بطيء (ضغطة طويلة أو سحب)،
    فاللمسة هنا بتتبعت على جهاز اللمس نفسه: إصبع ينزل ويطلع في نفس اللحظة.
    """
    touch, width, height = touch_device(serial)
    if not touch:
        return False
    raw_x = int(x * touch["max_x"] / width)
    raw_y = int(y * touch["max_y"] / height)
    path = touch["path"]
    script = (
        f"sendevent {path} 3 57 100; "
        f"sendevent {path} 3 53 {raw_x}; "
        f"sendevent {path} 3 54 {raw_y}; "
        f"sendevent {path} 1 330 1; "
        f"sendevent {path} 0 0 0; "
        f"sendevent {path} 3 57 -1; "
        f"sendevent {path} 1 330 0; "
        f"sendevent {path} 0 0 0"
    )
    result = adb(serial, "shell", script)
    return "Error" not in (result.stderr or "") and "Permission denied" not in (result.stdout or "")


def press(serial, x, y):
    """لمسة واحدة حقيقية: DOWN ثم UP.

    جرّبنا `input tap` فطلع ضغطة طويلة بتحدد نص، و`input swipe` بنفس النقطة
    ما فتحش الشيت. الأقرب للtouch الحقيقي هو motionevent.
    """
    if sendevent_tap(serial, x, y):
        return
    adb(serial, "shell", "input", "swipe", str(x), str(y), str(x), str(y), "40")


def tap_node(serial, node, label):
    press(serial, node["x"], node["y"])
    print(f'tapped {label!r} at {node["x"]},{node["y"]} ({node["w"]}x{node["h"]} {node["cls"].split(".")[-1]})')
    return 0


def main():
    serial, command = sys.argv[1], sys.argv[2]
    args = sys.argv[3:]
    if command in ("dump", "all"):
        # كل عقدة، عشان نعرف شكل الشجرة الحقيقي في الـWebView قبل ما نختار نص
        # نلمسه — الأسطر الفاضية بتوري الأزرار اللي نصها متجمّع في عقدة واحدة.
        for node in nodes(serial):
            if command == "all" or node["text"] or node["desc"]:
                print(f'{node["x"]},{node["y"]}  {node["w"]}x{node["h"]}  {node["cls"].split(".")[-1]:14}  {node["text"][:70]!r} {node["desc"][:40]!r}')
        return 0
    if command == "tap":
        deadline = time.time() + float(args[1]) if len(args) > 1 else time.time() + 20
        while time.time() < deadline:
            hit = find(serial, args[0])
            if hit:
                adb(serial, "shell", "input", "tap", str(hit["x"]), str(hit["y"]))
                print(f'tapped {args[0]!r} at {hit["x"]},{hit["y"]} (node {hit["w"]}x{hit["h"]} {hit["cls"]} text={hit["text"][:40]!r})')
                for other in [n for n in nodes(serial) if matches(n, args[0])][:4]:
                    print(f'   candidate {other["x"]},{other["y"]} {other["w"]}x{other["h"]} {other["cls"].split(".")[-1]} {other["text"][:50]!r}')
                return 0
            time.sleep(0.6)
        print(f"not found: {args[0]}", file=sys.stderr)
        return 3
    if command == "tapbelow":
        # خانات الإدخال الفاضية مش بتظهر في شجرة الـWebView أصلًا (مفيش EditText)،
        # فاللمس بيتحسب من العنوان اللي فوقها: نفس العرض، وتحت بمقدار ثابت.
        offset = int(args[1]) if len(args) > 1 else 95
        deadline = time.time() + 30
        while time.time() < deadline:
            hit = find(serial, args[0])
            if hit:
                x, y = hit["x"], hit["y"] + offset
                press(serial, x, y)
                print(f'tapped below {args[0]!r} at {x},{y}')
                return 0
            time.sleep(0.6)
        print(f"not found: {args[0]}", file=sys.stderr)
        return 3
    if command == "press2":
        # لمستين ورا بعض: لو فيه طبقة شفافة بتاكل أول لمسة، التانية بتوصل.
        press(serial, int(args[0]), int(args[1]))
        time.sleep(1.2)
        press(serial, int(args[0]), int(args[1]))
        print(f"pressed twice {args[0]},{args[1]}")
        return 0
    if command == "press":
        press(serial, int(args[0]), int(args[1]))
        print(f"pressed {args[0]},{args[1]}")
        return 0
    if command in ("tapbutton", "tapfield"):
        widget = "Button" if command == "tapbutton" else "EditText"
        timeout = float(args[1]) if len(args) > 1 else 30
        deadline = time.time() + timeout
        while time.time() < deadline:
            hit = find_class(serial, args[0], widget)
            if hit:
                return tap_node(serial, hit, args[0])
            time.sleep(0.6)
        print(f"no {widget} matching {args[0]!r}", file=sys.stderr)
        return 3
    if command == "wait":
        timeout = float(args[1]) if len(args) > 1 else 30
        deadline = time.time() + timeout
        while time.time() < deadline:
            if find(serial, args[0]):
                print(f"found {args[0]!r}")
                return 0
            time.sleep(0.6)
        print(f"timeout waiting for {args[0]}", file=sys.stderr)
        return 4
    if command == "gone":
        timeout = float(args[1]) if len(args) > 1 else 30
        deadline = time.time() + timeout
        while time.time() < deadline:
            if not find(serial, args[0]):
                print(f"gone {args[0]!r}")
                return 0
            time.sleep(0.6)
        print(f"still there: {args[0]}", file=sys.stderr)
        return 5
    if command == "type":
        value = args[0].replace(" ", "%s")
        adb(serial, "shell", "input", "text", value)
        print(f"typed {len(value)} chars")
        return 0
    if command == "shot":
        raw = subprocess.run(["adb", "-s", serial, "exec-out", "screencap", "-p"], capture_output=True).stdout
        with open(args[0], "wb") as handle:
            handle.write(raw)
        print(f"saved {args[0]} ({len(raw)} bytes)")
        return 0
    print(f"unknown command {command}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
