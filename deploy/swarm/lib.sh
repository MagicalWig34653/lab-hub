#!/usr/bin/env bash
# Shared helpers for deploy/swarm/update.sh and deploy/swarm/setup.sh. Source this file, do not execute it.
# Expects the caller to define: SCRIPT_DIR, say (log line) and die (log error and exit).
# Abweichung von Todolino: lab-hub veröffentlicht die Tags :<7 Zeichen sha> und :latest (statt sha-<commit> und edge),
# der Worker liegt unter demselben Tag mit Endung -worker; das Image-Repository kann in der Env-Datei stehen (LABHUB_IMAGE_REPO).
# Weil es den Worker als zweiten Dienst gibt, setzt restore_services nach einem gescheiterten Update alle Dienste zurück.

# Default image repository from stack.yaml: ghcr.io/magicalwig34653/lab-hub.
stack_image_base() {
  sed -n 's/^ *image: *\${LABHUB_IMAGE_REPO:-\([^}]*\)}.*/\1/p' "$SCRIPT_DIR/stack.yaml" | sed -n 1p # nicht head: SIGPIPE beendet unter pipefail den Aufrufer
}

ACCEPT='application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json'

registry_token() {
  curl -fsS "https://ghcr.io/token?service=ghcr.io&scope=repository:${REPO}:pull" | sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
}
# Digest of a tag (empty when the tag does not exist).
digest_of() {
  curl -fsSI -H "Authorization: Bearer $TOKEN" -H "Accept: $ACCEPT" "https://ghcr.io/v2/${REPO}/manifests/$1" 2>/dev/null \
    | tr -d '\r' | awk 'tolower($1)=="docker-content-digest:" {print $2}'
}
# Config JSON of the image of a tag (with its labels; for a multi-arch index the first amd64/arm64 image); fails when it cannot be read.
image_config_of() {
  local index manifest config
  index="$(curl -fsS -H "Authorization: Bearer $TOKEN" -H "Accept: $ACCEPT" "https://ghcr.io/v2/${REPO}/manifests/$1")" || return 1
  manifest="$(printf '%s' "$index" | tr -d '\n ' | grep -o '"digest":"sha256:[0-9a-f]*","size":[0-9]*,"platform":{"architecture":"\(amd64\|arm64\)"' | head -1 | grep -o 'sha256:[0-9a-f]*' || true)"
  if [ -n "$manifest" ]; then
    index="$(curl -fsS -H "Authorization: Bearer $TOKEN" -H "Accept: $ACCEPT" "https://ghcr.io/v2/${REPO}/manifests/${manifest}")" || return 1
  fi
  config="$(printf '%s' "$index" | tr -d '\n ' | grep -o '"config":{[^}]*}' | grep -o 'sha256:[0-9a-f]*' | head -1 || true)"
  [ -n "$config" ] || return 1
  curl -fsSL -H "Authorization: Bearer $TOKEN" "https://ghcr.io/v2/${REPO}/blobs/${config}"
}
# Commit in an image config (label org.opencontainers.image.revision); empty when there is none.
revision_in_config() {
  printf '%s' "$1" | grep -o '"org.opencontainers.image.revision":"[0-9a-f]*"' | head -1 | sed 's/.*:"\([0-9a-f]*\)"/\1/' || true
}
# Commit the image of a tag was built from; empty when it cannot be read.
revision_of() {
  local config
  config="$(image_config_of "$1")" || return 1
  revision_in_config "$config"
}

# Sets TAG to the newest commit tag (the one whose digest equals FOLLOW_TAG, default latest): sha-<7>, for images published
# before the F1 tag scheme (card 71E3020A) the bare <7>.
# Needs IMAGE_BASE/REPO and curl; prints progress through say.
find_newest_sha_tag() {
  local FOLLOW_TAG="${FOLLOW_TAG:-latest}" candidate
  TAG=""
  say "Registry: ghcr.io, repository ${REPO}"
  TOKEN="$(registry_token)"; [ -n "$TOKEN" ] || die "could not get a registry token (is the package public?)"
  FOLLOW_DIGEST="$(digest_of "$FOLLOW_TAG")"; [ -n "$FOLLOW_DIGEST" ] || die "tag '${FOLLOW_TAG}' not found on ghcr.io"
  say "${FOLLOW_TAG} = ${FOLLOW_DIGEST}"
  REVISION="$(revision_of "$FOLLOW_TAG" || true)"
  if [ -n "$REVISION" ]; then
    for candidate in "sha-${REVISION:0:7}" "${REVISION:0:7}"; do
      if [ "$(digest_of "$candidate")" = "$FOLLOW_DIGEST" ]; then TAG="$candidate"; say "${FOLLOW_TAG} was built from commit ${REVISION:0:7} -> ${candidate} (verified)"; break; fi
    done
  fi
  if [ -z "$TAG" ]; then
    say "Label lookup did not give a verified tag, comparing all commit tags (slow with many images) ..."
    TAGS="$(curl -fsS -H "Authorization: Bearer $TOKEN" "https://ghcr.io/v2/${REPO}/tags/list?n=1000" | grep -oE '"(sha-)?[0-9a-f]{7}"' | tr -d '"' || true)"
    [ -n "$TAGS" ] || die "no commit tags found"
    for candidate in $TAGS; do
      if [ "$(digest_of "$candidate")" = "$FOLLOW_DIGEST" ]; then TAG="$candidate"; say "  ${candidate} matches ${FOLLOW_TAG}"; break; fi
    done
  fi
  [ -n "$TAG" ] || die "kein Commit-Tag passt zu ${FOLLOW_TAG} (${FOLLOW_DIGEST}). Zuerst neue Skripte holen (git pull --ff-only) und erneut starten; sonst --tag angeben."
}

# Tag of the image a service runs now (digest and repository cut off); empty when the service does not exist.
running_backend_tag() {
  local image
  image="$(docker service inspect --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}' "$1" 2>/dev/null)" || return 0
  image="${image%%@*}"
  case "$image" in *:*) printf '%s' "${image##*:}" ;; esac
}

# Waits until the rolling update of a service finished (all replicas running); dies on rollback or timeout.
wait_for_rollout() {
  local BACKEND="$1" limit="${2:-600}" waited=0 last="" ustate replicas now
  while :; do
    ustate="$(docker service inspect "$BACKEND" --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}' 2>/dev/null || true)"
    replicas="$(docker service ls --filter "name=${BACKEND}" --format '{{.Name}} {{.Replicas}}' | awk -v n="$BACKEND" '$1 == n {print $2}')"
    now="update=${ustate:-none} replicas=${replicas}"
    if [ "$now" != "$last" ]; then say "$now"; last="$now"; fi
    case "$ustate" in
      completed|"") case "$replicas" in */*) [ "${replicas%%/*}" = "${replicas##*/}" ] && [ "${replicas%%/*}" != 0 ] && { say "Rollout completed."; break; } ;; esac ;;
      paused|rollback_started|rollback_completed|rollback_paused)
        docker service inspect "$BACKEND" --format '{{.UpdateStatus.Message}}' >&2 || true
        docker service ps "$BACKEND" --no-trunc --format '{{.Name}} {{.CurrentState}} {{.Error}}' | head -n 6 >&2 || true
        die "rollout of ${BACKEND} did not succeed (${ustate})" ;;
    esac
    [ "$waited" -lt "$limit" ] || die "rollout did not finish within ${limit}s (see: docker service ps ${BACKEND})"
    sleep 3; waited=$((waited + 3))
  done
}

# Waits for the optional backend-pinned service, but only when it is meant to run (desired replicas above 0).
wait_for_pinned_rollout() {
  local pinned="$1" limit="${2:-600}" desired
  desired="$(docker service inspect "$pinned" --format '{{.Spec.Mode.Replicated.Replicas}}' 2>/dev/null || echo 0)"
  if [ "${desired:-0}" -gt 0 ]; then say "Pinned service ${pinned} (${desired} replicas)"; wait_for_rollout "$pinned" "$limit"; fi
}

# ---- Gescheitertes Update: Stand von vorher ----
# Die Dienste, die bei einem Update ein neues Image bekommen.
APP_SERVICES="backend backend-pinned worker"
declare -A OLD_IMAGE OLD_TEMPLATE
service_image() { docker service inspect --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}' "$1" 2>/dev/null || true; }
service_template() { docker service inspect --format '{{json .Spec.TaskTemplate}}' "$1" 2>/dev/null || true; }
service_update_state() { docker service inspect "$1" --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}' 2>/dev/null || true; }

# Vor dem Deploy: je Dienst von STACK Image und Aufgaben-Vorlage merken.
remember_services() {
  local s
  for s in $APP_SERVICES; do OLD_IMAGE[$s]="$(service_image "$1_$s")"; OLD_TEMPLATE[$s]="$(service_template "$1_$s")"; done
}

# Wartet, bis ein laufendes Rollback fertig ist (höchstens 5 Minuten).
wait_for_rollback() {
  local waited=0
  while [ "$(service_update_state "$1")" = rollback_started ] && [ "$waited" -lt 300 ]; do sleep 3; waited=$((waited + 3)); done
}

# Wartet bis zu 2 Minuten, bis alle Replikate eines Dienstes laufen.
replicas_up() {
  local r waited=0
  while :; do
    r="$(docker service ls --filter "name=$1" --format '{{.Name}} {{.Replicas}}' | awk -v n="$1" '$1 == n {print $2}')"
    case "$r" in */*) [ "${r%%/*}" != "${r##*/}" ] || return 0 ;; esac
    [ "$waited" -lt 120 ] || return 1
    sleep 3; waited=$((waited + 3))
  done
}

# restore_services STACK: bringt jeden gemerkten Dienst auf den Stand von vorher. Swarm rollt nur den Dienst zurück,
# der selbst gescheitert ist; die anderen liefen sonst mit dem neuen Image weiter. Setzt FAILED_SERVICE.
# Rückgabe 1, wenn ein Dienst nicht zurückkam (mit dem Befehl zum Nachholen).
restore_services() {
  local s name state image verb rc=0
  FAILED_SERVICE=""
  for s in $APP_SERVICES; do
    name="$1_$s"
    [ -n "${OLD_IMAGE[$s]:-}" ] || continue
    wait_for_rollback "$name"
    state="$(service_update_state "$name")"
    verb="läuft wieder mit"
    if [ "$state" != rollback_completed ] && [ "$(service_template "$name")" = "${OLD_TEMPLATE[$s]}" ]; then verb="läuft unverändert mit"; fi
    case "$state" in
      rollback_completed) FAILED_SERVICE="${FAILED_SERVICE:-$name}" ;; # schon zurück; ein zweites Rollback holte das Neue wieder
      *)
        case "$state" in paused|rollback_paused) FAILED_SERVICE="${FAILED_SERVICE:-$name}" ;; esac
        if [ "$(service_template "$name")" != "${OLD_TEMPLATE[$s]}" ]; then
          docker service rollback --detach "$name" >/dev/null || true
          wait_for_rollback "$name"
        fi ;;
    esac
    if [ "$(service_image "$name")" != "${OLD_IMAGE[$s]}" ]; then
      docker service update --detach --image "${OLD_IMAGE[$s]}" "$name" >/dev/null || true
    fi
    image="$(service_image "$name")"
    if [ "$image" = "${OLD_IMAGE[$s]}" ] && replicas_up "$name"; then
      say "${name} ${verb} ${image%%@*}"
    else
      say "${name} ist NICHT zurück. Von Hand: docker service update --image ${OLD_IMAGE[$s]%%@*} ${name}"
      rc=1
    fi
  done
  FAILED_SERVICE="${FAILED_SERVICE:-$1_backend}"
  return $rc
}

# With OBJECT_STORE=s3 a ready backend can still be unable to store anything: ask a replica on this node (secrets.sh: storage_check).
check_object_store() { # STACK
  local cid
  cid="$(docker ps -q --filter "label=com.docker.swarm.service.name=$1_backend" | sed -n 1p)"
  [ -n "$cid" ] || { say "Hinweis: Kein Backend auf diesem Knoten, der Speicher wurde nicht geprüft."; return 0; }
  storage_check docker exec "$cid" docker-entrypoint.sh
}

# ---- Bereitschaft ----
# check_ready PUBLIC_URL PORT STACK: öffentliche Adresse, sonst der Port auf diesem Knoten, sonst ein Replikat von innen.
# lab-hubs /ready antwortet ohne Text, darum zählt der Statuscode. Rückgabe 1: nirgends bereit.
check_ready() {
  local url="${1%/}" base tries n code cid
  for base in "$url" "http://127.0.0.1:$2"; do
    [ -n "$base" ] || continue
    tries=6; [ "$base" != "$url" ] || tries=3
    for ((n = 1; n <= tries; n++)); do
      code="$(curl -sS -m 5 -o /dev/null -w '%{http_code}' "$base/ready" 2>/dev/null)" || code=000
      [ "$code" != 200 ] || break
      [ "$n" = "$tries" ] || sleep "${LH_READY_PAUSE:-5}"
    done
    if [ "$code" = 200 ]; then
      say "GET $base/ready -> 200 (bereit)"
      [ "$base" = "$url" ] || say "WARNUNG: über ${url:-die öffentliche Adresse} nicht erreichbar, nur über den Port dieses Knotens: DNS, TLS und Reverse Proxy prüfen."
      return 0
    fi
    if [ "$code" = 000 ]; then say "GET $base/ready -> keine Antwort"; else say "GET $base/ready -> $code (nicht bereit)"; fi
  done
  cid="$(docker ps -q --filter "label=com.docker.swarm.service.name=$3_backend" | sed -n 1p)"
  if [ -n "$cid" ] && docker exec "$cid" /bin/bash /healthcheck.sh >/dev/null 2>&1; then
    say "WARNUNG: nur von innen geprüft (Replikat $cid ist bereit); Domain und Port von außen selbst prüfen."
    return 0
  fi
  return 1
}
