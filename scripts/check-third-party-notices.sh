#!/usr/bin/env bash
# WP-H1 / F-03: Prüft den BoringSSL-Lizenzstand (swift-nio-ssl >= 2.37.6, swift-crypto = geprüfte Version) und die
# ausgelieferten Lizenzdateien in legal/. Tests: scripts/test-third-party-notices.sh
# Aufruf: scripts/check-third-party-notices.sh [checkout-dir]   (Standard: $LH_SCRATCH/checkouts/swift-nio-ssl, nur wenn vorhanden;
#         swift-crypto wird im selben Checkout-Verzeichnis daneben erwartet)
set -euo pipefail
cd "$(dirname "$0")/.."

MIN_VERSION="2.37.6"
BORINGSSL_REV="8eb25be6fa18d475291122887a7bccd3762ff236"
LICENSE_SHA="827c8d8fc207c2392794eef9e00fe246f9f61fdcc132556c275be3dd8c3cd97f"
fail=0
err() { echo "FEHLER: $*" >&2; fail=1; }

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

# 1. Lockfile: Version >= MIN_VERSION
version=$(grep -A6 '"identity" : "swift-nio-ssl"' backend/Package.resolved | sed -n 's/.*"version" : "\(.*\)".*/\1/p' | head -1)
[ -n "$version" ] || err "swift-nio-ssl nicht in backend/Package.resolved"
if [ -n "$version" ] && [ "$(printf '%s\n%s\n' "$MIN_VERSION" "$version" | sort -V | head -1)" != "$MIN_VERSION" ]; then
  err "swift-nio-ssl $version < $MIN_VERSION (BoringSSL mit OpenSSL-Altlizenz)"
fi
echo "swift-nio-ssl (Lockfile): ${version:-?}"

# 2. Lizenzdateien vorhanden, BoringSSL-LICENSE mit bekannter Prüfsumme
for f in legal/THIRD-PARTY-NOTICES.md legal/third-party/boringssl/LICENSE legal/third-party/swift-nio-ssl/NOTICE.txt legal/third-party/swift-nio-ssl/LICENSE.txt; do
  [ -s "$f" ] || err "fehlt oder leer: $f"
done
if [ -s legal/third-party/boringssl/LICENSE ] && [ "$(sha256 legal/third-party/boringssl/LICENSE)" != "$LICENSE_SHA" ]; then
  err "legal/third-party/boringssl/LICENSE weicht von der geprüften Fassung ab"
fi
grep -q "Apache License" legal/third-party/boringssl/LICENSE || err "BoringSSL-LICENSE ohne Apache-Text"

# 2b. swift-crypto bündelt unter Linux eine zweite BoringSSL-Kopie (F-03, Lino 04.12.2026: LICENSE/NOTICE unverändert in legal/).
#     Neue Version = Fehler, bis legal/, docs/LIZENZEN.md und diese Werte nachgezogen sind. Die BoringSSL-LICENSE dieser Revision
#     ist byte-gleich zu legal/third-party/boringssl/LICENSE (LICENSE_SHA oben).
CRYPTO_VERSION="4.5.2"
CRYPTO_BORINGSSL_REV="0226f30467f540a3f62ef48d453f93927da199b6"
crypto_version=$(grep -A6 '"identity" : "swift-crypto"' backend/Package.resolved | sed -n 's/.*"version" : "\(.*\)".*/\1/p' | head -1)
[ "$crypto_version" = "$CRYPTO_VERSION" ] || err "swift-crypto ${crypto_version:-fehlt} im Lockfile, geprüft ist $CRYPTO_VERSION (legal/third-party/swift-crypto und F-03 neu prüfen)"
echo "swift-crypto (Lockfile): ${crypto_version:-?}"
grep -qF "$CRYPTO_BORINGSSL_REV" legal/THIRD-PARTY-NOTICES.md || err "legal/THIRD-PARTY-NOTICES.md ohne BoringSSL-Revision $CRYPTO_BORINGSSL_REV von swift-crypto"
while read -r sum f; do
  if [ ! -s "$f" ]; then err "fehlt oder leer: $f"
  elif [ "$(sha256 "$f")" != "$sum" ]; then err "$f weicht von der geprüften Fassung ab"
  fi
done <<'SUMS'
cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30 legal/third-party/swift-crypto/LICENSE.txt
b3ddc2ae068e76b3beb71be03c0400f90090f9469aa491bf7b1ac42320af37b8 legal/third-party/swift-crypto/NOTICE.txt
SUMS

# 3. WP-R6b (AK-R6b-5): Typst im Worker-Image, in Typst eingebettete Schriften und die eigene Schrift Inter. Die Fassungen gehören zu den Pins in
#    Dockerfile.worker; ein neuer Pin ist ein Fehler, bis legal/, docs/LIZENZEN.md und diese Werte nachgezogen sind.
TYPST_PIN="ghcr.io/typst/typst:0.15.1@sha256:032e292249bcd378480cc7c142cfa324b63ef8aadeb88d7e7230320c4c9c422f"
INTER_URL="https://github.com/rsms/inter/releases/download/v4.1/Inter-4.1.zip"
INTER_SHA="9883fdd4a49d4fb66bd8177ba6625ef9a64aa45899767dde3d36aa425756b11e"
grep -qF "FROM $TYPST_PIN AS typst" Dockerfile.worker || err "Dockerfile.worker: Typst-Pin weicht ab (Lizenzstand neu prüfen)"
grep -qF -- "--checksum=sha256:$INTER_SHA $INTER_URL" Dockerfile.worker || err "Dockerfile.worker: Schrift-Pin weicht ab (Lizenzstand neu prüfen)"
# Free substitute fonts for imported invoice layouts
for pin in \
  "8b8efcc8241317a0386afdc36b9ea591743ecded6e7959e2b0b0b038c14c4b67 https://raw.githubusercontent.com/googlefonts/mulish/f6e7d9355bb88edbf33b01b23f5375909109c7f9/fonts/ttf/Mulish-ExtraLight.ttf" \
  "d4190c5c6dbd7f70a2e2ae1c28a2dab98eb681b5014c4eff4bd5d51f6b21d6de https://raw.githubusercontent.com/googlefonts/mulish/f6e7d9355bb88edbf33b01b23f5375909109c7f9/fonts/ttf/Mulish-Light.ttf" \
  "183033a00c28957e0c658124fe1a3e74cccd762d5e86ae48126b6bf12c8eaee6 https://raw.githubusercontent.com/googlefonts/mulish/f6e7d9355bb88edbf33b01b23f5375909109c7f9/fonts/ttf/Mulish-Regular.ttf" \
  "aff5e3982ece093b93d02c33d44463e6994808b0964922ec8ae42f5cb0d958e7 https://raw.githubusercontent.com/googlefonts/mulish/f6e7d9355bb88edbf33b01b23f5375909109c7f9/fonts/ttf/Mulish-Medium.ttf" \
  "79120e0bc9570ade14a2c7da2ac94138c60e55323e0a787405d2af0b99ef0141 https://raw.githubusercontent.com/googlefonts/mulish/f6e7d9355bb88edbf33b01b23f5375909109c7f9/fonts/ttf/Mulish-Bold.ttf" \
  "fda623da606ee230c84dab1c79e534341557510663c81b56ba57a320d36cbc2d https://github.com/googlefonts/roboto-3-classic/releases/download/v3.012/Roboto_v3.012.zip" \
  "7191c669bf38899f73a2094ed00f7b800553364f90e2637010a69c0e268f25d0 https://github.com/liberationfonts/liberation-fonts/files/7261482/liberation-fonts-ttf-2.1.5.tar.gz"; do
  grep -qF -- "--checksum=sha256:$pin" Dockerfile.worker || err "Dockerfile.worker: Schrift-Pin weicht ab: ${pin#* } (Lizenzstand neu prüfen)"
done
while read -r sum f; do
  if [ ! -s "$f" ]; then err "fehlt oder leer: $f"
  elif [ "$(sha256 "$f")" != "$sum" ]; then err "$f weicht von der geprüften Fassung ab"
  fi
done <<'SUMS'
62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a legal/third-party/typst/LICENSE
1778244777547c281b6f5fa9fc0c18ab21f8d4491c803f64e09046800f5fcb26 legal/third-party/typst/NOTICE
62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a legal/third-party/typst-assets/LICENSE
80ac46fb7d70f1c30bf0c14d3408e6a6f0f9cc9997a00b592aa0d2c8a5243a9d legal/third-party/typst-assets/NOTICE
262481e844521b326f5ecd053e59b98c8b2da78c8ee1bdbb6e8174305e54935a legal/third-party/inter/LICENSE.txt
097e9ac414d9251c8580c073a13f8899798c66db746de60662148789ca693f19 legal/third-party/mulish/OFL.txt
061402327a96aadb0bfb694a960ed289ecd38d383e396243831ab81feb109c41 legal/third-party/roboto/OFL.txt
93fed46019c38bbe566b479d22148e2e8a1e85ada614accb0211c37b2c61c19b legal/third-party/liberation-fonts/LICENSE
SUMS
grep -q "Apache License" legal/third-party/typst/LICENSE 2>/dev/null || err "Typst-LICENSE ohne Apache-Text"
for word in "Libertinus" "NewComputerModern" "DejaVu" "SIL OPEN FONT LICENSE" "GUST Font License" "Bitstream Vera"; do
  grep -qi "$word" legal/third-party/typst-assets/NOTICE 2>/dev/null || err "Schriftlizenzen von Typst ohne $word"
done
grep -qi "SIL OPEN FONT LICENSE" legal/third-party/inter/LICENSE.txt 2>/dev/null || err "Inter-Lizenz ohne OFL-Text"
for word in "Typst 0.15.1" "Inter 4.1" "typst-assets" "Mulish" "Roboto 3.012" "Liberation Sans 2.1.5"; do
  grep -qF "$word" docs/LIZENZEN.md || err "docs/LIZENZEN.md ohne Eintrag: $word"
  grep -qF "$word" legal/THIRD-PARTY-NOTICES.md || err "legal/THIRD-PARTY-NOTICES.md ohne Eintrag: $word"
done

# 4. Gegen den ausgecheckten Quellstand prüfen (wenn vorhanden)
checkout="${1:-${LH_SCRATCH:-${TMPDIR:-/tmp}/labhub-build}/checkouts/swift-nio-ssl}"
if [ -d "$checkout/Sources/CNIOBoringSSL" ]; then
  d="$checkout/Sources/CNIOBoringSSL"
  rev=$(sed -n 's/.*at revision \([0-9a-f]\{40\}\).*/\1/p' "$d/hash.txt" | head -1)
  [ "$rev" = "$BORINGSSL_REV" ] || err "BoringSSL-Revision im Checkout ist ${rev:-unbekannt}, erwartet $BORINGSSL_REV (legal/ neu prüfen)"
  cmp -s "$checkout/NOTICE.txt" legal/third-party/swift-nio-ssl/NOTICE.txt || err "NOTICE.txt weicht vom Upstream ab (muss unverändert bleiben)"
  cmp -s "$checkout/LICENSE.txt" legal/third-party/swift-nio-ssl/LICENSE.txt || err "LICENSE.txt weicht vom Upstream ab"
  old=$({ grep -rl "Licensed under the OpenSSL license" "$d" 2>/dev/null || true; } | wc -l | tr -d ' ')
  [ "$old" = "0" ] || err "$old Dateien mit OpenSSL-Lizenzheader in $d"
  apache=$({ grep -rl "Licensed under the Apache" "$d" 2>/dev/null || true; } | wc -l | tr -d ' ')
  echo "Checkout: BoringSSL $rev, OpenSSL-Header: $old, Apache-Header: $apache"
else
  echo "Hinweis: kein Checkout unter $checkout, Quellprüfung übersprungen"
fi
crypto="$(dirname "$checkout")/swift-crypto"
if [ -d "$crypto/Sources/CCryptoBoringSSL" ]; then
  d="$crypto/Sources/CCryptoBoringSSL"
  rev=$(sed -n 's/.*at revision \([0-9a-f]\{40\}\).*/\1/p' "$d/hash.txt" | head -1)
  [ "$rev" = "$CRYPTO_BORINGSSL_REV" ] || err "BoringSSL-Revision in swift-crypto ist ${rev:-unbekannt}, erwartet $CRYPTO_BORINGSSL_REV (legal/ neu prüfen)"
  cmp -s "$crypto/NOTICE.txt" legal/third-party/swift-crypto/NOTICE.txt || err "swift-crypto: NOTICE.txt weicht vom Upstream ab (unverändert übernehmen)"
  cmp -s "$crypto/LICENSE.txt" legal/third-party/swift-crypto/LICENSE.txt || err "swift-crypto: LICENSE.txt weicht vom Upstream ab"
  old=$({ grep -rl "Licensed under the OpenSSL license" "$d" 2>/dev/null || true; } | wc -l | tr -d ' ')
  [ "$old" = "0" ] || err "$old Dateien mit OpenSSL-Lizenzheader in $d"
  apache=$({ grep -rl "Licensed under the Apache" "$d" 2>/dev/null || true; } | wc -l | tr -d ' ')
  echo "Checkout swift-crypto: BoringSSL $rev, OpenSSL-Header: $old, Apache-Header: $apache"
else
  echo "Hinweis: kein Checkout unter $crypto, Quellprüfung swift-crypto übersprungen"
fi

[ "$fail" = 0 ] && echo "check-third-party-notices: ok"
exit "$fail"
