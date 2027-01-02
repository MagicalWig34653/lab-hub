#!/usr/bin/env bash
# Card D7342E93: E2E "the server removes old helper rows on its own" with a real database and two real worker processes. Synthetic rows only.
# Needs a local Postgres container and a built `App` binary (E2E_APP_BIN); nothing is built here, and no command asks for the cleanup.
# Usage: scripts/e2e-table-retention.sh      Creates a fresh database labhub_e2e_ret_<pid> and drops it at the end. CI: .github/workflows/dms-ocr-failure.yml.
set -euo pipefail
cd "$(dirname "$0")/.."

CONTAINER="${E2E_DB_CONTAINER:-labhub-pg-h10b}"
DB_PORT="${TEST_DB_PORT:-15432}"
DB_USER="${TEST_DB_USER:-labhub}"
DB_PASSWORD="${TEST_DB_PASSWORD:-devtest-pw}"   # synthetic development password of the local test container
APP="${E2E_APP_BIN:-${LH_SCRATCH:-${TMPDIR:-/tmp}/labhub-build}/debug/App}"
DB="labhub_e2e_ret_$$"
LOGS="$(mktemp -d "${TMPDIR:-/tmp}/labhub-e2e-ret.XXXXXX")"
PIDS=()

[ -x "$APP" ] || { echo "ERROR: binary missing: $APP" >&2; exit 2; }
sql() { docker exec -i "$CONTAINER" psql -U "$DB_USER" -d "${2:-$DB}" -v ON_ERROR_STOP=1 -qAt -F '|' -c "$1"; }

cleanup() {
  for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  sql "DROP DATABASE IF EXISTS $DB WITH (FORCE)" postgres >/dev/null 2>&1 || true
  rm -rf "$LOGS"
}
trap cleanup EXIT

sql "CREATE DATABASE $DB" postgres >/dev/null
export DB_HOST=127.0.0.1 DB_PORT="$DB_PORT" DB_NAME="$DB" DB_USER DB_PASSWORD AUTO_MIGRATE=false
export PUBLIC_URL=http://localhost:8091 WEBAUTHN_RP_ID=localhost DMS_OCR_ENABLED=false
"$APP" migrate --yes >"$LOGS/migrate.log" 2>&1 || { tail -20 "$LOGS/migrate.log" >&2; exit 3; }

# 1200 old rows per table (more than one portion of 500) next to rows that have to stay. `e2e_job_refs` stands for a table that points at a job.
sql "
CREATE TABLE e2e_job_refs (job_id uuid);
INSERT INTO users (id, handle, display_name) VALUES
  ('00000000-0000-0000-0000-000000000001', 'e2e-active', 'Active'), ('00000000-0000-0000-0000-000000000002', 'e2e-away', 'Away');
INSERT INTO sessions (user_id, token_hash, created_at, last_seen_at, expires_at)
  SELECT '00000000-0000-0000-0000-000000000001', 'old-' || n, now() - interval '40 days', now() - interval '40 days', now() - interval '10 days' FROM generate_series(1, 1200) n;
INSERT INTO sessions (user_id, token_hash, last_seen_at, expires_at) VALUES
  ('00000000-0000-0000-0000-000000000001', 'valid', now(), now() + interval '1 day'),
  ('00000000-0000-0000-0000-000000000002', 'last-of-away', now() - interval '40 days', now() - interval '10 days');
INSERT INTO auth_challenges (purpose, challenge, expires_at) SELECT 'login', '\x00', now() - interval '2 days' FROM generate_series(1, 1200);
INSERT INTO auth_challenges (purpose, challenge, expires_at) SELECT 'login', '\x00', now() + interval '5 minutes' FROM generate_series(1, 3);
INSERT INTO rate_limit_events (key, occurred_at) SELECT 'e2e', now() - interval '2 days' FROM generate_series(1, 1200);
INSERT INTO rate_limit_events (key, occurred_at) SELECT 'e2e', now() FROM generate_series(1, 5);
INSERT INTO jobs (kind, state, finished_at) SELECT 'e2e.old', 'done', now() - interval '40 days' FROM generate_series(1, 1200);
INSERT INTO jobs (kind, state, finished_at) VALUES ('e2e.recent', 'done', now() - interval '1 day'), ('e2e.failed', 'failed_permanent', now() - interval '40 days');
WITH j AS (INSERT INTO jobs (kind, state, finished_at) VALUES ('e2e.referenced', 'done', now() - interval '40 days') RETURNING id) INSERT INTO e2e_job_refs SELECT id FROM j;
" >/dev/null

counts() {
  sql "SELECT 'auth_challenges', count(*) FROM auth_challenges UNION ALL SELECT 'sessions', count(*) FROM sessions
       UNION ALL SELECT 'rate_limit_events', count(*) FROM rate_limit_events UNION ALL SELECT 'jobs', count(*) FROM jobs"
}
expected=$'auth_challenges|3\nsessions|2\nrate_limit_events|5\njobs|3'
before="$(counts)"

for i in 1 2; do "$APP" worker --kinds dms.verify >"$LOGS/worker$i.log" 2>&1 & PIDS+=("$!"); done
for _ in $(seq 1 60); do
  [ "$(counts)" = "$expected" ] && break
  sleep 1
done
after="$(counts)"

printf 'before:\n%s\nafter:\n%s\n' "$before" "$after"
for i in 1 2; do
  kill -0 "${PIDS[$((i - 1))]}" 2>/dev/null || { echo "ERROR: worker $i is not running" >&2; tail -20 "$LOGS/worker$i.log" >&2; exit 1; }
  if grep -E 'Cleanup failed|\[ (ERROR|CRITICAL) \]' "$LOGS/worker$i.log" >&2; then echo "ERROR: worker $i logged an error" >&2; exit 1; fi
done
[ "$after" = "$expected" ] || { echo "ERROR: expected after the cleanup:" >&2; echo "$expected" >&2; exit 1; }
echo "OK: old rows removed by two workers, valid rows kept, no errors"
