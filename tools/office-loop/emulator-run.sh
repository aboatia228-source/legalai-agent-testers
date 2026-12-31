#!/usr/bin/env bash
# Runs inside the emulator step. The emulator action feeds the script to `sh` one
# line at a time, so every step lives here instead of in the YAML.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"

adb install -r "$GITHUB_WORKSPACE/app.apk" || { echo "::error::the APK did not install"; exit 1; }

# تثبيت نظيف: مسح بيانات التطبيق بيخلي الجهاز يبدأ من غير دور محفوظ ولا ربط،
# وده اللي بيورّي بوابة أول فتح الحقيقية بدل حالة جهاز متسجل.
if [ "${CLEAR_APP_DATA:-0}" = "1" ]; then
  adb shell pm clear "$APP_ID" >/dev/null 2>&1 || true
  echo "app data cleared before the walk"
fi

if [ "${PAIR:-true}" = "true" ]; then
  echo "pairing the phone with the office at ${OFFICE_ADDRESS}"
  python3 "$ROOT/tools/office-loop/drive-phone.py" || echo "::warning::the pairing driver exited $?"
  sleep 15
fi

if [ "${OFFICE_OFFLINE_MS:-0}" -gt 0 ] 2>/dev/null; then
  echo "taking the office down for ${OFFICE_OFFLINE_MS} ms; the walk starts while it is away"
  bash "$ROOT/tools/office-loop/office-control.sh" down
  # Bring it back in the background: the phone should meet an office that is gone
  # at first and returns while the walk is still running.
  setsid bash -c "sleep $((OFFICE_OFFLINE_MS / 1000)); bash '$ROOT/tools/office-loop/office-control.sh' up" \
    >> "$GITHUB_WORKSPACE/office.log" 2>&1 &
fi

if [ "${OFFICE_HANG_MS:-0}" -gt 0 ] 2>/dev/null; then
  # مسار معلّق مش مقفول: البورت بيستقبل وما بيردش، فالتطبيق بيقعد مستني
  # لحد ما الـtimeout بتاعه يخلص بدل ما يفشل على طول.
  echo "hanging the office for ${OFFICE_HANG_MS} ms; the walk starts while it hangs"
  bash "$ROOT/tools/office-loop/office-control.sh" hang
  setsid bash -c "sleep $((OFFICE_HANG_MS / 1000)); bash '$ROOT/tools/office-loop/office-control.sh' up" \
    >> "$GITHUB_WORKSPACE/office.log" 2>&1 &
fi

# logcat من أول التطبيق لآخره: لو العملية ماتت أو الشاشة ما جتش، السبب بيبقى هنا.
mkdir -p "$GITHUB_WORKSPACE/evidence"
adb logcat -c >/dev/null 2>&1 || true
setsid bash -c "adb logcat -v time > '$GITHUB_WORKSPACE/evidence/logcat.txt' 2>&1" < /dev/null > /dev/null 2>&1 &
LOGCAT_PID=$!
sleep 1

python3 "$ROOT/tools/office-loop/walk-screens.py"
WALK=$?

# خادم الريلاي: هل التليفون فعلًا بيخدم HTTP؟ السؤال من برّه الجهاز، بعد ما
# الواجهة تكون اختارت وضع المدير العام. ده اللي بيثبت إن المحامي يقدر يكلّم
# تليفون المدير العام، وإن المنفذ اللي الشاشة بتقوله هو اللي شغال فعلًا.
RELAY_PORT="${RELAY_PROBE_PORT:-8099}"
if [ "$RELAY_PORT" != "0" ]; then
  adb forward "tcp:$RELAY_PORT" "tcp:$RELAY_PORT" >/dev/null 2>&1 || true
  curl -s -m 8 "http://127.0.0.1:$RELAY_PORT/api/relay/health" \
    -o "$GITHUB_WORKSPACE/evidence/relay-health.json" 2>/dev/null || true
  echo "--- relay health from outside the device ---"
  cat "$GITHUB_WORKSPACE/evidence/relay-health.json" 2>/dev/null || echo "no answer"
  echo

  # كود الربط بيظهر على شاشة المدير العام بس، ومابيتخدمش على الشبكة. الفحص
  # بيقراه من مخزن التطبيق نفسه (build قابل للتصحيح: run-as) وبيجرّب الربط
  # بيه من برّه الجهاز — يعني نفس المسار اللي المحامي بيمشيه.
  CODE=$(adb shell run-as "$APP_ID" cat files/relay-state.json 2>/dev/null \
    | python3 -c "import json,sys;print(json.load(sys.stdin).get('pairingCode',''))" 2>/dev/null || true)
  echo "pairing code read from the device store: ${CODE:0:3}-XXXX"
  if [ -n "$CODE" ]; then
    curl -s -m 8 -X POST "http://127.0.0.1:$RELAY_PORT/api/relay/pair" \
      -H 'content-type: application/json' \
      -d "{\"code\":\"$CODE\",\"deviceName\":\"جهاز الفحص\"}" \
      -o "$GITHUB_WORKSPACE/evidence/relay-pair.json" 2>/dev/null || true
    echo "--- pair answer ---"
    cat "$GITHUB_WORKSPACE/evidence/relay-pair.json" 2>/dev/null || echo "no answer"
    echo

    # رفع مستند حقيقي: PDF صغير بيتولد هنا، بيتسمى بنوعه وتاريخه، وبيتبعت
    # بتوكن الربط. بعدها بنقرا القائمة من التليفون نفسه — يعني المستند محفوظ
    # على تليفون المدير العام مش في الهوا.
    python3 - "$GITHUB_WORKSPACE/evidence/sample-doc.pdf" <<'PYDOC'
import sys
body = b"%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n"
open(sys.argv[1], 'wb').write(body)
PYDOC
    TOKEN=$(python3 -c "import json;print(json.load(open('$GITHUB_WORKSPACE/evidence/relay-pair.json')).get('token',''))" 2>/dev/null || true)
    if [ -n "$TOKEN" ]; then
      python3 - "$GITHUB_WORKSPACE/evidence/sample-doc.pdf" > "$GITHUB_WORKSPACE/evidence/upload-body.json" <<'PYBODY'
import base64, json, sys
data = base64.b64encode(open(sys.argv[1], 'rb').read()).decode()
json.dump({'fileName': 'توكيل - 9001 - 2026-12-31.pdf', 'docType': 'توكيل',
           'mimeType': 'application/pdf', 'dataBase64': data}, sys.stdout, ensure_ascii=False)
PYBODY
      curl -s -m 10 -X POST "http://127.0.0.1:$RELAY_PORT/api/relay/upload" \
        -H 'content-type: application/json' -H "authorization: Bearer $TOKEN" \
        --data-binary "@$GITHUB_WORKSPACE/evidence/upload-body.json" \
        -o "$GITHUB_WORKSPACE/evidence/relay-upload.json" 2>/dev/null || true
      echo "--- upload answer ---"
      cat "$GITHUB_WORKSPACE/evidence/relay-upload.json" 2>/dev/null || echo "no answer"
      echo
      curl -s -m 10 "http://127.0.0.1:$RELAY_PORT/api/relay/uploads" \
        -H "authorization: Bearer $TOKEN" \
        -o "$GITHUB_WORKSPACE/evidence/relay-uploads.json" 2>/dev/null || true
      echo "--- uploads on the phone ---"
      cat "$GITHUB_WORKSPACE/evidence/relay-uploads.json" 2>/dev/null || echo "no answer"
      echo
      # لقطة بعد الرفع: الكارت بيسأل الخادم كل 5 ثواني، فبعد ما المستند يوصل
      # الشاشة نفسها بتوريه. بنستنى دورة polling كاملة ونصوّر الشاشة الحالية.
      sleep 7
      adb exec-out screencap -p > "$GITHUB_WORKSPACE/evidence/relay-card-after-upload.png" 2>/dev/null || true
      echo "relay card frame captured after upload"

    fi
  fi
fi
echo "walker exit: $WALK"

sleep 1
pkill -f 'adb logcat' >/dev/null 2>&1 || true
kill "$LOGCAT_PID" >/dev/null 2>&1 || true
# مخزن الأعطال لوحده: تطبيق بيتقتل بإشارة 9 مش بيسيب أثر في اللوج العادي،
# وساعتها بنحتاج نشوف هل النظام سجّل عطل/ANR/نفاد ذاكرة.
adb logcat -b crash -d > "$GITHUB_WORKSPACE/evidence/logcat-crash.txt" 2>&1 || true
adb shell cat /proc/meminfo > "$GITHUB_WORKSPACE/evidence/meminfo.txt" 2>&1 || true
adb shell dumpsys activity processes 2>/dev/null | grep -iE 'legalai|killed|died' > "$GITHUB_WORKSPACE/evidence/processes.txt" 2>&1 || true

if [ -f "$GITHUB_WORKSPACE/evidence/logcat.txt" ]; then
  echo "logcat lines: $(wc -l < "$GITHUB_WORKSPACE/evidence/logcat.txt")"
  echo "--- app process lines ---"
  grep -E "com\.legalai\.lawyerpro\.main|FATAL|ANR in" "$GITHUB_WORKSPACE/evidence/logcat.txt" | tail -40 || true
fi
exit $WALK
