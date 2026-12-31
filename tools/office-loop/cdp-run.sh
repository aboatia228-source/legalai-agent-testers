#!/usr/bin/env bash
# يفتح بورت بروتوكول التطوير للـWebView على الجهاز، ويشغّل أمر cdp.js عليه.
# لازم يكون تشخيص الـWebView مفتوح (بيحصل في بناء debug).
set -uo pipefail
SERIAL="$1"; shift
APP_ID="${APP_ID:-com.legalai.lawyerpro.main}"
PORT="${CDP_PORT:-9222}"
PID=$(adb -s "$SERIAL" shell pidof "$APP_ID" 2>/dev/null | tr -d '\r')
if [ -z "$PID" ]; then echo "app not running on $SERIAL" >&2; exit 1; fi
adb -s "$SERIAL" forward --remove "tcp:$PORT" >/dev/null 2>&1 || true
adb -s "$SERIAL" forward "tcp:$PORT" "localabstract:webview_devtools_remote_$PID" >/dev/null || exit 1
sleep 1
if ! curl -sf "http://127.0.0.1:$PORT/json" >/dev/null; then
  echo "devtools socket not answering on $SERIAL (pid $PID)" >&2
  exit 2
fi
node "$(dirname "$0")/cdp.js" "$PORT" "$@"
