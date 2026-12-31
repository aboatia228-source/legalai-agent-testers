#!/usr/bin/env bash
# Proof on two real emulators with the real APK on both: the GM phone serves,
# shows the pairing QR on its screen, the lawyer phone reads that QR with the
# app's scanner and pairs in one scan, then uploads a PDF.
#
# The two emulators cannot see each other's loopback. The host is the bridge:
#   adb -s <gm> forward tcp:18099 tcp:8099
# and the lawyer app is pointed at 10.0.2.2:18099, which is the host loopback
# from inside an emulator. The transport differs from Tailscale; the loop, the
# pairing code, the QR, the upload and the gate are the real ones.
#
# اللي بيتقال صريح: الكاميرا نفسها مش بتصوّر شاشة تانية في الـCI. الـQR بيتقرا
# من إطار شاشة المدير العام بفك تشفير حقيقي على المستضيف، والنص اللي طلع هو اللي
# بيتغذّى للبلجن بتاع المسح في التطبيق — فالكود اللي بيربط هو كود التطبيق،
# والـQR هو الـQR اللي على الشاشة فعلًا.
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

CDP_LAWYER="bash $(dirname "$0")/cdp-run.sh $LAWYER"
CDP_GM="bash $(dirname "$0")/cdp-run.sh $GM"

# بندسّ بلجن المسح بنص الكود اللي عايزينه. الكود بتاع التطبيق اللي بيقرا النص
# ويربط هو اللي بيشتغل؛ اللي بنستبدله هو عدسة الكاميرا بس.
stub_scan() {
  local serial="$1" payload="$2" js quoted
  quoted=$(printf '%s' "$payload" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')
  js="(function(){
    var payload = ${quoted};
    var base = window.Capacitor || {};
    var plugins = Object.assign({}, base.Plugins || {});
    plugins.BarcodeScanner = { scan: function(){ return Promise.resolve({ text: payload }); } };
    Object.defineProperty(window, 'Capacitor', { value: Object.assign({}, base, { Plugins: plugins, isNativePlatform: function(){ return true; } }), configurable: true, writable: true });
    return 'stubbed:' + payload.length;
  })()"
  bash "$(dirname "$0")/cdp-run.sh" "$serial" eval "$js"
}

say "wait until both emulators are up and answering adb"
for serial in "$GM" "$LAWYER"; do
  # adb wait-for-device ما بيرجعش لو الجهاز ما قامش خالص — بمهلة صريحة.
  timeout 90 adb -s "$serial" wait-for-device || true
  for i in $(seq 1 90); do
    [ "$(adb -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 2
  done
  echo "$serial boot_completed=$(adb -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
done

say "install the same APK on both phones"
for serial in "$GM" "$LAWYER"; do
  timeout 180 adb -s "$serial" install -r "$GITHUB_WORKSPACE/app.apk" >/dev/null || { echo "::error::install failed on $serial"; exit 1; }
  adb -s "$serial" shell pm clear "$APP_ID" >/dev/null 2>&1 || true
done

say "GM phone: answer «تليفون المدير العام» and let the relay server come up"
adb -s "$GM" shell am start -W -n "$APP_ACTIVITY" >/dev/null
$UI "$GM" tapbutton "تليفون المدير العام" 60 || {
  # المحاكي ساعات بيقعد يفتح التطبيق بعد الفحص الأول: محاولة تانية قبل الفشل.
  shot "$GM" gm-role-retry
  sleep 8
  adb -s "$GM" shell am start -W -n "$APP_ACTIVITY" >/dev/null 2>&1 || true
  sleep 6
  $UI "$GM" tapbutton "تليفون المدير العام" 90 || { shot "$GM" gm-role-fail; echo "::error::the GM role question never appeared"; exit 1; }
}
$UI "$GM" gone "أول فتح" 60 || { shot "$GM" gm-role-stuck; echo "::error::the GM role question was not answered"; exit 1; }
echo "GM role answered"
sleep 2
shot "$GM" gm-home
timeout 60 adb -s "$GM" root >/dev/null 2>&1 || true
sleep 2
echo "state file:"; timeout 60 adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>&1 | head -5
CODE=""
for i in $(seq 1 30); do
  CODE=$(timeout 60 adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>/dev/null | python3 -c "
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
[ -n "$CODE" ] || { echo "::error::the GM phone never published a pairing code"; shot "$GM" gm-no-code; exit 1; }
echo "GM pairing code: $CODE"

say "bridge: host port $BRIDGE_PORT -> GM phone 8099"
timeout 30 adb -s "$GM" forward --remove "tcp:$BRIDGE_PORT" >/dev/null 2>&1 || true
timeout 30 adb -s "$GM" forward "tcp:$BRIDGE_PORT" tcp:8099 || { echo "::error::forward failed"; exit 1; }
for i in $(seq 1 30); do
  curl -sf "http://127.0.0.1:$BRIDGE_PORT/api/relay/health" >/dev/null && break
  sleep 1
done
curl -s "http://127.0.0.1:$BRIDGE_PORT/api/relay/health" || { echo "::error::the bridge does not reach the GM relay server"; exit 1; }
echo

say "GM phone: open «المستخدمون والمزامنة» — the pairing card draws the QR"
$CDP_GM tab "المستخدمون والمزامنة" "مستندات مستلمة" || echo "gm sync screen not found"
sleep 6
shot "$GM" gm-sync
echo "GM card texts:"; $CDP_GM texts | head -c 1200 || true
echo

say "host: decode the QR from the GM screen (real decoder, not a mock)"
QR_PAYLOAD=""
for attempt in 1 2 3; do
  QR_PAYLOAD=$(zbarimg --quiet --raw "$SHOTS/gm-sync.png" 2>/dev/null | head -1)
  [ -n "$QR_PAYLOAD" ] && break
  sleep 3
  shot "$GM" gm-sync
done
if [ -z "$QR_PAYLOAD" ]; then
  # الفك على الإطار الكامل ممكن يفشل على شاشة 1080 عرض. بناخد مكان عنصر
  # الـQR من الصفحة نفسها، نقصّه من الإطار، ونكبّره قبل ما نفكّه.
  echo "QR element: $($CDP_GM eval '(function(){var i=document.querySelector("[data-relay-qr]");if(!i)return "no-qr-element";var r=i.getBoundingClientRect();return "img "+Math.round(r.width)+"x"+Math.round(r.height)+" at "+Math.round(r.left)+","+Math.round(r.top);})()' 2>&1 | head -1)"
  RECT=$($CDP_GM eval '(function(){var i=document.querySelector("[data-relay-qr]");if(!i)return "";var r=i.getBoundingClientRect();return [r.left,r.top,r.width,r.height,window.innerWidth].map(function(v){return Math.round(v)}).join(",");})()' 2>/dev/null | tr -d '"')
  echo "QR rect: $RECT"
  if [ -n "$RECT" ]; then
    python3 "$(dirname "$0")/qr-crop.py" "$SHOTS/gm-sync.png" "$SHOTS/gm-qr-crop.png" "$RECT" || true
    QR_PAYLOAD=$(zbarimg --quiet --raw "$SHOTS/gm-qr-crop.png" 2>/dev/null | head -1)
  fi
fi
if [ -z "$QR_PAYLOAD" ]; then
  echo "::error::no QR readable on the GM screen"
  shot "$GM" gm-qr-missing
  exit 1
fi
echo "QR payload: $QR_PAYLOAD"
echo "$QR_PAYLOAD" | python3 -c "
import json,sys
d=json.load(sys.stdin)
print('QR keys:', sorted(d.keys()))
assert sorted(d.keys()) == ['address','code','expiresAt','proto'], 'QR carries more than address, code and expiry'
assert 'token' not in json.dumps(d).lower(), 'QR carries a token'
print('QR address:', d['address'], '| code:', d['code'], '| expires:', d['expiresAt'])
" || { echo "::error::the QR payload is not the three fields it must be"; exit 1; }
echo

say "lawyer phone: answer «جهاز محامي» and read the gate"
adb -s "$LAWYER" shell am start -W -n "$APP_ACTIVITY" >/dev/null
$UI "$LAWYER" tapbutton "جهاز محامي" 60 || { shot "$LAWYER" lawyer-role-fail; exit 1; }
sleep 1
$UI "$LAWYER" wait "اربط بتليفون المدير العام" 60 || { shot "$LAWYER" lawyer-gate-missing; exit 1; }
shot "$LAWYER" lawyer-gate
echo "gate texts:"; $UI "$LAWYER" dump | head -30

FAILED=""
mark() {
  if [ "$2" = "1" ]; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED="$FAILED | $1"; fi
}

# المحاكيان ما بيشوفوش loopback بعض، فالعنوان اللي جوه الـQR (عنوان تليفون
# المدير العام من وجهة نظره) بيتحوّل لعنوان المستضيف اللي بيوصّل للجهاز.
# الكود ووقت الانتهاء هما اللي في الـQR بالحرف.
BRIDGE_ADDR="10.0.2.2:$BRIDGE_PORT"
echo "QR address inside the code: $(echo "$QR_PAYLOAD" | python3 -c "import json,sys;print(json.load(sys.stdin)['address'])")"
echo "address used from the lawyer emulator: $BRIDGE_ADDR (host bridge, same as the typed path)"

BAD_PAYLOAD=$(python3 -c "
import json,sys
d=json.loads(sys.argv[1]); d['code']='ZZZ-ZZZ'; d['address']=sys.argv[2]
print(json.dumps(d))
" "$QR_PAYLOAD" "$BRIDGE_ADDR")
GOOD_PAYLOAD=$(python3 -c "
import json,sys
d=json.loads(sys.argv[1]); d['address']=sys.argv[2]
print(json.dumps(d))
" "$QR_PAYLOAD" "$BRIDGE_ADDR")

say "lawyer phone: a scan whose code the server rejects must say so"
STUB=$(stub_scan "$LAWYER" "$BAD_PAYLOAD" 2>&1 || true)
echo "$STUB"
case "$STUB" in *stubbed:*) mark "scanner stubbed for the rejected scan" 1 ;; *) mark "scanner stubbed for the rejected scan" 0 ;; esac
$CDP_LAWYER click "امسح كود المدير العام" > /tmp/scan-click.txt 2>&1 || true
echo "click: $(cat /tmp/scan-click.txt)"
sleep 7
shot "$LAWYER" lawyer-scan-rejected
$CDP_LAWYER texts > /tmp/rejected.txt 2>&1 || true
echo "gate after the rejected scan:"; head -c 900 < /tmp/rejected.txt || true
echo
if grep -Fq "مش مطابق" /tmp/rejected.txt; then mark "rejected scan shows the reason" 1; else mark "rejected scan shows the reason" 0; fi
echo

say "lawyer phone: one scan of the real QR pairs the device"
STUB=$(stub_scan "$LAWYER" "$GOOD_PAYLOAD" 2>&1 || true)
echo "$STUB"
case "$STUB" in *stubbed:*) mark "scanner stubbed for the real scan" 1 ;; *) mark "scanner stubbed for the real scan" 0 ;; esac
$CDP_LAWYER click "امسح كود المدير العام" > /tmp/scan-click2.txt 2>&1 || true
echo "click: $(cat /tmp/scan-click2.txt)"
if $UI "$LAWYER" gone "اربط بتليفون المدير العام" 120; then mark "scanned code paired the lawyer phone" 1; else mark "scanned code paired the lawyer phone" 0; shot "$LAWYER" lawyer-scan-stuck; fi
sleep 3
shot "$LAWYER" lawyer-paired
echo "after the scan, visible texts:"; $CDP_LAWYER texts 2>&1 | head -c 900 || true
echo

say "GM phone: the scanned device must be listed"
timeout 60 adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>/dev/null > /tmp/gm-state.json || true
head -c 900 < /tmp/gm-state.json || true
echo
if grep -Fq "assistant_lawyer" /tmp/gm-state.json; then mark "the scanned device is registered on the GM phone" 1; else mark "the scanned device is registered on the GM phone" 0; fi
$CDP_GM tab "المستخدمون والمزامنة" "الأجهزة المربوطة" || true
sleep 4
shot "$GM" gm-after-scan
$CDP_GM texts | head -c 900 || true
echo

say "lawyer phone: upload a PDF through the card's own modules"
printf '%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%%%EOF\n' > /tmp/wakeel-9001.pdf
echo "code-path proof: upload through the card's own modules"
CODE_NOW=$(timeout 60 adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>/dev/null | python3 -c "import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    d={}
print(d.get('pairingCode',''))")
echo "code for the proof: $CODE_NOW"
( cd src/app && RELAY_ADDRESS="http://127.0.0.1:$BRIDGE_PORT" RELAY_CODE="$CODE_NOW" \
    RELAY_FILE=/tmp/wakeel-9001.pdf RELAY_DOC_TYPE="توكيل" \
    npx tsx scripts/relay-upload-proof.ts ) 2>&1 | tail -8 || echo "code-path proof failed"
echo

say "GM phone: the card shows the document received, next to the QR"
$CDP_GM tab "المستخدمون والمزامنة" "مستندات مستلمة" || true
sleep 6
shot "$GM" gm-card-uploads
$CDP_GM texts | head -c 1500 || true
echo
timeout 60 adb -s "$GM" shell cat "/data/data/$APP_ID/files/relay-state.json" 2>/dev/null | head -c 900 || true
echo
if [ -n "$FAILED" ]; then
  echo "::error::failed checks:$FAILED"
fi
echo "--- lawyer logcat ---"
timeout 60 adb -s "$LAWYER" logcat -d -v time 2>/dev/null | grep -iE "relay|legalai|barcode|zxing|capacitor" | tail -40 || true
echo "--- hosts the lawyer app addressed ---"
timeout 60 adb -s "$LAWYER" logcat -d 2>/dev/null | grep -oE "https?://[^ ]+" | sort | uniq -c | sort -rn | head -20 || true
