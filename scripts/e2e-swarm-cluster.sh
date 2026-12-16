#!/usr/bin/env bash
# Acceptance in a throw-away swarm of two nodes, from nothing to operation: two docker-in-docker containers (manager and
# worker), then scripts/deploy-smoke.sh --mode 1 on the manager including the move of the database to the worker.
#
# Usage: scripts/e2e-swarm-cluster.sh IMAGE          IMAGE (backend) and IMAGE-worker must exist locally
#   LH_CLUSTER_KEEP=1  keep the two containers afterwards
# Runs the committed state (git HEAD). Creates its own network and containers and removes only those.
set -euo pipefail
cd "$(dirname "$0")/.."
IMAGE="${1:?Aufruf: $0 IMAGE}"
ID="lhcluster$$"
MANAGER="$ID-manager" WORKER="$ID-worker"
W="$(mktemp -d)"
cleanup() {
  rm -rf "$W"
  [ "${LH_CLUSTER_KEEP:-0}" != 1 ] || { echo "bleibt stehen: $MANAGER $WORKER"; return; }
  docker rm -f -v "$MANAGER" "$WORKER" >/dev/null 2>&1 || true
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
docker exec "$MANAGER" docker node update --availability drain "$WORKER" >/dev/null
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

say "deploy-smoke --mode 1 mit Umzug auf $WORKER"
docker exec -e LH_SMOKE_DB_NODE="$WORKER" -w /repo "$MANAGER" scripts/deploy-smoke.sh "$IMAGE" --mode 1
