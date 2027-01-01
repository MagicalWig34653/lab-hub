#!/usr/bin/env bash
# Card 7B6E2581: the hub fetches mail from a server in the own network without any address setting. A real IMAP server (GreenMail, TLS, port 993)
# runs in a container with a private address; the hub reaches it by name with a verified certificate. A second run with
# The switches set to false show that they still block it, also for the import and connected services. All data is made up.
# Same setup and requirements as scripts/e2e-dms-ocr-failure.sh, plus openssl and passwordless sudo (one line in /etc/hosts, removed at the end),
# so it is meant for the CI runner (Linux: the host reaches container addresses). Usage: scripts/e2e-local-mail.sh
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE=greenmail/standalone:2.1.3
HOST=mail.hub-e2e.home.arpa
NAME="labhub-e2e-mail-$$"
MAIL_USER=intake MAIL_PASSWORD=synthetic-mail-pw   # exists only in the throwaway container
WORK="$(mktemp -d "${TMPDIR:-/tmp}/labhub-e2e-mail.XXXXXX")"
MARK="# $NAME"
cleanup() {
  docker rm -fv "$NAME" >/dev/null 2>&1 || true
  sudo -n sed -i "/$MARK\$/d" /etc/hosts 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT
sudo -n true || { echo "ERROR: needs passwordless sudo for the name in /etc/hosts" >&2; exit 2; }

mkdir "$WORK/certs"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Synthetic test CA" -keyout "$WORK/ca.key" -out "$WORK/certs/ca.pem" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=$HOST" -keyout "$WORK/server.key" -out "$WORK/server.csr" 2>/dev/null
printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\n' "$HOST" > "$WORK/server.ext"
openssl x509 -req -in "$WORK/server.csr" -CA "$WORK/certs/ca.pem" -CAkey "$WORK/ca.key" -CAcreateserial -days 2 -extfile "$WORK/server.ext" -out "$WORK/server.pem" 2>/dev/null
openssl pkcs12 -export -inkey "$WORK/server.key" -in "$WORK/server.pem" -certfile "$WORK/certs/ca.pem" -name greenmail -passout pass:changeit -out "$WORK/certs/mail.p12"
chmod 755 "$WORK" "$WORK/certs"; chmod 644 "$WORK/certs/"*

docker run -d --name "$NAME" -v "$WORK/certs:/certs:ro" -e "GREENMAIL_OPTS=-Dgreenmail.setup.imaps -Dgreenmail.hostname=0.0.0.0 \
-Dgreenmail.users=$MAIL_USER:$MAIL_PASSWORD@example.org -Dgreenmail.tls.keystore.file=/certs/mail.p12 -Dgreenmail.tls.keystore.password=changeit" "$IMAGE" >/dev/null
ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$NAME")"
case "$ip" in 10.*|172.*|192.168.*) ;; *) echo "ERROR: the mail server has no private address: $ip" >&2; exit 2 ;; esac
echo "$ip $HOST $MARK" | sudo -n tee -a /etc/hosts >/dev/null
echo "mail server: $HOST -> $ip"

{
  printf 'From: Stadtwerke Beispielstadt <rechnung@example.org>\r\nTo: intake@example.org\r\nSubject: Stromrechnung Januar\r\nMessage-ID: <local-mail-1@example.org>\r\n'
  printf 'Date: Fri, 01 Jan 2027 08:00:00 +0100\r\nMIME-Version: 1.0\r\nContent-Type: multipart/related; boundary="b1"\r\n\r\n--b1\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nAnbei die Rechnung.\r\n'
  printf -- '--b1\r\nContent-Type: application/pdf; name="stromrechnung-januar.pdf"\r\nContent-Disposition: inline; filename="stromrechnung-januar.pdf"\r\nContent-ID: <invoice@example.org>\r\nContent-Transfer-Encoding: base64\r\n\r\n'
  printf '%%PDF-1.4\n%% synthetic mail attachment\n%%%%EOF\n' | base64 | tr '\n' '~' | sed 's/~/\r\n/g'
  # An embedded image (signature logo) next to the embedded invoice: only the invoice becomes a document.
  printf '\r\n--b1\r\nContent-Type: image/png; name="signatur-logo.png"\r\nContent-Disposition: inline; filename="signatur-logo.png"\r\nContent-ID: <logo@example.org>\r\nContent-Transfer-Encoding: base64\r\n\r\niVBORw0KGgo=\r\n'
  printf -- '--b1--\r\n'
} > "$WORK/message.eml"
delivered=""
for _ in $(seq 1 30); do
  if curl -fsS --max-time 5 --cacert "$WORK/certs/ca.pem" --user "$MAIL_USER:$MAIL_PASSWORD" -T "$WORK/message.eml" "imaps://$HOST/INBOX" 2>/dev/null; then delivered=1; break; fi
  sleep 1
done
[ -n "$delivered" ] || { echo "ERROR: the mail server did not become ready" >&2; docker logs "$NAME" 2>&1 | tail -20 >&2; exit 3; }
# curl stores an upload as already read; the hub only fetches unread mail.
curl -fsS --max-time 5 --cacert "$WORK/certs/ca.pem" --user "$MAIL_USER:$MAIL_PASSWORD" "imaps://$HOST/INBOX" -X 'STORE 1 -FLAGS (\Seen)' >/dev/null

# The CA file stands in for a publicly trusted certificate; no address, host or port setting is made.
unset DMS_ALLOW_INTERNAL_TARGETS WEBHOOK_ALLOW_INTERNAL_TARGETS DMS_MAIL_HOST_ALLOWLIST DMS_MAIL_PORT_ALLOWLIST
SECRET_KEY="$(openssl rand -hex 32)"
export SECRET_KEY DMS_MAIL_CA_PATH="$WORK/certs/ca.pem" DMS_OCR_ENABLED=false E2E_SPEC=e2e/local-mail.spec.ts
export E2E_MAIL_HOST="$HOST" E2E_MAIL_USER="$MAIL_USER" E2E_MAIL_PASSWORD="$MAIL_PASSWORD"
E2E_LOCAL_MAIL=allowed scripts/e2e-dms-ocr-failure.sh || { tail -40 "${TMPDIR:-/tmp}/labhub-e2e-local-mail-worker.log" >&2 || true; exit 1; }
E2E_LOCAL_MAIL=blocked DMS_ALLOW_INTERNAL_TARGETS=false WEBHOOK_ALLOW_INTERNAL_TARGETS=false scripts/e2e-dms-ocr-failure.sh
