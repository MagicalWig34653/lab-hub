#!/usr/bin/env bash
# Throwaway local SFTP server (OpenSSH in Alpine) for the backup upload tests; test data only, never part of the deploy stack.
# Usage: scripts/test-sftp-server.sh start|stop [name] [port]   — `start` prints the LH_TEST_SFTP_* variables.
# User `backup` with a throwaway password and a throwaway key; files land in /home/backup/upload inside the container.
set -euo pipefail
cmd="${1:?start|stop}"; name="${2:-labhub-test-sftp}"; port="${3:-13922}"
IMAGE="alpine:3.22"
docker rm -fv "$name" >/dev/null 2>&1 || true
[ "$cmd" = start ] || exit 0
password="throwaway-test-only"
dir="$(mktemp -d)"
ssh-keygen -q -t ed25519 -N '' -C labhub-test -f "$dir/key"
docker run -d --name "$name" -p "127.0.0.1:$port:22" -e PW="$password" -e PUB="$(cat "$dir/key.pub")" "$IMAGE" sh -c '
  apk add --no-cache -q openssh-server openssh-sftp-server >/dev/null && ssh-keygen -A >/dev/null &&
  adduser -D backup && echo "backup:$PW" | chpasswd 2>/dev/null &&
  mkdir -p /home/backup/.ssh /home/backup/upload && echo "$PUB" > /home/backup/.ssh/authorized_keys &&
  chown -R backup:backup /home/backup && chmod 700 /home/backup/.ssh &&
  exec /usr/sbin/sshd -D -e -o PasswordAuthentication=yes -o Subsystem="sftp internal-sftp"' >/dev/null
for _ in $(seq 90); do
  ssh-keyscan -T 2 -p "$port" 127.0.0.1 2>/dev/null | grep -q ssh- && break
  sleep 1
done
ssh-keyscan -T 2 -p "$port" 127.0.0.1 2>/dev/null | grep -q ssh- || { echo "SFTP test server did not start" >&2; docker logs "$name" >&2; exit 1; }
printf 'export LH_TEST_SFTP_HOST=127.0.0.1\nexport LH_TEST_SFTP_PORT=%s\nexport LH_TEST_SFTP_USER=backup\n' "$port"
# The key travels as a value: the tests may run in a container that does not see this host's temporary directory.
printf 'export LH_TEST_SFTP_PASSWORD=%s\nexport LH_TEST_SFTP_KEY_BASE64=%s\nexport LH_TEST_SFTP_PATH=upload\n' "$password" "$(base64 < "$dir/key" | tr -d '\n')"
rm -rf "$dir"
