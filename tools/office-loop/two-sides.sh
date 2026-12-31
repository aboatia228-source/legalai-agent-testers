#!/usr/bin/env bash
# Proof on two real emulators: the GM phone serves, the lawyer phone pairs to it
# and uploads, and the GM frame shows the document received.
#
# The two emulators cannot see each other's loopback. The host is the bridge:
#   adb -s <gm> forward tcp:18099 tcp:8099
# and the lawyer app is pointed at 10.0.2.2:18099, which is the host loopback
# from inside an emulator. The transport differs from Tailscale; the loop, the
# pairing code, the upload and the gate are the real ones.
set -uo pipefail

GM=${GM_SERIAL:-emulator-5554}
LAWYER=${LAWYER_SERIAL:-emulator-5556}
APP_ID=${APP_ID:-com.legalai.lawyerpro.main}
SHOTS=${SHOTS:-$PWD/evidence}
BRIDGE_PORT=${BRIDGE_PORT:-18099}
APP_ACTIVITY=${APP_ACTIVITY:-com.legalai.lawyerpro.main/.MainActivity}
UI="python3 $(dirname "$0")/ui.py"
mkdir -p "$SHOTS"

say() { echo "--- $*"; }
shot() { $UI "$1" shot "$SHOTS/$2.png" || true; }

say "install the same APK on both phones"
for serial in "$GM" "$LAWYER"; do
  adb -s "$serial" install -r "$GITHUB_WORKSPACE/app.apk" >/dev/null || { echo "::error::install failed on $serial"; exit 1; }
  adb -s "$serial" shell pm clear "$APP_ID" >/dev/null 2>&1 || true
done

say "GM phone: answer «تليفون المدير العام» and let the relay server come up"
adb -s "$GM" shell am start -W -n "$APP_ACTIVITY" >/dev/null
$UI "$GM" tapbutton "تليفون المدير العام" 60 || { shot "$GM" gm-role-fail; exit 1; }
# بعد الإجابة التطبيق بيفتح على الرئيسية — مش على الكارت. اللي بنستناه هو
# اختفاء سؤال الدور، وبعدها الكود من ملف الحالة اللي السيرفر بيكتبه.
$UI "$GM" gone "أول فتح" 60 || { shot "$GM" gm-role-stuck; echo "::error::the GM role question was not answered"; exit 1; }
echo "GM role answered"
sleep 2
shot "$GM" gm-home
sleep 2
echo "after answering GM role:"; $UI "$GM" dump | head -20
shot "$GM" gm-after-role
# الجهاز ده بيشغّل APK بالإصدار، فـrun-as بيرفض (التطبيق مش debuggable).
# محاكي AOSP بيسمح بـadb root، وده بيقرا ملف الحالة مباشرة.
adb -s "$GM" root >/dev/null 2>&1 || true
sleep 2
echo "state file:"; adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>&1 | head -5
CODE=""
for i in $(seq 1 30); do
  CODE=$(adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>/dev/null | python3 -c "
import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    sys.exit(1)
print(d.get('pairingCode') or d.get('code') or '')
" 2>/dev/null)
  [ -n "$CODE" ] && break
  sleep 2
done
if [ -z "$CODE" ]; then
  echo "no state file — reading the code from the card on screen"
  $UI "$GM" tapbutton "مزامنة المكتب" 30 || $UI "$GM" tap "مزامنة المكتب" 30 || true
  sleep 3
  shot "$GM" gm-sync
  CODE=$($UI "$GM" dump | grep -oE '[A-Z0-9]{3}-[A-Z0-9]{3}' | head -1)
fi
[ -n "$CODE" ] || { echo "::error::the GM phone never published a pairing code"; shot "$GM" gm-no-code; $UI "$GM" all | head -40; exit 1; }
echo "GM pairing code: $CODE"

say "bridge: host port $BRIDGE_PORT -> GM phone 8099"
adb -s "$GM" forward --remove "tcp:$BRIDGE_PORT" >/dev/null 2>&1 || true
adb -s "$GM" forward "tcp:$BRIDGE_PORT" tcp:8099 || { echo "::error::forward failed"; exit 1; }
for i in $(seq 1 30); do
  curl -sf "http://127.0.0.1:$BRIDGE_PORT/api/relay/health" >/dev/null && break
  sleep 1
done
curl -s "http://127.0.0.1:$BRIDGE_PORT/api/relay/health" || { echo "::error::the bridge does not reach the GM relay server"; exit 1; }
echo

say "lawyer phone: answer «جهاز محامي» and read the gate"
adb -s "$LAWYER" shell am start -W -n "$APP_ACTIVITY" >/dev/null
echo "lawyer role screen tree:"; $UI "$LAWYER" all | head -40
$UI "$LAWYER" tapbutton "جهاز محامي" 60 || { shot "$LAWYER" lawyer-role-fail; exit 1; }
sleep 1
$UI "$LAWYER" wait "اربط بتليفون المدير العام" 60 || { shot "$LAWYER" lawyer-gate-missing; exit 1; }
shot "$LAWYER" lawyer-gate
echo "gate texts:"; $UI "$LAWYER" dump | head -30

say "lawyer phone: type the GM address and the code, then pair"
# الكتابة على تليفون حقيقي: الخانة الفاضية مش بتظهر في شجرة الـWebView، وقيمة
# الخانة كذلك، والكيبورد بيبلع أول حرفين لو كتبنا فورًا بعد اللمسة. فالطريقة:
# نلمس الخانة (بعنوانها، ولو مش ظاهر بالإحداثي المقاس من إطار الشاشة)، نستنى
# الكيبورد يفتح، نمسح أي حاجة قديمة، نكتب مرة واحدة، ونقفل الكيبورد.
GATE_ADDR_Y=860
GATE_CODE_Y=1095

clear_field() {
  adb -s "$LAWYER" shell input keyevent 123 >/dev/null 2>&1 || true
  adb -s "$LAWYER" shell input keyevent 67 67 67 67 67 67 67 67 67 67 67 67 67 67 67 67 67 67 67 67 >/dev/null 2>&1 || true
  sleep 1
}

fill_field() {
  local label="$1" value="$2" y="$3"
  if ! $UI "$LAWYER" tapbelow "$label" 95 2>/dev/null; then
    echo "label '$label' not in the tree — tapping the measured spot"
    $UI "$LAWYER" press 540 "$y"
  fi
  sleep 2
  clear_field
  $UI "$LAWYER" type "$value"
  sleep 1
  adb -s "$LAWYER" shell input keyevent 4 >/dev/null 2>&1 || true
  sleep 1
}

fill_field "عنوان تليفون المدير العام" "10.0.2.2:$BRIDGE_PORT" "$GATE_ADDR_Y"
shot "$LAWYER" lawyer-addr-typed
fill_field "كود الربط" "$CODE" "$GATE_CODE_Y"
shot "$LAWYER" lawyer-gate-filled
# زرار الربط ظاهر في الإطار لكن الشجرة ساعات مش بتوريه (المؤشر جوّه خانة
# والكيبورد لسه بيقفل). بنلمسه بالعنوان، ولو مش موجود بالإحداثي المقاس من إطار
# الشاشة — والنتيجة هي اللي بتحكم: البوابة تقفل أو رسالة خطأ تظهر.
GATE_PAIR_Y=1269
$UI "$LAWYER" tapbutton "اربط وادخل" 20 || $UI "$LAWYER" press 540 "$GATE_PAIR_Y"
sleep 3
shot "$LAWYER" lawyer-after-pair-tap
# الزرار بيكتب «بيربط…» وهو شغال، فاختفاء نصه مش دليل على النجاح. اللي بنستناه
# هو اختفاء عنوان البوابة نفسه وظهور البرنامج.
$UI "$LAWYER" gone "اربط بتليفون المدير العام" 120 || {
  shot "$LAWYER" lawyer-pair-stuck
  $UI "$LAWYER" dump | head -20
  echo "::error::the lawyer phone did not get past the gate"
  exit 1; }
sleep 3
shot "$LAWYER" lawyer-home
echo "after pairing, visible texts:"; $UI "$LAWYER" all | head -30

say "GM phone: the paired device must be listed"
shot "$GM" gm-after-pair
adb -s "$GM" shell run-as "$APP_ID" cat files/relay-state.json || true
echo

say "lawyer phone: upload a PDF through the app"
printf '%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%%%EOF\n' > /tmp/wakeel-9001.pdf
adb -s "$LAWYER" push /tmp/wakeel-9001.pdf /sdcard/Download/wakeel-9001.pdf >/dev/null || { echo "::error::could not push the PDF"; exit 1; }
adb -s "$LAWYER" shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/wakeel-9001.pdf >/dev/null 2>&1 || true

# سؤال: اللمسة اللي بتضيع هي أول لمسة بعد فتح البرنامج بس (تركيز)، ولا كل
# شاشة بتاكل أول لمسة؟
#   probe1: لمسة واحدة على شريحة «غير متصل / مزامنة المكتب»  → لو فتحت، يبقى
#           اللي كان بيضيع هو أول لمسة بعد الفتح فقط.
#   probe2: لمسة واحدة على «+ قيد جلسة بالرول» → هل بتتبلع برضه؟
#   probe3: بعد ما الشيت يتقفل، لمسة واحدة تانية على الشريحة.
#   probe4: لمسة على منطقة ميتة الأول، وبعدها لمسة واحدة على الزرار.
echo "probe1: single press on the sync chip"
$UI "$LAWYER" press 364 197
sleep 4
shot "$LAWYER" probe1-chip
echo "probe2: single press on the session button"
$UI "$LAWYER" press 540 620
sleep 4
shot "$LAWYER" probe2-session
adb -s "$LAWYER" shell input keyevent 4 >/dev/null 2>&1 || true
sleep 2
echo "probe3: single press on the sync chip again"
$UI "$LAWYER" press 364 197
sleep 4
shot "$LAWYER" probe3-chip-again
echo "probe4: dead area first, then a single press on the session button"
$UI "$LAWYER" press 540 1250
sleep 1
$UI "$LAWYER" press 540 620
sleep 4
shot "$LAWYER" probe4-after-dead
adb -s "$LAWYER" shell input keyevent 4 >/dev/null 2>&1 || true
sleep 2

# شجرة الـWebView على شاشة الرئيسية ساعات بترجع فاضية تمامًا (الجذر بس)،
# فكل لمسة ليها بديل بإحداثي مقاس من الإطار. اللمس بالعنوان الأول دايمًا.
tap_or_spot() {
  local label="$1" x="$2" y="$3"
  if $UI "$LAWYER" tapbutton "$label" 6 2>/dev/null; then return 0; fi
  if $UI "$LAWYER" tap "$label" 4 2>/dev/null; then return 0; fi
  echo "tree has no '$label' — tapping the measured spot $x,$y"
  $UI "$LAWYER" press "$x" "$y"
}

MENU_X=72
MENU_Y=2088
SYNC_BTN_X=364
SYNC_BTN_Y=197
$UI "$LAWYER" press2 "$SYNC_BTN_X" "$SYNC_BTN_Y"
sleep 4
if ! $UI "$LAWYER" wait "المستخدمون والمزامنة" 6 >/dev/null 2>&1; then
  echo "sync button did not open it — trying the drawer"
  $UI "$LAWYER" press2 "$MENU_X" "$MENU_Y"
  sleep 3
  shot "$LAWYER" lawyer-menu
  $UI "$LAWYER" tap "المستخدمون والمزامنة" 15 || $UI "$LAWYER" press2 540 1742
  sleep 3
fi
shot "$LAWYER" lawyer-sync
echo "sync screen texts:"; $UI "$LAWYER" all | head -40
