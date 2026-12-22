#!/usr/bin/env bash
# Card A126305D: start page E2E (warning, quick actions, open invoices) against a real backend. Same setup and requirements as
# scripts/e2e-dms-ocr-failure.sh (fresh database, built binary, Playwright). Usage: scripts/e2e-start.sh
set -euo pipefail
E2E_SPEC=e2e/start.spec.ts E2E_START=1 DMS_OCR_ENABLED=false exec "$(dirname "$0")/e2e-dms-ocr-failure.sh"
