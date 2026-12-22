#!/usr/bin/env bash
# WP-H17: E2E "OCR job failed for good -> visible, retryable error state" against a REAL local backend with a real database and a real
# worker process (no mocks, no new services, headless Playwright). Needs:
#   - a local Postgres container (default labhub-pg-h10b, port 15432), pdftotext/pdfinfo (poppler) on the host
#   - a built binary: swift build --product App --scratch-path "$LH_SCRATCH" (default $TMPDIR/labhub-build); nothing is built here
#   - pwa/node_modules (npm ci) and Playwright Chromium
# Usage: scripts/e2e-dms-ocr-failure.sh      Creates a fresh database labhub_e2e_h17_<pid> and drops it at the end.
# E2E_SPEC runs another spec of the same setup (see scripts/e2e-dms-views-bulk.sh, scripts/e2e-start.sh). CI: .github/workflows/dms-ocr-failure.yml.
set -euo pipefail
cd "$(dirname "$0")/.."

CONTAINER="${E2E_DB_CONTAINER:-labhub-pg-h10b}"
DB_PORT="${TEST_DB_PORT:-15432}"
DB_USER="${TEST_DB_USER:-labhub}"
DB_PASSWORD="${TEST_DB_PASSWORD:-devtest-pw}"   # synthetic development password of the local test container
SCRATCH="${LH_SCRATCH:-${TMPDIR:-/tmp}/labhub-build}"
APP="${E2E_APP_BIN:-$SCRATCH/debug/App}"
BACKEND_PORT="${E2E_BACKEND_PORT:-8091}"
UI_PORT="${E2E_PORT:-5191}"
DB="labhub_e2e_h17_$$"
TOKEN="e2e-setup-$(date +%s)-$$"

[ -x "$APP" ] || { echo "ERROR: binary missing: $APP (swift build --product App --scratch-path \"$SCRATCH\")" >&2; exit 2; }
if ! command -v pdftotext >/dev/null || ! command -v pdfinfo >/dev/null; then echo "ERROR: pdftotext/pdfinfo missing (poppler)" >&2; exit 2; fi
docker exec "$CONTAINER" psql -U "$DB_USER" -d postgres -Atc 'SELECT 1' >/dev/null || { echo "ERROR: database container $CONTAINER not reachable" >&2; exit 2; }

serve_pid=""
cleanup() {
  [ -n "$serve_pid" ] && kill "$serve_pid" 2>/dev/null || true
  rm -rf "${SHIMS:-/nonexistent-shims}"
  [ -n "${E2E_KEEP_DB:-}" ] && { echo "database kept: $DB"; return; }
  docker exec "$CONTAINER" psql -U "$DB_USER" -d postgres -Atc "DROP DATABASE IF EXISTS $DB WITH (FORCE)" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker exec "$CONTAINER" psql -U "$DB_USER" -d postgres -Atc "CREATE DATABASE $DB" >/dev/null

export DB_HOST=127.0.0.1 DB_PORT="$DB_PORT" DB_NAME="$DB" DB_USER DB_PASSWORD AUTO_MIGRATE=true
export SETUP_TOKEN="$TOKEN" PUBLIC_URL="http://localhost:$UI_PORT" WEBAUTHN_RP_ID=localhost
export OCR_TMPDIR="${TMPDIR:-/tmp}"

# At start the worker only checks via `--version` that ocrmypdf/tesseract/gs exist (OCRToolEngine.preflight). Neither scenario of this E2E calls
# them (text layer -> pdftotext, the damaged file already fails in pdfinfo). If a tool is missing on the host, a preflight stub sits at the END of
# PATH (real tools win); any other call of the stub fails loudly with exit 99.
# Real OCR (scanned PDF) is covered by scripts/ocr-container-test.sh and `npm run test:e2e:dms` with the worker image.
SHIMS="$(mktemp -d "${TMPDIR:-/tmp}/labhub-e2e-shims.XXXXXX")"
shim() { # name, version output
  command -v "$1" >/dev/null 2>&1 && return 0
  # shellcheck disable=SC2016 # the stub evaluates $1 itself
  printf '#!/bin/sh\nif [ "$1" = "--version" ]; then echo "%s"; exit 0; fi\nif [ "$1" = "--list-langs" ]; then printf "List of available languages (2):\\ndeu\\neng\\n"; exit 0; fi\necho "%s: preflight stub of the E2E script only" >&2; exit 99\n' "$2" "$1" >"$SHIMS/$1"
  chmod +x "$SHIMS/$1"; echo "note: $1 missing on the host, preflight stub active (never used for real work)"
}
shim ocrmypdf 15.4.4; shim tesseract "tesseract 5.3.4"; shim gs 10.02.1
export PATH="$PATH:$SHIMS"

LOG="${TMPDIR:-/tmp}/labhub-e2e-h17-serve.log"
"$APP" serve --hostname 127.0.0.1 --port "$BACKEND_PORT" >"$LOG" 2>&1 &
serve_pid=$!
for _ in $(seq 1 60); do
  curl -fsS "http://127.0.0.1:$BACKEND_PORT/health" >/dev/null 2>&1 && break
  kill -0 "$serve_pid" 2>/dev/null || { echo "ERROR: backend exited, log: $LOG" >&2; tail -20 "$LOG" >&2; exit 3; }
  sleep 1
done

# Optional counter-check: SQL after the migrations (e.g. E2E_PRE_SQL='DROP TRIGGER dms_ocr_job_quarantined ON jobs' -> the E2E must fail).
[ -n "${E2E_PRE_SQL:-}" ] && docker exec "$CONTAINER" psql -U "$DB_USER" -d "$DB" -Atc "$E2E_PRE_SQL"

cd pwa
E2E_PORT="$UI_PORT" E2E_BACKEND_URL="http://127.0.0.1:$BACKEND_PORT" E2E_SETUP_TOKEN="$TOKEN" E2E_DMS_FAILURE=1 \
E2E_WORKER_LOG="${TMPDIR:-/tmp}/labhub-e2e-h17-worker.log" E2E_APP_BIN="$APP" E2E_DB_CONTAINER="$CONTAINER" E2E_DB_NAME="$DB" \
  npx playwright test "${E2E_SPEC:-e2e/dms-ocr-failure.spec.ts}"
