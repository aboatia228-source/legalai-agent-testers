#!/usr/bin/env bash
# Takes the seeded office down and brings it back, so a run can watch the phone
# while the office is unreachable and again when it returns.
#   office-control.sh down
#   office-control.sh up
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
APP="${GITHUB_WORKSPACE:-$ROOT}"
DATA="${OFFICE_DATA:-$APP/office-data}"
LOG="$APP/office.log"
SERVER="$APP/src/office/dist-runner/server.cjs"

down() {
  echo "office: going offline at $(date -u +%H:%M:%SZ)"
  pkill -f 'dist-runner/server.cjs' >/dev/null 2>&1
  for i in $(seq 1 40); do
    if ! curl -sf -m 2 http://127.0.0.1:3000/api/health >/dev/null 2>&1; then
      echo "office: offline after $i checks"
      return 0
    fi
    sleep 0.25
  done
  echo "office: still answering after 10s, killing harder"
  pkill -9 -f 'dist-runner/server.cjs' >/dev/null 2>&1
  sleep 1
  return 0
}

up() {
  echo "office: coming back at $(date -u +%H:%M:%SZ)"
  if [ ! -f "$SERVER" ]; then
    echo "office: no server bundle at $SERVER"
    return 1
  fi
  cd "$APP/src/office" || return 1
  LEGALAI_DATA_DIR="$DATA" PORT=3000 LEGALAI_OFFICE_NAME="مكتب الاختبار" \
    setsid node "$SERVER" >> "$LOG" 2>&1 &
  for i in $(seq 1 90); do
    if curl -sf -m 2 http://127.0.0.1:3000/api/health >/dev/null 2>&1; then
      echo "office: up again after ${i}s"
      return 0
    fi
    sleep 1
  done
  echo "office: did not come back within 90s"
  return 1
}

case "${1:-}" in
  down) down ;;
  up) up ;;
  *) echo "usage: office-control.sh down|up"; exit 2 ;;
esac
