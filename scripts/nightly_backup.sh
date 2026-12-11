#!/usr/bin/env bash
# Nightly production DB backup: wake the Render instance, trigger POST /run,
# then verify that a fresh daily object dated today (UTC) exists.
# Called from .github/workflows/backup-nightly.yml. Needs RUN_TOKEN in the env.
set -uo pipefail

BASE="${BACKUP_BASE:-https://fazlaka-db-backup.onrender.com}"
: "${RUN_TOKEN:?RUN_TOKEN is not set}"

fail() { echo "::error::$*"; exit 1; }

# 1. wake the free Render instance until /status answers
up=0
for i in $(seq 1 40); do
  code=$(curl -s -o /tmp/status.json -w '%{http_code}' --max-time 30 "$BASE/status?cb=$(date +%s)" || true)
  if [ "$code" = "200" ]; then up=1; echo "instance answered after $i attempt(s)"; break; fi
  echo "wake attempt $i -> $code"
  sleep 15
done
[ "$up" = "1" ] || fail "instance never answered /status"
echo "status before: $(cat /tmp/status.json)"

# 2. trigger the backup
code=$(curl -s -o /tmp/run.json -w '%{http_code}' --max-time 60 -X POST -H "X-Run-Token: $RUN_TOKEN" "$BASE/run" || true)
echo "POST /run -> $code $(cat /tmp/run.json)"
case "$code" in
  202|409) : ;;
  *) fail "POST /run returned $code" ;;
esac

# 3. wait for a run dated today (UTC) and verify a fresh object
today=$(date -u +%Y%m%d)
echo "expecting a daily object dated $today (UTC)"
for i in $(seq 1 60); do
  sleep 15
  curl -s --max-time 30 "$BASE/status?cb=$(date +%s)" -o /tmp/status.json || true
  line=$(python3 -c "import json;d=json.load(open('/tmp/status.json'));print((d.get('last_run_at') or '-'),(d.get('last_object') or '-'),d.get('running'),d.get('last_ok'))" 2>/dev/null || echo "unreadable - True True")
  echo "poll $i: $line"
  set -- $line
  run_at="${1:-}"; obj="${2:-}"; running="${3:-}"
  run_day=$(printf '%s' "$run_at" | tr -cd '0-9' | cut -c1-8)
  obj_day=$(printf '%s' "$obj" | tr -cd '0-9' | cut -c1-8)
  if [ "$run_day" = "$today" ] && [ "$obj_day" = "$today" ]; then
    echo "fresh object present: $obj"
    exit 0
  fi
  if [ "$i" -ge 6 ] && [ "$running" = "False" ]; then
    fail "run finished but last_run_at is not today (last_run_at=$run_at object=$obj)"
  fi
done
fail "no fresh object dated $today appeared within the window"
