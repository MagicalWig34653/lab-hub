#!/usr/bin/env bash
# WP-PA5 (AK-PA5-3): saved views and bulk edit against a real backend, without OCR. Same setup and requirements as
# scripts/e2e-dms-ocr-failure.sh (fresh database, built binary, Playwright). Usage: scripts/e2e-dms-views-bulk.sh
set -euo pipefail
E2E_SPEC=e2e/dms-views-bulk.spec.ts E2E_PA5=1 DMS_OCR_ENABLED=false exec "$(dirname "$0")/e2e-dms-ocr-failure.sh"
