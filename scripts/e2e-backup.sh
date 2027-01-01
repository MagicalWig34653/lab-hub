#!/usr/bin/env bash
# Card 2EB68EE8: E2E "set the backup target in the PWA, back up now, the copy arrives" without mocks: real backend, real
# PostgreSQL, the backup service of the stack (deploy/swarm/backup-service.sh in a postgres container), `App backup-upload`,
# a throwaway SFTP and S3 server. Needs Docker, pwa/node_modules and a built binary (builds nothing):
#   swift build --product App --scratch-path "$LH_SCRATCH"
# Usage: scripts/e2e-backup.sh      E2E_SHOTS=DIR keeps screenshots (phone and desktop, light and dark).
# Creates its own containers (suffix = process id) and a work directory under $HOME (Colima mounts only HOME), removes both.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="${E2E_APP_BIN:-${LH_SCRATCH:-${TMPDIR:-/tmp}/labhub-build}/debug/App}"
[ -x "$APP" ] || { echo "ERROR: binary missing: $APP (swift build --product App --scratch-path \"\$LH_SCRATCH\")" >&2; exit 2; }
BACKEND_PORT="${E2E_BACKEND_PORT:-8097}"
UI_PORT="${E2E_PORT:-5197}"
DB_PORT="${E2E_DB_PORT:-15497}"
SFTP_PORT="${E2E_SFTP_PORT:-13982}"
S3_PORT="${E2E_S3_PORT:-13981}"
ID="lhbke2e$$"
PG="postgres:${PG_MAJOR:-17}"

mkdir -p "$HOME/.cache"
W="$(mktemp -d "$HOME/.cache/labhub-e2e-backup.XXXXXX")"
serve_pid=""; upload_pid=""
cleanup() {
  [ -z "$serve_pid" ] || kill "$serve_pid" 2>/dev/null || true
  [ -z "$upload_pid" ] || kill "$upload_pid" 2>/dev/null || true
  docker rm -f -v "$ID-service" "$ID-db" >/dev/null 2>&1 || true
  docker volume rm "$ID-data" >/dev/null 2>&1 || true
  bash "$ROOT/scripts/test-sftp-server.sh" stop "$ID-sftp" >/dev/null 2>&1 || true
  bash "$ROOT/scripts/test-s3-server.sh" stop "$ID-s3" >/dev/null 2>&1 || true
  rm -rf "$W"
}
trap cleanup EXIT

export DB_HOST=127.0.0.1 DB_PORT DB_NAME=labhub DB_USER=labhub DB_PASSWORD=test-only AUTO_MIGRATE=true
export SETUP_TOKEN="e2e-setup-$$" PUBLIC_URL="http://localhost:$UI_PORT" WEBAUTHN_RP_ID=localhost
export SECRET_KEY="e2e-only-secret-key-0123456789abcdef" BACKUP_INTERVAL_HOURS=24 BACKUP_DIR="$W/backups"

# The database lives on its own small disk (1.6 GB in memory), so the test can fill it (card 7DBE565C).
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt o=size=1600m "$ID-data" >/dev/null
docker run -d --name "$ID-db" -v "$ID-data:/var/lib/postgresql/data" -p "127.0.0.1:$DB_PORT:5432" -e POSTGRES_USER=labhub -e POSTGRES_PASSWORD=test-only -e POSTGRES_DB=labhub "$PG" >/dev/null
for _ in $(seq 60); do docker exec "$ID-db" pg_isready -h 127.0.0.1 -U labhub >/dev/null 2>&1 && break; sleep 1; done
eval "$(bash scripts/test-sftp-server.sh start "$ID-sftp" "$SFTP_PORT")"
eval "$(bash scripts/test-s3-server.sh start "$ID-s3" "$S3_PORT")"

"$APP" serve --hostname 127.0.0.1 --port "$BACKEND_PORT" >"$W/serve.log" 2>&1 &
serve_pid=$!
for _ in $(seq 60); do
  curl -fsS "http://127.0.0.1:$BACKEND_PORT/health" >/dev/null 2>&1 && break
  kill -0 "$serve_pid" 2>/dev/null || { echo "ERROR: backend stopped" >&2; tail -20 "$W/serve.log" >&2; exit 3; }
  sleep 1
done

# The service with the files and paths of stack.backup.yaml; it shares the network of the database container.
mkdir -p "$W/backups" "$W/lh/swarm"
cp deploy/backup.sh deploy/restore.sh deploy/backup-common.sh deploy/swarm/backup-service.sh "$W/lh/"
cp deploy/swarm/secrets.sh "$W/lh/swarm/"
# As the calling user: on a Linux host the service (root in the stack) would leave dumps only root can read.
docker run -d --name "$ID-service" --user "$(id -u):$(id -g)" --network "container:$ID-db" --read-only --tmpfs /tmp \
  -v "$W/lh:/lh:ro" -v "$W/backups:/backups" \
  -e DB_HOST=127.0.0.1 -e DB_PORT=5432 -e DB_NAME=labhub -e DB_USER=labhub -e DB_PASSWORD=test-only \
  -e BACKUP_USE_SETTINGS=1 -e BACKUP_INTERVAL_HOURS=24 -e BACKUP_RETRY_SECONDS=15 "$PG" bash /lh/backup-service.sh >/dev/null

"$APP" backup-upload >"$W/upload.log" 2>&1 &
upload_pid=$!

rc=0
(cd pwa && E2E_PORT="$UI_PORT" E2E_BACKEND_URL="http://127.0.0.1:$BACKEND_PORT" E2E_SETUP_TOKEN="$SETUP_TOKEN" \
  E2E_BACKUP_DIR="$W/backups" E2E_DB_CONTAINER="$ID-db" E2E_SFTP_CONTAINER="$ID-sftp" \
  npx playwright test e2e/backup.spec.ts) || rc=$?
if [ "$rc" != 0 ]; then
  echo "--- backup service"; docker logs --tail 30 "$ID-service" 2>&1
  echo "--- backup-upload"; tail -30 "$W/upload.log"
fi
exit "$rc"
