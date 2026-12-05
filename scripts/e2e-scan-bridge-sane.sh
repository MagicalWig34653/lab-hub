#!/usr/bin/env bash
# WP-BR2 (AK-BR2-2, AK-BR2-3): E2E Hub + Bridge-Container + SANE. Echte Prozesse, keine Mocks auf Hub- oder Bridge-Seite:
#   - Postgres 17 als eigener Wegwerf-Container (tmpfs, Zufallsport), Hub als `App serve` auf dem Host
#   - Bridge-Image (bridge/Dockerfile) mit read-only Root, tmpfs /tmp, Volume für die Zwischenablage, nur ausgehende Verbindung zum Hub
#   - SANE-Backend `test` (virtuelles Gerät) und sane-airscan mit festem Eintrag auf die eSCL-Attrappe (Stufe escl-fake), Suche aus
#   Der Nutzer wird per curl gespielt (Sitzung): Auftrag anlegen, nächste Seite, fertig. Prüfung: mehrseitiger Scan wird genau ein Dokument.
# Voraussetzungen: docker, curl, jq; Hub-Binary (E2E_APP_BIN, Standard $LH_SCRATCH/debug/App); Images (bauen nicht hier):
#   docker build -t labhub-bridge:e2e bridge && docker build --target escl-fake -t labhub-bridge-escl:e2e bridge
# E2E_PWA=1 (WP-BR3): statt der Prüfungen ab Abschnitt 6 bedient Playwright die PWA (pwa/e2e/scan.spec.ts, Vite-Server mit Proxy auf den Hub);
# zusätzlich nötig: `npm ci` in pwa/ und Chromium; Bilder nach E2E_SCREENSHOT_DIR.
# Aufruf: scripts/e2e-scan-bridge-sane.sh   Nur synthetische Daten; Container, Netz und Volume werden am Ende entfernt.
set -euo pipefail
cd "$(dirname "$0")/.."

SCRATCH="${LH_SCRATCH:-${TMPDIR:-/tmp}/labhub-build}"
APP="${E2E_APP_BIN:-$SCRATCH/debug/App}"
BRIDGE_IMAGE="${E2E_BRIDGE_IMAGE:-labhub-bridge:e2e}"
ESCL_IMAGE="${E2E_ESCL_IMAGE:-labhub-bridge-escl:e2e}"
PORT="${E2E_BACKEND_PORT:-8096}"
RUN="labhub-br2-$$"
PWA_PORT="${E2E_PORT:-5173}"
PUBLIC_URL="http://localhost:$PORT"
[ -z "${E2E_PWA:-}" ] || PUBLIC_URL="http://localhost:$PWA_PORT"   # die PWA spricht den Hub über den Origin des Vite-Servers an
DB_PASSWORD="$(openssl rand -hex 16)"   # nur für diesen Wegwerf-Container
SESSION="$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')"
# Linux: der Container erreicht den Host über die Bridge-Schnittstelle (Hub lauscht auf allen); macOS/colima: über die Host-Weiterleitung auf 127.0.0.1
BIND=127.0.0.1
[ "$(uname -s)" = Linux ] && BIND=0.0.0.0

[ -x "$APP" ] || { echo "FEHLER: Hub-Binary fehlt: $APP" >&2; exit 2; }
for tool in docker curl jq; do command -v "$tool" > /dev/null || { echo "FEHLER: $tool fehlt" >&2; exit 2; }; done
for image in "$BRIDGE_IMAGE" "$ESCL_IMAGE"; do docker image inspect "$image" > /dev/null 2>&1 || { echo "FEHLER: Image $image fehlt (siehe Kopf)" >&2; exit 2; }; done

workdir="$(mktemp -d "${TMPDIR:-/tmp}/labhub-e2e-br2.XXXXXX")"
hub_pid=""
cleanup() {
  status=$?
  if [ "$status" != 0 ]; then
    echo "--- Bridge-Log ---" >&2; docker logs "$RUN-bridge" 2>&1 | tail -40 >&2 || true
    echo "--- Hub-Log ---" >&2; tail -20 "$workdir/serve.log" >&2 2>/dev/null || true
  fi
  [ -z "$hub_pid" ] || kill "$hub_pid" 2> /dev/null || true
  docker rm -f "$RUN-bridge" "$RUN-escl" "$RUN-db" "$RUN-cfg-helper" > /dev/null 2>&1 || true
  docker volume rm "$RUN-spool" "$RUN-cfg" > /dev/null 2>&1 || true
  docker network rm "$RUN" > /dev/null 2>&1 || true
  rm -rf "$workdir"
}
trap cleanup EXIT

# 1. Postgres
docker run -d --name "$RUN-db" --tmpfs /var/lib/postgresql/data -e POSTGRES_USER=labhub -e POSTGRES_DB=labhub -e POSTGRES_PASSWORD="$DB_PASSWORD" \
  -p 127.0.0.1::5432 postgres:17 > /dev/null
for _ in $(seq 1 60); do docker exec "$RUN-db" pg_isready -U labhub -d labhub -h 127.0.0.1 > /dev/null 2>&1 && break; sleep 1; done
DB_PORT="$(docker port "$RUN-db" 5432/tcp | head -1 | sed 's/.*://')"
psql_db() { docker exec -i "$RUN-db" psql -U labhub -d labhub -Atq -v ON_ERROR_STOP=1; }

# 2. Hub
DB_HOST=127.0.0.1 DB_PORT="$DB_PORT" DB_NAME=labhub DB_USER=labhub DB_PASSWORD="$DB_PASSWORD" DB_TLS=disable AUTO_MIGRATE=true \
  PUBLIC_URL="$PUBLIC_URL" WEBAUTHN_RP_ID=localhost DMS_OCR_ENABLED=false \
  "$APP" serve --hostname "$BIND" --port "$PORT" > "$workdir/serve.log" 2>&1 &
hub_pid=$!
for _ in $(seq 1 120); do
  curl -fsS "http://127.0.0.1:$PORT/ready" > /dev/null 2>&1 && break
  kill -0 "$hub_pid" 2> /dev/null || { echo "FEHLER: Hub beendet" >&2; exit 3; }
  sleep 1
done
curl -fsS "http://127.0.0.1:$PORT/ready" > /dev/null || { echo "FEHLER: Hub nicht bereit" >&2; exit 3; }

A="http://127.0.0.1:$PORT/api/v1"
fail=0
request() { # Token Methode Pfad [Body]: setzt $status und $body
  local token="$1" method="$2" path="$3" data="${4:-}" args=()
  [ -n "$data" ] && args=(-H 'Content-Type: application/json' --data "$data")
  status="$(curl -sS -o "$workdir/body" -w '%{http_code}' -X "$method" "$A$path" -H "Authorization: Bearer $token" ${args[@]+"${args[@]}"})"
  body="$(cat "$workdir/body")"
}
expect() { if [ "$status" = "$2" ]; then echo "ok   $1 ($status)"; else echo "FEHL $1: Status $status, erwartet $2: $body" >&2; fail=1; fi; }
check() { # Beschreibung Ist Soll
  if [ "$2" = "$3" ]; then echo "ok   $1 ($3)"; else echo "FEHL $1: '$2', erwartet '$3'" >&2; fail=1; fi
}

lc() { tr '[:upper:]' '[:lower:]'; }
USER_ID="$(uuidgen | lc)"; TENANT="$(uuidgen | lc)"
SESSION_HASH="$(printf '%s' "$SESSION" | (sha256sum 2> /dev/null || shasum -a 256) | cut -d' ' -f1)"
psql_db << SQL
INSERT INTO users (id, handle, display_name) VALUES ('$USER_ID', 'e2e', 'E2E Synthetic');
INSERT INTO tenants (id, name) VALUES ('$TENANT', 'E2E Mandant');
INSERT INTO memberships (tenant_id, user_id, role) VALUES ('$TENANT', '$USER_ID', 'owner');
INSERT INTO sessions (user_id, token_hash, kind, expires_at) VALUES ('$USER_ID', '$SESSION_HASH', 'normal', now() + interval '1 day');
SQL
SCAN="/tenants/$TENANT/dms/scan"
# Zweiter Nutzer nur mit Leserecht (ohne dms.scan.use) für die Seite "ohne Rechte"
VIEWER_ID="$(uuidgen | lc)"; VIEWER_SESSION="$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')"
VIEWER_HASH="$(printf '%s' "$VIEWER_SESSION" | (sha256sum 2> /dev/null || shasum -a 256) | cut -d' ' -f1)"
psql_db << SQL
INSERT INTO users (id, handle, display_name) VALUES ('$VIEWER_ID', 'e2e-lesen', 'E2E Synthetic Reader');
INSERT INTO memberships (tenant_id, user_id, role) VALUES ('$TENANT', '$VIEWER_ID', 'tax_advisor');
INSERT INTO sessions (user_id, token_hash, kind, expires_at) VALUES ('$VIEWER_ID', '$VIEWER_HASH', 'normal', now() + interval '1 day');
SQL
request "$SESSION" PUT "/tenants/$TENANT/modules/dms" '{"enabled":true}'; expect "DMS einschalten" 200
request "$SESSION" POST /auth/api-tokens "{\"name\":\"E2E Bridge\",\"scopes\":[\"dms.scan.bridge\",\"dms.upload\"],\"tenant_id\":\"$TENANT\"}"; expect "Bridge-Token anlegen" 201
printf '%s' "$body" | jq -r .token > "$workdir/hub-token"
chmod 0644 "$workdir/hub-token"   # Container läuft als UID 10001; Datei liegt nur im Wegwerf-Verzeichnis

# 3. eSCL-Attrappe und SANE-Konfiguration: Backend test (virtuell) und sane-airscan mit festem Eintrag, Suche aus
docker network create "$RUN" > /dev/null
docker run -d --name "$RUN-escl" --network "$RUN" --read-only "$ESCL_IMAGE" --port 8090 > /dev/null
mkdir -p "$workdir/sane"
printf 'test\nairscan\n' > "$workdir/sane/dll.conf"
printf '[devices]\n"E2E eSCL" = http://%s:8090/eSCL, eSCL\n\n[options]\ndiscovery = disable\n' "$RUN-escl" > "$workdir/sane/airscan.conf"
chmod -R a+rX "$workdir/sane"
# Token und SANE-Konfiguration über ein eigenes Volume statt Bind-Mount: unter colima/Docker Desktop ist $TMPDIR nicht in der VM freigegeben
docker volume create "$RUN-cfg" > /dev/null
docker create --name "$RUN-cfg-helper" -v "$RUN-cfg:/cfg" "$BRIDGE_IMAGE" > /dev/null
docker cp -q "$workdir/hub-token" "$RUN-cfg-helper:/cfg/hub-token"
docker cp -q "$workdir/sane" "$RUN-cfg-helper:/cfg/sane"
docker rm "$RUN-cfg-helper" > /dev/null

# 4. Bridge-Container: read-only Root, tmpfs, Zwischenablage als Volume, http nur ausdrücklich für diesen lokalen Test
docker volume create "$RUN-spool" > /dev/null
docker run -d --name "$RUN-bridge" --network "$RUN" --add-host host.docker.internal:host-gateway \
  --read-only --tmpfs /tmp:rw,nosuid,nodev --cap-drop ALL --security-opt no-new-privileges \
  -v "$RUN-spool:/var/lib/lab-hub-bridge/spool" -v "$RUN-cfg:/run/lab-hub-cfg:ro" \
  -e HUB_URL="http://host.docker.internal:$PORT" -e BRIDGE_ALLOW_HTTP=true -e HUB_TENANT_ID="$TENANT" -e HUB_TOKEN_FILE=/run/lab-hub-cfg/hub-token \
  -e BRIDGE_NAME="E2E Bridge" -e BRIDGE_POLL_SECONDS=1 -e SANE_CONFIG_DIR=/run/lab-hub-cfg/sane \
  "$BRIDGE_IMAGE" > /dev/null

# 5. Geräte beim Hub (gemeldet über die Bridge)
for _ in $(seq 1 90); do
  request "$SESSION" GET "$SCAN/devices"
  [ "$status" = 200 ] && [ "$(printf '%s' "$body" | jq '[.items[] | select(.online)] | length')" -ge 3 ] && break
  sleep 1
done
expect "Geräteliste" 200
check "drei Geräte online (test:0, test:1, eSCL)" "$(printf '%s' "$body" | jq '[.items[] | select(.online)] | length')" 3
check "Bridge-Name" "$(printf '%s' "$body" | jq -r '.items[0].bridge_name')" "E2E Bridge"
TEST_DEV="$(printf '%s' "$body" | jq -r '[.items[] | select(.name == "Noname frontend-tester")][0].id')"
ESCL_DEV="$(printf '%s' "$body" | jq -r '[.items[] | select(.name == "eSCL E2E eSCL")][0].id')"
check "test-Gerät mit Einzug" "$(printf '%s' "$body" | jq -c "[.items[] | select(.id == \"$TEST_DEV\")][0].capabilities.sources")" '["flatbed","adf"]'
check "eSCL-Gerät: Auflösungen der Attrappe" "$(printf '%s' "$body" | jq -c "[.items[] | select(.id == \"$ESCL_DEV\")][0].capabilities.resolutions")" '[75,150,300]'
if printf '%s' "$body" | grep -q "8090\|$RUN-escl\|airscan"; then echo "FEHL Adresse oder SANE-Name im Hub sichtbar" >&2; fail=1; else echo "ok   keine Adresse und kein SANE-Name im Hub"; fi

if [ -n "${E2E_PWA:-}" ]; then
  [ "$fail" = 0 ] || exit 1
  [ -z "${E2E_SCREENSHOT_DIR:-}" ] || mkdir -p "$E2E_SCREENSHOT_DIR"
  (cd pwa && E2E_SESSION="$SESSION" E2E_VIEWER_SESSION="$VIEWER_SESSION" E2E_BRIDGE_CONTAINER="$RUN-bridge" E2E_PORT="$PWA_PORT" E2E_BACKEND_URL="http://127.0.0.1:$PORT" \
    npx playwright test e2e/scan.spec.ts)
  check "genau ein Dokument aus der PWA (Abbruch und Verbindungsverlust ohne)" "$(echo "SELECT count(*) FROM dms_documents" | psql_db)" 1
  exit "$fail"
fi

wait_state() { # Auftrag Soll-Zustand [Seiten]
  for _ in $(seq 1 120); do
    request "$SESSION" GET "$SCAN/jobs/$1"
    local s; s="$(printf '%s' "$body" | jq -r .state)"
    if [ "$s" = "$2" ] && { [ -z "${3:-}" ] || [ "$(printf '%s' "$body" | jq -r .pages)" = "$3" ]; }; then echo "ok   Auftrag $2${3:+ ($3 Seiten)}"; return 0; fi
    case "$s" in failed|cancelled) [ "$s" = "$2" ] || break ;; esac
    sleep 1
  done
  echo "FEHL Auftrag erreicht $2${3:+/$3} nicht: $body" >&2; fail=1; return 1
}
download_pages() { # Dokument -> Seitenzahl des gespeicherten PDFs
  curl -fsS -o "$workdir/doc.pdf" "$A/tenants/$TENANT/dms/documents/$1/file" -H "Authorization: Bearer $SESSION"
  head -c 5 "$workdir/doc.pdf" | grep -q '%PDF-' || { echo "kein PDF" >&2; echo 0; return; }
  LC_ALL=C grep -a -o '/Type /Page ' "$workdir/doc.pdf" | wc -l | tr -d ' '
}

# 6. AK-BR2-2: mehrseitiger Scan am test-Gerät (Einzug 10 Seiten, nächste Seite, noch einmal 10, fertig) wird genau ein Dokument
request "$SESSION" POST "$SCAN/jobs" "{\"device_id\":\"$TEST_DEV\",\"source\":\"adf\",\"resolution\":75,\"color\":\"gray\",\"title\":\"E2E SANE test\"}"; expect "Auftrag test-Gerät" 201
JOB="$(printf '%s' "$body" | jq -r .id)"
wait_state "$JOB" waiting_for_page 10
request "$SESSION" POST "$SCAN/jobs/$JOB/next-page"; expect "nächste Seite" 200
wait_state "$JOB" waiting_for_page 20
request "$SESSION" POST "$SCAN/jobs/$JOB/finish"; expect "fertig" 200
wait_state "$JOB" "done" 20
DOC="$(printf '%s' "$body" | jq -r .document_id)"
request "$SESSION" GET "/tenants/$TENANT/dms/documents/$DOC"; expect "Dokument lesbar" 200
check "Titel aus dem Auftrag" "$(printf '%s' "$body" | jq -r .title)" "E2E SANE test"
check "Seiten im PDF" "$(download_pages "$DOC")" 20

# 7. AK-BR2-3: eSCL-Attrappe über den festen Eintrag (sane-airscan), Einzug in Farbe 150 dpi: drei Seiten
request "$SESSION" POST "$SCAN/jobs" "{\"device_id\":\"$ESCL_DEV\",\"source\":\"adf\",\"resolution\":150,\"color\":\"color\"}"; expect "Auftrag eSCL-Gerät" 201
JOB2="$(printf '%s' "$body" | jq -r .id)"
wait_state "$JOB2" waiting_for_page 3
request "$SESSION" POST "$SCAN/jobs/$JOB2/finish"; expect "fertig" 200
wait_state "$JOB2" "done" 3
DOC2="$(printf '%s' "$body" | jq -r .document_id)"
check "Seiten im eSCL-PDF" "$(download_pages "$DOC2")" 3
settings="$(docker exec "$RUN-escl" python3 -I -c 'import urllib.request;print(urllib.request.urlopen("http://127.0.0.1:8090/_fake/jobs").read().decode())')"
check "eSCL-Einstellungen (Quelle, Farbe, Auflösung)" "$(printf '%s' "$settings" | jq -c '[.[] | [.source, .color, .resolution]]')" '[["Feeder","RGB24",150]]'

# 8. Abbrechen während der Nutzer die nächste Seite einlegt: kein Dokument
request "$SESSION" POST "$SCAN/jobs" "{\"device_id\":\"$ESCL_DEV\",\"source\":\"flatbed\",\"resolution\":75,\"color\":\"gray\"}"; expect "Auftrag zum Abbrechen" 201
JOB3="$(printf '%s' "$body" | jq -r .id)"
wait_state "$JOB3" waiting_for_page 1
request "$SESSION" POST "$SCAN/jobs/$JOB3/cancel"; expect "abbrechen" 200
wait_state "$JOB3" cancelled
check "genau zwei Dokumente (kein Doppel, keins aus dem Abbruch)" "$(echo "SELECT count(*) FROM dms_documents" | psql_db)" 2
check "Zwischenablage leer" "$(docker exec "$RUN-bridge" sh -c 'ls -A /var/lib/lab-hub-bridge/spool | wc -l' | tr -d ' ')" 0

# 9. Neustart der Bridge: Geräte bleiben dieselben (gleiche ID), kein Auftrag wird wiederholt
docker restart "$RUN-bridge" > /dev/null
sleep 3
request "$SESSION" GET "$SCAN/devices"
check "Gerät nach Neustart unverändert" "$(printf '%s' "$body" | jq -r "[.items[] | select(.id == \"$TEST_DEV\")] | length")" 1
check "weiterhin zwei Dokumente" "$(echo "SELECT count(*) FROM dms_documents" | psql_db)" 2

if [ "$fail" != 0 ]; then echo "E2E Scan-Bridge mit SANE: FEHLGESCHLAGEN" >&2; exit 1; fi
echo "E2E Scan-Bridge mit SANE: alle Prüfungen bestanden"
