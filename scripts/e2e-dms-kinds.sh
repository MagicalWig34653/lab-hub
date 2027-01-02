#!/usr/bin/env bash
# Card C7552498: one field "Art" after the update of an existing stock, against a real backend with its worker. Same setup and
# requirements as scripts/e2e-dms-ocr-failure.sh (fresh database, built binary, Playwright). Usage: scripts/e2e-dms-kinds.sh
set -euo pipefail
E2E_SPEC=e2e/dms-kinds.spec.ts E2E_KINDS=1 exec "$(dirname "$0")/e2e-dms-ocr-failure.sh"
