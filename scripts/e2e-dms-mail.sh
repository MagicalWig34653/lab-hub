#!/usr/bin/env bash
# Card 8346CF56: mail intake E2E with a real IMAP server (GreenMail container, synthetic mails), real backend, database and worker:
# choose what is stored, take in a mail with an attachment, delete both for good. Same requirements as scripts/e2e-dms-ocr-failure.sh, plus
# Docker and curl. Usage: scripts/e2e-dms-mail.sh      Pictures go to E2E_SCREENSHOT_DIR when set.
# scripts/e2e-dms-mail-rules.sh runs another spec of the same setup.
set -euo pipefail
IMAGE="greenmail/standalone:2.1.3"      # same image as DMSMailTests
export E2E_MAIL_PASSWORD="synthetic-mail-pw"
container="$(docker run -d --rm -p 127.0.0.1::3993 -p 127.0.0.1::3025 \
  -e "GREENMAIL_OPTS=-Dgreenmail.setup.test.imaps -Dgreenmail.setup.test.smtp -Dgreenmail.hostname=0.0.0.0 -Dgreenmail.users=intake:$E2E_MAIL_PASSWORD@example.org" "$IMAGE")"
trap 'docker rm -fv "$container" >/dev/null 2>&1 || true' EXIT
port_of() { docker port "$container" "$1/tcp" | sed -n '1s/.*://p'; }
E2E_IMAP_PORT="$(port_of 3993)"; E2E_SMTP_PORT="$(port_of 3025)"
export E2E_IMAP_PORT E2E_SMTP_PORT
ready=""
for _ in $(seq 1 60); do
  if curl -fsk --max-time 5 --user "intake:$E2E_MAIL_PASSWORD" "imaps://127.0.0.1:$E2E_IMAP_PORT/" >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[ -n "$ready" ] || { echo "ERROR: mail server not ready" >&2; docker logs "$container" 2>&1 | tail -20 >&2; exit 3; }

# The test server listens on localhost with a self-signed certificate: allowed for this run only.
SECRET_KEY="$(openssl rand -hex 32)"
export SECRET_KEY DMS_ALLOW_INTERNAL_TARGETS=true DMS_MAIL_TLS_VERIFY=false DMS_MAIL_PORT_ALLOWLIST="$E2E_IMAP_PORT"
E2E_SPEC="${E2E_SPEC:-e2e/dms-mail.spec.ts}" DMS_OCR_ENABLED=false "$(dirname "$0")/e2e-dms-ocr-failure.sh"
