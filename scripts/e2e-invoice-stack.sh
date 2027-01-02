#!/usr/bin/env bash
# WP-F6: Invoice master data and payment states against the real image, each on a fresh PostgreSQL 17 stack.
# The backend serves the PWA on a localhost-only port. All test data is synthetic; containers are removed at exit.
# Mit Worker-Image laufen danach auf je einem frischen Stack der Belegeditor mit PDF (WP-F6b, pwa/e2e/invoice-editor.spec.ts) und
# der Weg zur ersten Rechnung nur über die Oberfläche (Karte 0CED3CEF, pwa/e2e/invoice-customers.spec.ts), eine Rechnung bis zu
# Zahlung, Gutschrift und geprüfter XRechnung (Karte 87A186A3, pwa/e2e/invoice-write.spec.ts), Rechnungen mit Texten,
# Zwischenüberschriften, Einheiten und Leistungsmonat (Karte 694E14F5, pwa/e2e/invoice-texts.spec.ts),
# Logo im Standardlayout (Karte 1EC875E5), Import, Logo, Vorschau und Vorgabe eines eigenen Rechnungslayouts (Karte AD085754, pwa/e2e/invoice-layouts.spec.ts)
# zwei Firmen mit eigenen Kunden (Karte 2197CF55, pwa/e2e/two-companies.spec.ts)
# sowie Angebot, Auftrag, Lieferschein und Rechnung nacheinander mit PDF (Karte L-637B, pwa/e2e/invoice-order.spec.ts)
# und die Ablage fertiger Rechnungen in „docs“ (Karte 87B0610A, pwa/e2e/invoice-filing.spec.ts).
# Aufruf: scripts/e2e-invoice-stack.sh <image> [bildordner] [worker-image]   (Chromium für Playwright muss installiert sein)
set -euo pipefail

IMAGE="${1:?Image angeben, z. B. labhub-ci:smoke}"
SHOTS="${2:-}"
WORKER_IMAGE="${3:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG="lh-inv-e2e-$$"
PORT="${E2E_PORT:-18$((RANDOM % 900 + 100))}"
DB_PASSWORD="$(openssl rand -hex 16)"
SETUP_TOKEN="$(openssl rand -hex 24)"
SECRET_KEY="$(openssl rand -base64 32)"

cleanup() {
  docker rm -fv "$TAG-worker" "$TAG-backend" "$TAG-db" >/dev/null 2>&1 || true
  docker network rm "$TAG" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Ein frischer Stack je Spec (beide richten den ersten Benutzer ein)
start_stack() {
  cleanup
  docker network create "$TAG" >/dev/null
  docker run -d --name "$TAG-db" --network "$TAG" -e POSTGRES_DB=labhub -e POSTGRES_USER=labhub -e POSTGRES_PASSWORD="$DB_PASSWORD" postgres:17 >/dev/null
  for _ in $(seq 1 60); do docker exec "$TAG-db" pg_isready -U labhub -d labhub >/dev/null 2>&1 && break; sleep 1; done

  DBENV=(-e DB_HOST="$TAG-db" -e DB_PORT=5432 -e DB_NAME=labhub -e DB_USER=labhub -e DB_PASSWORD="$DB_PASSWORD" -e AUTO_MIGRATE=false)
  # pg_isready meldet sich vor dem letzten Neustart des Postgres-Entrypoints: Migration notfalls wiederholen
  for attempt in 1 2 3 4 5; do
    docker run --rm --network "$TAG" "${DBENV[@]}" "$IMAGE" migrate --env production >/dev/null && break
    [ "$attempt" = 5 ] && { echo "Migration fehlgeschlagen"; exit 1; }
    sleep 3
  done

  docker run -d --name "$TAG-backend" --network "$TAG" -p "127.0.0.1:$PORT:8080" "${DBENV[@]}" \
    -e PUBLIC_URL="http://localhost:$PORT" -e WEBAUTHN_RP_ID=localhost -e SETUP_TOKEN="$SETUP_TOKEN" -e SECRET_KEY="$SECRET_KEY" \
    --read-only --tmpfs /tmp "$IMAGE" >/dev/null
  ready=0
  for _ in $(seq 1 90); do curl -fsS --max-time 3 "http://localhost:$PORT/ready" >/dev/null 2>&1 && { ready=1; break; }; sleep 2; done
  [ "$ready" = 1 ] || { docker logs --tail 50 "$TAG-backend"; echo "/ready nicht erreicht"; exit 1; }
}

start_stack
cd "$ROOT/pwa"
[ -n "$SHOTS" ] && mkdir -p "$SHOTS"
E2E_INVOICE=1 E2E_PORT="$PORT" E2E_SETUP_TOKEN="$SETUP_TOKEN" E2E_SCREENSHOT_DIR="$SHOTS" \
  npx playwright test -c playwright.stack.config.ts e2e/invoice-masters.spec.ts

start_stack
E2E_INVOICE_PAYMENT_STATE=1 E2E_INVOICE_DB_CONTAINER="$TAG-db" E2E_PORT="$PORT" E2E_SETUP_TOKEN="$SETUP_TOKEN" E2E_SCREENSHOT_DIR="$SHOTS" \
  npx playwright test -c playwright.stack.config.ts e2e/invoice-payment-state.spec.ts

# with_worker <switch> <spec>: fresh stack with worker, then one spec
with_worker() {
  cd "$ROOT"
  start_stack
  docker run -d --name "$TAG-worker" --network "$TAG" "${DBENV[@]}" -e SECRET_KEY="$SECRET_KEY" --read-only --tmpfs /tmp \
    "$WORKER_IMAGE" worker --kinds "${WORKER_KINDS:-invoice.render,invoice.preview}" >/dev/null
  cd "$ROOT/pwa"
  env "$1=1" E2E_INVOICE_DB_CONTAINER="$TAG-db" E2E_PORT="$PORT" E2E_SETUP_TOKEN="$SETUP_TOKEN" E2E_SCREENSHOT_DIR="$SHOTS" \
    npx playwright test -c playwright.stack.config.ts "$2" ||
    { docker logs --tail 40 "$TAG-worker"; docker logs --tail 80 "$TAG-backend"; cat test-results/*/error-context.md; exit 1; }
}
if [ -n "$WORKER_IMAGE" ]; then
  with_worker E2E_INVOICE_EDITOR e2e/invoice-editor.spec.ts
  WORKER_KINDS=invoice.render,invoice.preview,dms.ocr with_worker E2E_INVOICE_CUSTOMERS e2e/invoice-customers.spec.ts
  # Card L-637B: quote, order, delivery note and invoice with their PDFs; an order without a quote invoiced directly
  with_worker E2E_INVOICE_ORDER e2e/invoice-order.spec.ts
  # Card 87A186A3: the XRechnungen downloaded in the interface (invoice and credit note, desktop and phone) must pass the official validator
  # Card 694E14F5: the same for units, descriptions and the service month, printed with the standard layout and an imported one
  XML_DIR="$(mktemp -d)"
  E2E_XML_DIR="$XML_DIR" with_worker E2E_INVOICE_WRITE e2e/invoice-write.spec.ts
  E2E_XML_DIR="$XML_DIR" with_worker E2E_INVOICE_TEXTS e2e/invoice-texts.spec.ts
  "$ROOT/scripts/einvoice-validate.sh" "$XML_DIR" 6
  if [ -n "$SHOTS" ]; then cp "$XML_DIR"/*.xml "$SHOTS/"; fi
  rm -rf "$XML_DIR"
  with_worker E2E_INVOICE_LAYOUTS e2e/invoice-layouts.spec.ts
  with_worker E2E_TWO_COMPANIES e2e/two-companies.spec.ts
  # Card 87B0610A: a finished invoice is filed in docs; the kinds of the real worker, so that docs reads it, too
  WORKER_KINDS=invoice.render,invoice.preview,dms.ocr,dms.thumbnail with_worker E2E_INVOICE_FILING e2e/invoice-filing.spec.ts
fi
