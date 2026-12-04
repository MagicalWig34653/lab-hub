#!/usr/bin/env bash
# WP-H1 / F-03: Tests für scripts/check-third-party-notices.sh mit einer Kopie des Repo-Stands und synthetischen Checkouts
# von swift-nio-ssl und swift-crypto (je eine gebündelte BoringSSL-Kopie). Jeder Fall baut genau einen Fehler ein.
set -euo pipefail
cd "$(dirname "$0")/.."

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
fails=0
ok() { echo "ok   $*"; }
fail() { echo "FAIL $*" >&2; fails=$((fails + 1)); }

NIO_REV="8eb25be6fa18d475291122887a7bccd3762ff236"
CRYPTO_REV="0226f30467f540a3f62ef48d453f93927da199b6"

# fixture <Name>: Repo-Kopie unter $W/<Name>/repo, Checkouts unter $W/<Name>/checkouts (passend zu legal/)
fixture() {
  local r="$W/$1/repo" c="$W/$1/checkouts"
  mkdir -p "$r/scripts" "$r/backend" "$r/docs"
  cp scripts/check-third-party-notices.sh "$r/scripts/"
  cp -R legal "$r/"
  cp backend/Package.resolved "$r/backend/"
  cp Dockerfile.worker "$r/"
  cp docs/LIZENZEN.md "$r/docs/"
  mkdir -p "$c/swift-nio-ssl/Sources/CNIOBoringSSL" "$c/swift-crypto/Sources/CCryptoBoringSSL"
  cp legal/third-party/swift-nio-ssl/NOTICE.txt legal/third-party/swift-nio-ssl/LICENSE.txt "$c/swift-nio-ssl/"
  echo "derived from BoringSSL at revision $NIO_REV" > "$c/swift-nio-ssl/Sources/CNIOBoringSSL/hash.txt"
  echo "/* Licensed under the Apache License, Version 2.0 */" > "$c/swift-nio-ssl/Sources/CNIOBoringSSL/a.c"
  cp legal/third-party/swift-crypto/NOTICE.txt legal/third-party/swift-crypto/LICENSE.txt "$c/swift-crypto/" 2> /dev/null || true
  chmod -R u+w "$W/$1"   # Kopien aus SwiftPM-Checkouts können schreibgeschützt sein
  echo "derived from BoringSSL at revision $CRYPTO_REV" > "$c/swift-crypto/Sources/CCryptoBoringSSL/hash.txt"
  echo "/* Licensed under the Apache License, Version 2.0 */" > "$c/swift-crypto/Sources/CCryptoBoringSSL/b.c"
}
check() { "$W/$1/repo/scripts/check-third-party-notices.sh" "$W/$1/checkouts/swift-nio-ssl" > "$W/out" 2>&1; }
# expect <0|1> <Fall> <Beschreibung> [Text, der in der Ausgabe stehen muss]
expect() {
  local want="$1" name="$2" desc="$3" text="${4:-}" got=0
  check "$name" || got=1
  if [ "$got" != "$want" ]; then fail "$desc (erwartet $want, war $got)"; sed 's/^/     /' "$W/out" >&2
  elif [ -n "$text" ] && ! grep -qF -- "$text" "$W/out"; then fail "$desc (fehlt in der Ausgabe: $text)"; sed 's/^/     /' "$W/out" >&2
  else ok "$desc"; fi
}

fixture base
expect 0 base "Repo-Stand mit passenden Checkouts ist grün" "swift-crypto"

fixture nolegal
rm -f "$W/nolegal/repo/legal/third-party/swift-crypto/NOTICE.txt"
expect 1 nolegal "fehlende NOTICE.txt von swift-crypto in legal/ ist rot" "swift-crypto/NOTICE.txt"

fixture changedlegal
echo "geändert" >> "$W/changedlegal/repo/legal/third-party/swift-crypto/LICENSE.txt"
expect 1 changedlegal "veränderte LICENSE.txt von swift-crypto in legal/ ist rot" "swift-crypto/LICENSE.txt"

fixture upstream
echo "neuer Absatz" >> "$W/upstream/checkouts/swift-crypto/NOTICE.txt"
expect 1 upstream "NOTICE.txt im Checkout weicht von legal/ ab: rot" "swift-crypto"

fixture rev
echo "derived from BoringSSL at revision 3333333333333333333333333333333333333333" > "$W/rev/checkouts/swift-crypto/Sources/CCryptoBoringSSL/hash.txt"
expect 1 rev "andere BoringSSL-Revision in swift-crypto ist rot" "3333333333333333333333333333333333333333"

fixture openssl
echo "/* Licensed under the OpenSSL license (the \"License\"). */" > "$W/openssl/checkouts/swift-crypto/Sources/CCryptoBoringSSL/old.c"
expect 1 openssl "OpenSSL-Altheader in der BoringSSL-Kopie von swift-crypto ist rot" "CCryptoBoringSSL"

fixture version
sed -i.bak '/"identity" : "swift-crypto"/,/"version"/ s/"version" : "[^"]*"/"version" : "4.6.0"/' "$W/version/repo/backend/Package.resolved"
expect 1 version "neue swift-crypto-Version im Lockfile ist rot, bis legal/ nachgezogen ist" "4.6.0"

fixture notices
sed -i.bak "s/$CRYPTO_REV/0000000000000000000000000000000000000000/g" "$W/notices/repo/legal/THIRD-PARTY-NOTICES.md"
expect 1 notices "THIRD-PARTY-NOTICES.md ohne BoringSSL-Revision von swift-crypto ist rot" "THIRD-PARTY-NOTICES.md"

[ "$fails" = 0 ] && echo "test-third-party-notices: ok"
exit "$fails"
