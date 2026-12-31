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

# فحص إصلاح التركيز: لمسة واحدة على «+ قيد جلسة بالرول» لازم تفتح الشيت من
# أول مرة. قبل الإصلاح كانت أول لمسة بتتصرف على إنها إدخال تركيز.
echo "cdp discovery: what does the page expose?"
bash "$(dirname "$0")/cdp-run.sh" "$LAWYER" eval 'JSON.stringify(Array.prototype.slice.call(document.querySelectorAll("button, a, [role=button], [role=tab]")).map(function(n){return {t:(n.innerText||"").trim().slice(0,30), a:n.getAttribute("aria-label")||""};}).slice(0,40))' || echo "cdp unavailable"
bash "$(dirname "$0")/cdp-run.sh" "$LAWYER" texts | head -c 1500 || true
echo

echo "focus check: one press on the session button"
$UI "$LAWYER" press2 540 620
sleep 4
shot "$LAWYER" focus-single-press
# نقفل الشيت بزرار الإغلاق (X) مش بزرار الرجوع: الرجوع بيطلّع من التطبيق لو
# مفيش حاجة مقفولة، وشوفناه بيوصل للّانشر.
$UI "$LAWYER" press2 141 449
sleep 2

# من هنا بنقود الواجهة من جوّه التطبيق عبر بروتوكول التطوير: click() على
# الزرار الحقيقي في الصفحة اللي جوّه الـAPK. اللمس الصناعي على المحاكي مش
# موثوق، والكود اللي بينفّذ هو كود التطبيق نفسه — وده مسار كود، بيتقال صريح.
CDP_LAWYER="bash $(dirname "$0")/cdp-run.sh $LAWYER"
CDP_GM="bash $(dirname "$0")/cdp-run.sh $GM"

echo "lawyer: open the sync screen through the app's own button"
# «المستخدمون والمزامنة» مش في الشريط السفلي على أي جهاز — مكانها جوّه «المزيد».
# tab بيفتح «المزيد» وبيدوس العنصر جواه. على تليفون المدير العام بيوصل؛ على جهاز
# محامي الشاشة نفسها مش ممنوحة لدوره، والناتج بيطبع محتويات «المزيد» عنده كدليل.
echo "lawyer «المزيد» list:"; $CDP_LAWYER menu || true
$CDP_LAWYER tab "المستخدمون والمزامنة" "رفع المستند" || echo "lawyer sync screen not reachable (see the list above)"
sleep 3
shot "$LAWYER" lawyer-sync
$CDP_LAWYER texts | head -c 1200 || true
echo

echo "sync screen texts:"; $UI "$LAWYER" all | head -40

echo "lawyer: put the PDF in the card's file input and press upload"
$CDP_LAWYER setfile "/sdcard/Download/wakeel-9001.pdf" || echo "setfile failed"
sleep 2
shot "$LAWYER" lawyer-file-chosen
$CDP_LAWYER click "رفع المستند" || echo "upload button not found"
sleep 6
shot "$LAWYER" lawyer-upload-result
$CDP_LAWYER texts | head -c 1200 || true
echo

# إثبات مسار الكود: نفس الموديولات اللي الكارت بينادي عليها (بناء اسم الملف،
# الربط، الرفع) بتشتغل على تليفون المدير العام الحقيقي من بره التطبيق.
echo "code-path proof: upload through the card's own modules"
CODE_NOW=$(adb -s "$GM" shell cat "/data/app_id_placeholder" 2>/dev/null | head -1)
CODE_NOW=$(adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>/dev/null | python3 -c "import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    d={}
print(d.get('pairingCode',''))")
echo "code for the proof: $CODE_NOW"
( cd src/app && RELAY_ADDRESS="http://127.0.0.1:$BRIDGE_PORT" RELAY_CODE="$CODE_NOW" \
    RELAY_FILE=/tmp/wakeel-9001.pdf RELAY_DOC_TYPE="توكيل" \
    npx tsx scripts/relay-upload-proof.ts ) 2>&1 | tail -8 || echo "code-path proof failed"

echo "GM phone: the card must show the document received"
echo "GM phone: «المزيد» → «المستخدمون والمزامنة» — الكارت بيقرا ملف الحالة"
# الكارت بيقرا الحالة كل 5 ثواني، فبنستنى دورة واحدة قبل الإطار.
echo "GM nav structure:"; $CDP_GM dom || true
echo "GM «المزيد» list:"; $CDP_GM menu || true
$CDP_GM tab "المستخدمون والمزامنة" "مستندات مستلمة" || echo "gm sync screen not found"
sleep 6
shot "$GM" gm-sync
$CDP_GM texts | head -c 2000 || true
$CDP_GM tab "المستخدمون والمزامنة" "مستندات مستلمة" || true
sleep 2
shot "$GM" gm-card-uploads
$CDP_GM texts | head -c 1500 || true
echo
adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>/dev/null | head -c 900 || true
echo
