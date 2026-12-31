#!/usr/bin/env bash
# Card 244456DD: in a running Swarm stack with its backup service, (1) every service with a read-only root has a tmpfs on
# /tmp and (2) the backup copy arrives on a real SFTP server. Runs on the manager of a throw-away swarm
# (scripts/e2e-swarm-defaults.sh); test data only. It points the backup target at its own SFTP server and leaves it "none".
# Needs: docker, bash, apk (installs py3-cryptography to seal the password like the app does).
# Usage: scripts/swarm-backup-copy-check.sh [STACK]
set -euo pipefail
STACK="${1:-labhub}"
SERVER=lh-sftp-check PORT="${LH_SFTP_CHECK_PORT:-2222}" PASSWORD=throwaway-test-only
say() { printf '[backup-copy] %s\n' "$*"; }
die() { say "FAIL $*" >&2; exit 1; }
container() { docker ps -q --filter "label=com.docker.swarm.service.name=${STACK}_$1" | sed -n 1p; }
sql() { docker exec "$(container db)" psql -U labhub -d labhub -XAtq -v ON_ERROR_STOP=1 -c "$1"; }

bad=""
for s in $(docker stack services "$STACK" --format '{{.Name}}'); do
  spec="$(docker service inspect "$s" --format '{{.Spec.TaskTemplate.ContainerSpec.ReadOnly}} {{range .Spec.TaskTemplate.ContainerSpec.Mounts}}{{.Type}}:{{.Target}} {{end}}')"
  [ "${spec%% *}" = true ] || continue
  case " $spec " in *" tmpfs:/tmp "*) say "ok   $s: read-only root, tmpfs on /tmp" ;; *) bad="$bad $s" ;; esac
done
[ -z "$bad" ] || say "FAIL read-only root without a tmpfs on /tmp:$bad" >&2

cleanup() {
  docker rm -f -v "$SERVER" >/dev/null 2>&1 || true
  sql "UPDATE backup_settings SET target = 'none', config = '{}', secret = NULL, host_key = NULL, revision = revision + 1" >/dev/null 2>&1 || true
}
trap cleanup EXIT
docker rm -f -v "$SERVER" >/dev/null 2>&1 || true
docker run -d --name "$SERVER" -p "$PORT:22" -e PW="$PASSWORD" alpine:3.22 sh -c '
  apk add --no-cache -q openssh-server openssh-sftp-server >/dev/null && ssh-keygen -A >/dev/null &&
  adduser -D backup && echo "backup:$PW" | chpasswd 2>/dev/null && mkdir -p /home/backup/upload && chown -R backup:backup /home/backup &&
  exec /usr/sbin/sshd -D -e -o PasswordAuthentication=yes -o Subsystem="sftp internal-sftp"' >/dev/null
for _ in $(seq 90); do docker logs "$SERVER" 2>&1 | grep "Server listening" >/dev/null && break; sleep 1; done
docker logs "$SERVER" 2>&1 | grep "Server listening" >/dev/null || die "SFTP server did not start"

name=""
for _ in $(seq 120); do name="$(sql 'SELECT latest_name FROM backup_status' 2>/dev/null || true)"; [ -z "$name" ] || break; sleep 2; done
[ -n "$name" ] || die "the backup service has written no backup"

apk add --no-cache -q python3 py3-cryptography >/dev/null
# SecretBox of the backend: HKDF-SHA256 of SECRET_KEY, AES-GCM, "v1:" + base64(nonce | ciphertext | tag).
sealed="$(docker exec "$(container backup-upload)" cat /run/secrets/secret_key | PASSWORD="$PASSWORD" python3 -I -c '
import base64, os, sys
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
phrase = sys.stdin.read().rstrip("\r\n").encode()
key = HKDF(algorithm=hashes.SHA256(), length=32, salt=b"labhub-secret-box", info=b"backup-target v1").derive(phrase)
nonce = os.urandom(12)
print("v1:" + base64.b64encode(nonce + AESGCM(key).encrypt(nonce, os.environ["PASSWORD"].encode(), b"backup-target")).decode())
')"
host="$(docker info --format '{{.Swarm.NodeAddr}}')"
sql "UPDATE backup_settings SET target = 'sftp', config = '{\"sftp\":{\"host\":\"$host\",\"port\":$PORT,\"user\":\"backup\",\"path\":\"upload\",\"auth\":\"password\"}}',
  secret = '$sealed', host_key = NULL, revision = revision + 1; UPDATE backup_status SET upload_failed_at = NULL, upload_failure = NULL" >/dev/null

state=""
for _ in $(seq 90); do
  state="$(sql "SELECT CASE WHEN upload_failure IS NOT NULL THEN 'failed ' || upload_failure
    WHEN upload_name = latest_name AND upload_revision = (SELECT revision FROM backup_settings) THEN 'copied ' || upload_name ELSE '' END FROM backup_status")"
  [ -z "$state" ] || break
  sleep 2
done
case "$state" in
  "copied "*) ;;
  *) docker service logs --raw --tail 8 "${STACK}_backup-upload" 2>&1 | sed 's/^/     /' >&2; die "copy to SFTP: ${state:-no result}" ;;
esac
files="$(docker exec "$SERVER" ls "/home/backup/upload/${state#copied }")"
for f in db.dump manifest.hash manifest.sha256; do grep -x "$f" <<< "$files" >/dev/null || die "$f is missing on the SFTP server"; done
say "ok   copy to SFTP: ${state#copied } arrived ($(tr '\n' ' ' <<< "$files"))"
[ -z "$bad" ] || exit 1
