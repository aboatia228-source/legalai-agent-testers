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

python3 "$ROOT/tools/office-loop/walk-screens.py"
WALK=$?
echo "walker exit: $WALK"
exit $WALK
