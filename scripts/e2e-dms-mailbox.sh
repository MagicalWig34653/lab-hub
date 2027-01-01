#!/usr/bin/env bash
# Card 96C2AA27: a mailbox with per-folder settings, E2E with a real Dovecot IMAP server (synthetic mails), real backend, database and
# worker. Dovecot writes a rawlog of every session, so the spec can prove which mails were never fetched. Same requirements as
# scripts/e2e-dms-ocr-failure.sh, plus Docker, curl and openssl. Usage: scripts/e2e-dms-mailbox.sh    Pictures and the rawlog excerpt
# go to E2E_SCREENSHOT_DIR when set.
set -euo pipefail
IMAGE="dovecot/dovecot:2.3.21"
export E2E_MAIL_PASSWORD="synthetic-mail-pw"   # exists only in the throwaway container
WORK="$(mktemp -d "${TMPDIR:-/tmp}/labhub-e2e-dovecot.XXXXXX")"
container=""
trap '[ -n "$container" ] && docker rm -fv "$container" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=localhost" -keyout "$WORK/e2e-key.pem" -out "$WORK/e2e-cert.pem" 2>/dev/null
cat > "$WORK/dovecot.conf" <<CONF
listen = *
protocols = imap
log_path = /dev/stderr
ssl = required
ssl_cert = </etc/dovecot/e2e-cert.pem
ssl_key = </etc/dovecot/e2e-key.pem
auth_mechanisms = plain login
mail_location = maildir:~/Maildir
passdb {
  driver = static
  args = password=$E2E_MAIL_PASSWORD
}
userdb {
  driver = static
  args = uid=1000 gid=1000 home=/tmp/mail/%u
}
protocol imap {
  rawlog_dir = /tmp/rawlog
}
CONF

container="$(docker create -p 127.0.0.1::993 "$IMAGE")"
# docker cp, not a bind mount: works whatever the Docker host shares
for f in dovecot.conf e2e-cert.pem e2e-key.pem; do docker cp "$WORK/$f" "$container:/etc/dovecot/$f"; done
docker start "$container" >/dev/null
docker exec "$container" sh -c 'mkdir -p /tmp/rawlog /tmp/mail && chmod 777 /tmp/rawlog /tmp/mail'
E2E_IMAP_PORT="$(docker port "$container" 993/tcp | sed -n '1s/.*://p')"
export E2E_IMAP_PORT E2E_MAIL_CONTAINER="$container"
ready=""
for _ in $(seq 1 60); do
  if curl -fsk --max-time 5 --user "intake:$E2E_MAIL_PASSWORD" "imaps://127.0.0.1:$E2E_IMAP_PORT/" >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[ -n "$ready" ] || { echo "ERROR: mail server not ready" >&2; docker logs "$container" 2>&1 | tail -20 >&2; exit 3; }

# The test server listens on localhost with a self-signed certificate: allowed for this run only.
SECRET_KEY="$(openssl rand -hex 32)"
export SECRET_KEY DMS_ALLOW_INTERNAL_TARGETS=true DMS_MAIL_TLS_VERIFY=false DMS_MAIL_PORT_ALLOWLIST="$E2E_IMAP_PORT"
E2E_SPEC=e2e/dms-mailbox.spec.ts DMS_OCR_ENABLED=false "$(dirname "$0")/e2e-dms-ocr-failure.sh"
