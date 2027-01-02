#!/usr/bin/env bash
# Card 72A50AE1: official example invoices for the intake tests. They are downloaded, pinned by checksum and never part of the repository.
# - XRechnung (UBL and CII): test suite of the KoSIT, Apache-2.0
# - ZUGFeRD/Factur-X (PDF with embedded XML): sample collection ZUGFeRD/corpus, Apache-2.0
# Usage: scripts/fetch-einvoice-samples.sh <target directory>; the tests read it from LH_EINVOICE_SAMPLES.
set -euo pipefail

target="${1:?target directory missing}"
mkdir -p "$target/xrechnung" "$target/zugferd"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() { # <url> <sha256> <file>
  if [ -f "$3" ] && echo "$2  $3" | shasum -a 256 -c - > /dev/null 2>&1; then return; fi
  curl -fsSL --proto '=https' --retry 4 --retry-all-errors --max-time 120 -o "$work/part" "$1"
  echo "$2  $work/part" | shasum -a 256 -c - > /dev/null || { echo "ERROR: unexpected content: $1" >&2; exit 1; }
  mv "$work/part" "$3"
}

fetch https://github.com/itplr-kosit/xrechnung-testsuite/releases/download/v2026-08-31/xrechnung-3.0.2-testsuite-2026-08-31.zip \
  1e81ef7563e0fa04c0e0b0631318a7e0843a3c0beb57d83ef95ac0c4a095e3d7 "$target/testsuite.zip"
unzip -qo "$target/testsuite.zip" 'instances/*' -d "$target/xrechnung"

corpus=https://raw.githubusercontent.com/ZUGFeRD/corpus/031269e9c4f15dc1ce79da7e4b3f7dd5d294f059/XML-Rechnung/FX
fetch "$corpus/EN16931_Einfach.pdf" a472032f5252ecf4d448905a2f06b33b6ea7a04218761606d0c6b28c293952ac "$target/zugferd/EN16931_Einfach.pdf"
fetch "$corpus/EN16931_Elektron.pdf" 42bc65297ba88689bd3facb383641579b9b36a697b828deb03f984263fe2a3d0 "$target/zugferd/EN16931_Elektron.pdf"
fetch "$corpus/EN16931_Gutschrift.pdf" e08975697d1ea06be5c96765bf5e610cc5aeb1abc3509c518399ca988d7a5999 "$target/zugferd/EN16931_Gutschrift.pdf"
fetch "$corpus/XRECHNUNG_Einfach.pdf" 3fedc66a282b885c2f15086ae08166fd6fc39cb248f1ec11ba1dd844c25dfe4b "$target/zugferd/XRECHNUNG_Einfach.pdf"
echo "einvoice samples: $(find "$target/xrechnung" -name '*.xml' | wc -l | tr -d ' ') XRechnung, $(find "$target/zugferd" -name '*.pdf' | wc -l | tr -d ' ') ZUGFeRD"
