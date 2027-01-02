#!/usr/bin/env bash
# Checks that a built image carries the licence texts, the package list and the source notice.
# Usage: scripts/image-licenses-smoke.sh <image> api|worker
set -euo pipefail
image=$1 kind=$2

docker run --rm --network none --entrypoint sh "$image" -ceu '
  cd /usr/share/doc/lab-hub
  fail=0
  need() { if grep -q -- "$2" "$1" 2>/dev/null; then echo "ok   $1: $2"; else echo "FAIL $1: $2" >&2; fail=1; fi; }
  need LICENSE "GNU AFFERO GENERAL PUBLIC LICENSE"
  need legal/THIRD-PARTY-NOTICES.md BoringSSL
  need legal/THIRD-PARTY-LICENSES.txt "^swift: vapor "
  need legal/THIRD-PARTY-LICENSES.txt "^swift: fluent "
  need legal/third-party/swift/LICENSE.txt "Apache License"
  need legal/third-party/icu/LICENSE Unicode
  need legal/SOURCE.md "apt-get source"
  need legal/packages.tsv "^libc6"
  if [ "$0" = api ]; then
    need legal/THIRD-PARTY-LICENSES.txt "^npm: svelte "
    need legal/THIRD-PARTY-LICENSES.txt "^npm: @lucide/svelte "
    need legal/third-party/restic/LICENSE "Alexander Neumann"
    # The program the backup copies go through starts on this architecture (card 79785115).
    if restic version; then echo "ok   restic starts"; else echo "FAIL restic does not start" >&2; fail=1; fi
  else
    need legal/packages.tsv "^ghostscript"
    need legal/packages.tsv "^poppler-utils"
    need /usr/share/doc/ghostscript/copyright "Affero"
  fi
  exit $fail
' "$kind"
