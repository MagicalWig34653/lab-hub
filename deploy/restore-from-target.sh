#!/usr/bin/env bash
# Fetches a backup out of the repository at the target into a folder, without a running LAB hub. The folder then goes to
# deploy/restore.sh (or deploy/swarm/restore.sh). Needs the password of the repository; without it the copies are worthless.
#
#   deploy/restore-from-target.sh --repository REPO --password-file FILE --out DIR [--snapshot ID] [--ssh-key FILE] [--ssh-port N] [--list]
#
#   REPO  sftp:user@host:folder/lab-hub-repository   or   s3:https://endpoint/bucket/prefix/lab-hub-repository
#         (the folder set in the app, then lab-hub-repository)
#   S3:   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_DEFAULT_REGION in the environment
#   SFTP: --ssh-key FILE, or the password in SFTP_PASSWORD; the server key is accepted at the first connection
#   --list shows the snapshots. Without --snapshot the newest one is fetched.
# Without `restic` on this machine it runs the one of the LAB hub image (LABHUB_IMAGE, needs docker; not for SFTP).
set -euo pipefail
die() { echo "FEHLER: $*" >&2; exit 1; }
repo="" password_file="" out="" snapshot=latest key="" port=22 list=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repository) repo="${2:?}"; shift 2 ;;
    --password-file) password_file="${2:?}"; shift 2 ;;
    --out) out="${2:?}"; shift 2 ;;
    --snapshot) snapshot="${2:?}"; shift 2 ;;
    --ssh-key) key="${2:?}"; shift 2 ;;
    --ssh-port) port="${2:?}"; shift 2 ;;
    --list) list=1; shift ;;
    *) die "unbekannte Angabe: $1" ;;
  esac
done
[ -n "$repo" ] || die "--repository fehlt"
[ -s "$password_file" ] || die "--password-file fehlt oder ist leer"
[ "$list" = 1 ] || [ -n "$out" ] || die "--out fehlt"
[ "$list" = 1 ] || [ ! -e "$out" ] || [ -z "$(ls -A "$out")" ] || die "Zielverzeichnis ist nicht leer: $out"

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
password_file="$(cd "$(dirname "$password_file")" && pwd)/$(basename "$password_file")"
options=()
if [[ "$repo" == sftp:* ]]; then
  command -v restic > /dev/null || die "für SFTP bitte restic installieren"
  rest="${repo#sftp:}"; login="${rest%%:*}"
  [[ "$login" == *@* ]] || die "SFTP-Angabe: sftp:benutzer@server:ordner"
  ssh_command="ssh -p $port -l ${login%@*} -o StrictHostKeyChecking=accept-new"
  if [ -n "$key" ]; then
    ssh_command="$ssh_command -i $(cd "$(dirname "$key")" && pwd)/$(basename "$key") -o IdentitiesOnly=yes"
  elif [ -n "${SFTP_PASSWORD:-}" ]; then
    # shellcheck disable=SC2016 # expanded when ssh asks for the password
    printf '#!/bin/sh\nprintf "%%s\\n" "$SFTP_PASSWORD"\n' > "$work/askpass"; chmod 700 "$work/askpass"
    export SSH_ASKPASS="$work/askpass" SSH_ASKPASS_REQUIRE=force SFTP_PASSWORD
  fi
  options=(-o "sftp.command=$ssh_command -s -- ${login#*@} sftp")
fi

run_restic() { # restore target folder on this machine, or empty
  if command -v restic > /dev/null; then
    RESTIC_PASSWORD_FILE="$password_file" restic --no-cache -r "$repo" ${options[@]+"${options[@]}"} "$@"
  else
    local mount=()
    [ -z "${FETCH:-}" ] || mount=(-v "$FETCH:$FETCH")
    docker run --rm --network host --user "$(id -u):$(id -g)" -e HOME=/tmp -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION \
      -e RESTIC_PASSWORD_FILE=/run/password -v "$password_file:/run/password:ro" ${mount[@]+"${mount[@]}"} \
      --entrypoint restic "${LABHUB_IMAGE:-ghcr.io/magicalwig34653/lab-hub:latest}" --no-cache -r "$repo" "$@"
  fi
}

if [ "$list" = 1 ]; then run_restic snapshots; exit 0; fi
mkdir -p "$out"; chmod 700 "$out"; out="$(cd "$out" && pwd)"
FETCH="$out/.fetch"; mkdir -p "$FETCH"
run_restic restore "$snapshot" --target "$FETCH"
dump="$(find "$FETCH" -type f -name db.dump | head -n 1)"
[ -n "$dump" ] || die "in diesem Stand ist keine Sicherung"
found="$(dirname "$dump")"
find "$found" -mindepth 1 -maxdepth 1 -exec mv {} "$out/" \;
rm -rf "$FETCH"
echo "Sicherung vom Ziel geholt: $out"
echo "Weiter mit: deploy/restore.sh $out  (Swarm: deploy/swarm/restore.sh $out)"
