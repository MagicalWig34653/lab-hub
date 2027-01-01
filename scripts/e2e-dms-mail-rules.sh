#!/usr/bin/env bash
# Card 2769FC47: rules for the text of a mail, E2E with the setup of scripts/e2e-dms-mail.sh (real IMAP server, backend, database and worker):
# mark a mail that was read before, its text comes in once and the mail stays as it was. Pictures go to E2E_SCREENSHOT_DIR when set.
set -euo pipefail
E2E_SPEC=e2e/dms-mail-rules.spec.ts exec "$(dirname "$0")/e2e-dms-mail.sh"
