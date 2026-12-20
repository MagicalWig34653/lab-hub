#!/usr/bin/env bash
# Throwaway local S3 server (Garage, pinned) for the S3 tests; test data only, never part of the deploy stack.
# Usage: scripts/test-s3-server.sh start|stop [name] [port]   — `start` prints the LH_TEST_S3_* variables.
set -euo pipefail
cmd="${1:?start|stop}"; name="${2:-labhub-test-s3}"; port="${3:-13900}"
IMAGE="dxflrs/garage@sha256:866bd13ed2038ba7e7190e840482bc27234c4afaf77be8cfa439ae088c1e4690" # v2.3.0
key="GK$(printf '0%.0s' {1..24})"
secret="$(printf '1%.0s' {1..64})" # fixed throwaway key of a server that only listens on 127.0.0.1
docker rm -fv "$name" >/dev/null 2>&1 || true
[ "$cmd" = start ] || exit 0
config="replication_factor = 1
metadata_dir = \"/tmp/meta\"
data_dir = \"/tmp/data\"
rpc_bind_addr = \"127.0.0.1:3901\"
rpc_secret = \"$(printf '2%.0s' {1..64})\"
[s3_api]
s3_region = \"garage\"
api_bind_addr = \"[::]:3900\""
docker create --name "$name" -p "127.0.0.1:$port:3900" -e GARAGE_DEFAULT_ACCESS_KEY="$key" \
  -e GARAGE_DEFAULT_SECRET_KEY="$secret" -e GARAGE_DEFAULT_BUCKET=labhub-test \
  "$IMAGE" /garage -c /garage.toml server --single-node --default-bucket >/dev/null
tmp="$(mktemp -d)"; printf '%s\n' "$config" > "$tmp/garage.toml"
docker cp "$tmp/garage.toml" "$name:/garage.toml" >/dev/null; rm -rf "$tmp"
docker start "$name" >/dev/null
for _ in $(seq 60); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/" || true)"
  [ "$code" = 403 ] && break
  sleep 1
done
[ "$code" = 403 ] || { echo "S3 test server did not start" >&2; docker logs "$name" >&2; exit 1; }
printf 'export LH_TEST_S3_ENDPOINT=http://127.0.0.1:%s\nexport LH_TEST_S3_REGION=garage\nexport LH_TEST_S3_BUCKET=labhub-test\n' "$port"
printf 'export LH_TEST_S3_ACCESS_KEY=%s\nexport LH_TEST_S3_SECRET_KEY=%s\n' "$key" "$secret"
