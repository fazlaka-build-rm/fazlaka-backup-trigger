#!/usr/bin/env bash
# Nightly production DB backup: wake the Render instance, trigger POST /run,
# then verify that THIS run produced a fresh daily object dated today (UTC).
# Called from .github/workflows/backup-nightly.yml. Needs RUN_TOKEN in the env.
set -uo pipefail

BASE="${BACKUP_BASE:-https://fazlaka-db-backup.onrender.com}"
: "${RUN_TOKEN:?RUN_TOKEN is not set}"

fail() { echo "::error::$*"; exit 1; }
get_status() { curl -s --max-time 30 "$BASE/status?cb=$(date +%s%N)" -o /tmp/status.json || true; }
field() { python3 -c "import json,sys;d=json.load(open('/tmp/status.json'));print(d.get('$1') if d.get('$1') is not None else '-')" 2>/dev/null || echo "unreadable"; }
day_of() { printf '%s' "$1" | tr -cd '0-9' | cut -c1-8; }

# 1. wake the free Render instance until /status answers
up=0
for i in $(seq 1 40); do
  code=$(curl -s -o /tmp/status.json -w '%{http_code}' --max-time 30 "$BASE/status?cb=$(date +%s%N)" || true)
  if [ "$code" = "200" ]; then up=1; echo "instance answered after $i attempt(s)"; break; fi
  echo "wake attempt $i -> $code"
  sleep 15
done
[ "$up" = "1" ] || fail "instance never answered /status"
echo "status before: $(cat /tmp/status.json)"

# 2. remember the run we already know about, then trigger a new one
prev_run_at=$(field last_run_at)
echo "previous last_run_at: $prev_run_at"
code=$(curl -s -o /tmp/run.json -w '%{http_code}' --max-time 60 -X POST -H "X-Run-Token: $RUN_TOKEN" "$BASE/run" || true)
echo "POST /run -> $code $(cat /tmp/run.json)"
case "$code" in
  202|409) : ;;
  *) fail "POST /run returned $code" ;;
esac

# 3. wait for a run whose last_run_at changed and is dated today, with today's object
today=$(date -u +%Y%m%d)
echo "expecting a NEW run dated $today (UTC), different from $prev_run_at"
for i in $(seq 1 60); do
  sleep 15
  get_status
  run_at=$(field last_run_at); obj=$(field last_object); running=$(field running); ok=$(field last_ok)
  echo "poll $i: last_run_at=$run_at object=$obj running=$running last_ok=$ok"
  if [ "$run_at" != "$prev_run_at" ] && [ "$(day_of "$run_at")" = "$today" ] && [ "$(day_of "$obj")" = "$today" ]; then
    [ "$ok" = "True" ] || fail "fresh object $obj but last_ok is $ok"
    echo "verified new backup: $obj ($(field last_bytes) bytes, sha256 $(field last_sha256))"
    exit 0
  fi
  if [ "$i" -ge 8 ] && [ "$running" = "False" ]; then
    fail "run finished without a new object for $today (last_run_at=$run_at object=$obj)"
  fi
done
fail "no new object dated $today appeared within the window (last_run_at=$run_at object=$obj)"
