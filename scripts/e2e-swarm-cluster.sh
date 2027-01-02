#!/usr/bin/env bash
# Acceptance in a throw-away swarm of two nodes, from nothing to operation: two docker-in-docker containers (manager and
# worker), then scripts/deploy-smoke.sh --mode 1 on the manager including the move of the database to the worker.
#
# Usage: scripts/e2e-swarm-cluster.sh IMAGE [move|pinned|defaults]     IMAGE (backend) and IMAGE-worker must exist locally
#   move    (default) as above
#   pinned  scripts/e2e-swarm-pinned.sh instead: fresh installation with S3 and the database pinned to the worker, restore
#   defaults  scripts/e2e-swarm-defaults.sh instead: installation, setting, update from an old version and rollback with the
#             default values of setup.sh
#   LH_CLUSTER_KEEP=1  keep the two containers afterwards
#   LH_SMOKE_PART      move mode only: one part of the smoke (scripts/deploy-smoke.sh); the move belongs to `db`
# Runs the committed state (git HEAD). Creates its own network and containers and removes only those.
set -euo pipefail
cd "$(dirname "$0")/.."
IMAGE="${1:?Aufruf: $0 IMAGE [move|pinned|defaults]}"
MODE="${2:-move}"
case "$MODE" in move|pinned|defaults) ;; *) echo "move, pinned or defaults" >&2; exit 64 ;; esac
ID="lhcluster$$"
MANAGER="$ID-manager" WORKER="$ID-worker"
W="$(mktemp -d)"
cleanup() {
  rm -rf "$W"
  [ "${LH_CLUSTER_KEEP:-0}" != 1 ] || { echo "bleibt stehen: $MANAGER $WORKER"; return; }
  docker rm -f -v "$MANAGER" "$WORKER" "$ID-s3" >/dev/null 2>&1 || true
  docker network rm "$ID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

say() { echo "[cluster] $*"; }
docker network create "$ID" >/dev/null
for n in "$MANAGER" "$WORKER"; do
  docker run -d --privileged --name "$n" --hostname "$n" --network "$ID" -e DOCKER_TLS_CERTDIR= docker:29-dind >/dev/null
done
for n in "$MANAGER" "$WORKER"; do
  for _ in $(seq 1 60); do docker exec "$n" docker info >/dev/null 2>&1 && break; sleep 1; done
  docker exec "$n" docker info >/dev/null
done
say "Swarm aus zwei Knoten"
docker exec "$MANAGER" docker swarm init --advertise-addr eth0 >/dev/null
docker exec "$WORKER" docker swarm join --token "$(docker exec "$MANAGER" docker swarm join-token -q worker)" "$MANAGER:2377" >/dev/null
# The worker is the machine the database moves to. It stays drained until then, so the smoke finds every task locally.
[ "$MODE" = pinned ] || docker exec "$MANAGER" docker node update --availability drain "$WORKER" >/dev/null
say "Images übertragen"
for i in postgres:17 postgres:18; do docker image inspect "$i" >/dev/null 2>&1 || docker pull -q "$i" >/dev/null; done
for n in "$MANAGER" "$WORKER"; do
  for i in "$IMAGE" "$IMAGE-worker" postgres:17 postgres:18; do
    docker save "$i" | docker exec -i "$n" docker load >/dev/null
  done
done
docker exec "$MANAGER" apk add --no-cache -q bash curl openssl git coreutils >/dev/null
git bundle create -q "$W/repo.bundle" HEAD
docker cp "$W/repo.bundle" "$MANAGER:/repo.bundle" >/dev/null
docker exec "$MANAGER" sh -c 'git clone -q /repo.bundle /repo'

repo=ghcr.io/magicalwig34653/lab-hub # the default of setup.sh; a local name, nothing is pushed
if [ "$MODE" != move ]; then
  for n in "$MANAGER" "$WORKER"; do
    docker exec "$n" docker tag "$IMAGE" "$repo:cluster"
    docker exec "$n" docker tag "$IMAGE-worker" "$repo:cluster-worker"
  done
fi
if [ "$MODE" = defaults ]; then
  docker exec -w /repo -e TAG=cluster "$MANAGER" scripts/e2e-swarm-defaults.sh
  exit
fi

if [ "$MODE" = pinned ]; then
  say "S3 server outside the swarm"
  eval "$(scripts/test-s3-server.sh start "$ID-s3" "${LH_CLUSTER_S3_PORT:-13977}")"
  docker network connect "$ID" "$ID-s3"
  s3_ip="$(docker inspect "$ID-s3" --format "{{(index .NetworkSettings.Networks \"$ID\").IPAddress}}")"
  docker exec -w /repo -e TAG=cluster -e DB_NODE="$WORKER" -e S3_ENDPOINT="http://$s3_ip:3900" -e S3_BUCKET="$LH_TEST_S3_BUCKET" \
    -e S3_REGION="$LH_TEST_S3_REGION" -e S3_ACCESS_KEY="$LH_TEST_S3_ACCESS_KEY" -e S3_SECRET_KEY="$LH_TEST_S3_SECRET_KEY" \
    "$MANAGER" scripts/e2e-swarm-pinned.sh
  exit
fi

say "deploy-smoke --mode 1 mit Umzug auf $WORKER"
docker exec -e LH_SMOKE_DB_NODE="$WORKER" -e LH_SMOKE_PART="${LH_SMOKE_PART:-}" -w /repo "$MANAGER" scripts/deploy-smoke.sh "$IMAGE" --mode 1
