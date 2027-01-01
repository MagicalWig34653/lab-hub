#!/usr/bin/env bash
# Card DA824314: E2E of a stalled mail source (silent server, killed worker) with real backend, database, worker and GreenMail (synthetic,
# empty mail box). Same requirements as scripts/e2e-dms-ocr-failure.sh, plus Docker and curl. Usage: scripts/e2e-dms-source-stall.sh
# Pictures go to E2E_SCREENSHOT_DIR when set.
set -euo pipefail
IMAGE="greenmail/standalone:2.1.3"      # same image as DMSMailTests
export E2E_MAIL_PASSWORD="synthetic-mail-pw"
container="$(docker run -d --rm -p 127.0.0.1::3993 \
  -e "GREENMAIL_OPTS=-Dgreenmail.setup.test.imaps -Dgreenmail.hostname=0.0.0.0 -Dgreenmail.users=intake:$E2E_MAIL_PASSWORD@example.org" "$IMAGE")"
trap 'docker rm -fv "$container" >/dev/null 2>&1 || true' EXIT
E2E_IMAP_PORT="$(docker port "$container" 3993/tcp | sed -n '1s/.*://p')"
export E2E_IMAP_PORT E2E_RELAY_PORT="${E2E_RELAY_PORT:-39931}"
ready=""
for _ in $(seq 1 60); do
  if curl -fsk --max-time 5 --user "intake:$E2E_MAIL_PASSWORD" "imaps://127.0.0.1:$E2E_IMAP_PORT/" >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[ -n "$ready" ] || { echo "ERROR: mail server not ready" >&2; docker logs "$container" 2>&1 | tail -20 >&2; exit 3; }

# The relay listens on localhost with GreenMail's self-signed certificate: allowed for this run only. 10 s is the shortest session deadline.
SECRET_KEY="$(openssl rand -hex 32)"
export SECRET_KEY DMS_ALLOW_INTERNAL_TARGETS=true DMS_MAIL_TLS_VERIFY=false DMS_MAIL_PORT_ALLOWLIST="$E2E_RELAY_PORT" DMS_MAIL_SESSION_TIMEOUT_SECONDS=10
E2E_SPEC=e2e/dms-source-stall.spec.ts DMS_OCR_ENABLED=false "$(dirname "$0")/e2e-dms-ocr-failure.sh"
