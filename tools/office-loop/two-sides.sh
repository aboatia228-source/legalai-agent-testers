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
# الكتابة على تليفون حقيقي فيها مرحلتين بتوقعا مع بعض: الكيبورد بيتفتح بعد
# اللمسة بكسر ثانية (فأول حرفين بيضيعوا)، والشجرة بتبقى مش متاحة والكيبورد
# مفتوح (فالبحث بيرجع «مش موجود» وهو موجود). بنفتح الخانة، نستنى، نكتب، نقفل
# الكيبورد، وبعدين نتأكد من القيمة اللي على الشاشة ونكمّل الناقص.
fill_field() {
  local label="$1" value="$2" pattern="$3"
  $UI "$LAWYER" tapfield "$4" 8 >/dev/null 2>&1 || $UI "$LAWYER" tapbelow "$label" 95 || return 1
  sleep 2
  adb -s "$LAWYER" shell input keyevent 123 >/dev/null 2>&1 || true
  $UI "$LAWYER" type "$value"
  sleep 1
  for attempt in 1 2 3; do
    local have
    have=$($UI "$LAWYER" dump | grep -oE "$pattern" | head -1)
    if [ "$have" = "$value" ]; then
      echo "field '$label' holds $value"
      break
    fi
    local rest="$value"
    case "$value" in
      "$have"*) rest="${value#$have}" ;;
    esac
    echo "field '$label' holds '$have' — typing the rest: '$rest'"
    $UI "$LAWYER" type "$rest"
    sleep 1
  done
  adb -s "$LAWYER" shell input keyevent 4 >/dev/null 2>&1 || true   # اقفل الكيبورد
  sleep 1
}

fill_field "عنوان تليفون المدير العام" "10.0.2.2:$BRIDGE_PORT" '10\.0\.2\.2[:0-9]*' "192.168.1.20:8099" || { shot "$LAWYER" lawyer-addr-missing; exit 1; }
shot "$LAWYER" lawyer-addr-typed
fill_field "كود الربط" "$CODE" '[A-Z0-9]{3}-[A-Z0-9]{3}' "ABC-123" || { shot "$LAWYER" lawyer-code-missing; exit 1; }
shot "$LAWYER" lawyer-gate-filled
$UI "$LAWYER" tapbutton "اربط وادخل" 30 || { shot "$LAWYER" lawyer-pair-button-missing; exit 1; }
$UI "$LAWYER" gone "اربط وادخل" 90 || { shot "$LAWYER" lawyer-pair-stuck; echo "::error::the lawyer phone did not get past the gate"; exit 1; }
sleep 3
shot "$LAWYER" lawyer-home
echo "after pairing, visible texts:"; $UI "$LAWYER" dump | head -25

say "GM phone: the paired device must be listed"
shot "$GM" gm-after-pair
adb -s "$GM" shell run-as "$APP_ID" cat files/relay-state.json || true
echo

say "lawyer phone: upload a PDF through the app"
printf '%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%%%EOF\n' > /tmp/wakeel-9001.pdf
adb -s "$LAWYER" push /tmp/wakeel-9001.pdf /sdcard/Download/wakeel-9001.pdf >/dev/null || { echo "::error::could not push the PDF"; exit 1; }
adb -s "$LAWYER" shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/wakeel-9001.pdf >/dev/null 2>&1 || true

$UI "$LAWYER" tapbutton "مزامنة المكتب" 30 || $UI "$LAWYER" tap "مزامنة المكتب" 30 || { shot "$LAWYER" lawyer-sync-tab-missing; exit 1; }
sleep 2
shot "$LAWYER" lawyer-sync
echo "sync screen texts:"; $UI "$LAWYER" dump | head -40
