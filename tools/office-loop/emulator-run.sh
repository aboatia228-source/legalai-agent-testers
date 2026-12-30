#!/usr/bin/env bash
# Runs inside the emulator step. The emulator action feeds the script to `sh` one
# line at a time, so every step lives here instead of in the YAML.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"

adb install -r "$GITHUB_WORKSPACE/app.apk" || { echo "::error::the APK did not install"; exit 1; }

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
echo "walker exit: $WALK"

sleep 1
pkill -f 'adb logcat' >/dev/null 2>&1 || true
kill "$LOGCAT_PID" >/dev/null 2>&1 || true
if [ -f "$GITHUB_WORKSPACE/evidence/logcat.txt" ]; then
  echo "logcat lines: $(wc -l < "$GITHUB_WORKSPACE/evidence/logcat.txt")"
  echo "--- app process lines ---"
  grep -E "com\.legalai\.lawyerpro\.main|FATAL|ANR in" "$GITHUB_WORKSPACE/evidence/logcat.txt" | tail -40 || true
fi
exit $WALK
