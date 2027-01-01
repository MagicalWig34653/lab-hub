#!/usr/bin/env bash
# WP-ST1: Backend-Tests wie in der GitHub-CI: volle Suite unter Linux im Worker-Test-Image (Swift 6.2 plus OCR-Werkzeuge)
# gegen eine laufende Postgres-17-Datenbank im Host-Netz, danach Auswertung (übersprungene Tests sichtbar, ohne Datenbanktests rot).
# Variablen: TEST_DB_HOST/PORT/NAME/USER/PASSWORD (wie die Swift-Tests), LH_CI_BUILD_VOLUME (Build-Volume).
# Das Übersetzen der Tests braucht mehrere GB freien Speicher in der Docker-VM.
# Unter Linux wird Docker in den Container durchgereicht, damit die Mail-Tests (GreenMail) laufen.
# WP-R6b: Die Render-Tests schreiben ihre PDFs nach /build/render-out; danach prüft veraPDF sie (PDF/A-3b, scripts/verapdf-check.sh).
# WP-R5 (F-26): Die E-Rechnungs-Tests schreiben ihre XML nach /build/einvoice-out; danach prüft sie der KoSIT-Validator (scripts/einvoice-validate.sh).
# LH_CI_TEST_FILTER begrenzt den Lauf (z. B. "InvoiceRender|InvoiceEInvoice|PostgresTests" im arm64-Job); ohne Angabe läuft die ganze Suite.
# LH_EINVOICE_SAMPLES: directory for the official example invoices (default: temporary directory).
# LH_CI_TEST_SKIP: `swift test --skip` for the later CI shards; the render tests are all in the first shard, so no PDF/XML check here.
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${LH_CI_TEST_IMAGE:-lab-hub-worker-test}"
VOLUME="${LH_CI_BUILD_VOLUME:-labhub-ci-build}"
LOG="${LH_CI_TEST_LOG:-${TMPDIR:-/tmp}/labhub-ci-test.log}"
FILTER="${LH_CI_TEST_FILTER:-}"
SKIP="${LH_CI_TEST_SKIP:-}"

docker build -f Dockerfile.worker --target worker-test -t "$IMAGE" .

docker_args=()
if [ "$(uname -s)" = Linux ]; then
  docker_args=(-v /var/run/docker.sock:/var/run/docker.sock -v "$(command -v docker):/usr/local/bin/docker:ro")
fi

# The test servers started below (and only those) are stopped at the end.
started=""
# shellcheck disable=SC2154 # s is the loop variable inside the trap
trap 'for s in $started; do "scripts/test-$s-server.sh" stop; done' EXIT
# Karte 72787880: throwaway S3 server for the S3 store tests (unless one is given).
if [ -z "${LH_TEST_S3_ENDPOINT:-}" ]; then
  s3_env="$(scripts/test-s3-server.sh start)"
  eval "$s3_env"
  started="s3"
fi
# Card 2EB68EE8: throwaway SFTP server for the backup upload tests.
if [ -z "${LH_TEST_SFTP_HOST:-}" ]; then
  sftp_env="$(scripts/test-sftp-server.sh start)"
  eval "$sftp_env"
  started="$started sftp"
fi

# Card 72A50AE1: official example invoices for the intake tests (downloaded, pinned by checksum).
samples="${LH_EINVOICE_SAMPLES:-${TMPDIR:-/tmp}/labhub-einvoice-samples}"
scripts/fetch-einvoice-samples.sh "$samples"

status=0
# ${docker_args[@]+...}: leeres Array unter `set -u` auch mit Bash 3.2
docker run --rm --network host ${docker_args[@]+"${docker_args[@]}"} \
  -e TEST_DB_HOST -e TEST_DB_PORT -e TEST_DB_NAME -e TEST_DB_USER -e TEST_DB_PASSWORD \
  -e LH_TEST_S3_ENDPOINT -e LH_TEST_S3_REGION -e LH_TEST_S3_BUCKET -e LH_TEST_S3_ACCESS_KEY -e LH_TEST_S3_SECRET_KEY \
  -e LH_TEST_SFTP_HOST -e LH_TEST_SFTP_PORT -e LH_TEST_SFTP_USER -e LH_TEST_SFTP_PASSWORD -e LH_TEST_SFTP_KEY_BASE64 -e LH_TEST_SFTP_PATH \
  -e LH_RENDER_OUT=/build/render-out -e LH_EINVOICE_OUT=/build/einvoice-out -e LH_EINVOICE_SAMPLES=/samples -v "$samples:/samples:ro" \
  -v "$PWD:/repo:ro" -v "$VOLUME:/build" \
  "$IMAGE" sh -c 'rm -rf /build/src /build/render-out /build/einvoice-out && mkdir -p /build/src && cp -R /repo/backend /repo/contracts /repo/scripts /repo/Dockerfile /repo/Dockerfile.worker /build/src/ && cd /build/src/backend \
    && swift test --force-resolved-versions --explicit-target-dependency-import-check=error --scratch-path /build/scratch --cache-path /build/cache ${1:+--filter "$1"} ${2:+--skip "$2"} 2>&1' sh "$FILTER" "$SKIP" | tee "$LOG" || status=$?

red=""
[ "$status" = 0 ] || red=" swift-test"
scripts/check-test-report.sh "$LOG" || { status=1; red="$red Testprotokoll"; }

if [ -z "$SKIP" ]; then
  # AK-R6b-2: fünf Referenzfälle, zwei mit eingebettetem XML und die E2E-Belege (Render und E-Rechnung)
  # AK-R5: 40 Beispieldateien aus den Testvektoren und die beiden Dateien des E2E
  pdfs=$(mktemp -d)
  xml=$(mktemp -d)
  helper=$(docker create -v "$VOLUME:/build" "$IMAGE")
  docker cp "$helper:/build/render-out/." "$pdfs" || echo "FEHLER: keine gerenderten PDFs im Testlauf" >&2
  docker cp "$helper:/build/einvoice-out/." "$xml" || echo "FEHLER: keine E-Rechnungen im Testlauf" >&2
  docker rm -v "$helper" > /dev/null
  scripts/verapdf-check.sh "$pdfs" 16 || { status=1; red="$red veraPDF"; }
  scripts/einvoice-validate.sh "$xml" 46 || { status=1; red="$red E-Rechnung"; }
  rm -rf "$pdfs" "$xml"
fi
# Am Ende noch einmal sagen, was rot ist: Die Prüfungen danach schreiben viel und enden auch nach roten Tests grün.
if [ "$status" != 0 ]; then
  echo "ci-backend: ROT:$red" >&2
  prefix=""; [ -z "${GITHUB_ACTIONS:-}" ] || prefix="::error::"
  { grep -E '\.swift:[0-9]+: error: ' "$LOG" || true; } | head -n 3 | sed "s|^|$prefix|" >&2
fi
exit "$status"
