#!/usr/bin/env bash
# Runs inside the android-emulator-runner action, with the first (GM) emulator
# already up. Starts the second (lawyer) emulator from the same installed image,
# waits for it, then hands both to two-sides.sh.
#
# ليه ملف مش أسطر في الوركفلو: الأكشن بينفّذ كل سطر في شل لوحده، فأي متغير
# (زي SDK) بيضيع بين السطور، والنتيجة كانت '/emulator/emulator: No such file'.
set -uo pipefail

SDK="${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}"
export PATH="$SDK/platform-tools:$SDK/emulator:$SDK/cmdline-tools/latest/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
SHOTS="${SHOTS:-$PWD/evidence}"
mkdir -p "$SHOTS"

echo "--- phones before ---"
adb devices

echo "--- second emulator (lawyer) ---"
echo no | avdmanager create avd -n lawyer -k "system-images;android-33;default;x86_64" -d pixel_6 --force || true
nohup "$SDK/emulator/emulator" -avd lawyer -port 5556 -no-window -no-audio \
  -no-boot-anim -no-snapshot -gpu swiftshader_indirect -memory 2048 \
  > "${GITHUB_WORKSPACE:-/tmp}/lawyer-emulator.log" 2>&1 &
timeout 420 adb -s emulator-5556 wait-for-device || {
  echo "::error::lawyer emulator never appeared"; tail -40 "${GITHUB_WORKSPACE:-/tmp}/lawyer-emulator.log"; exit 1; }
BOOTED=""
for i in $(seq 1 150); do
  BOOTED=$(adb -s emulator-5556 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
  [ "$BOOTED" = "1" ] && break
  sleep 2
done
[ "$BOOTED" = "1" ] || {
  echo "::error::lawyer emulator did not finish booting"; tail -40 "${GITHUB_WORKSPACE:-/tmp}/lawyer-emulator.log"; exit 1; }
for setting in window_animation_scale transition_animation_scale animator_duration_scale; do
  adb -s emulator-5556 shell settings put global "$setting" 0 || true
done
echo "--- phones ---"
adb devices

bash "$HERE/two-sides.sh"
RC=$?

echo "--- lawyer logcat ---"
timeout 90 adb -s emulator-5556 logcat -d > "${GITHUB_WORKSPACE:-/tmp}/lawyer-logcat.txt" 2>/dev/null || true
timeout 90 adb -s emulator-5554 logcat -d > "${GITHUB_WORKSPACE:-/tmp}/gm-logcat.txt" 2>/dev/null || true
echo "--- hosts the lawyer app addressed ---"
grep -oE 'https?://[0-9a-zA-Z._:-]+[^" ]*' "${GITHUB_WORKSPACE:-/tmp}/lawyer-logcat.txt" 2>/dev/null | sort | uniq -c | sort -rn | head -30 || true
echo "--- office paths (must be empty) ---"
grep -E '/api/access/(whoami|pairing-token|claim-owner)|/api/sync' "${GITHUB_WORKSPACE:-/tmp}/lawyer-logcat.txt" 2>/dev/null | head -20 || true
exit $RC
