#!/usr/bin/env bash
# WP-ST1: Tests für die Prüfungen der GitHub-CI (scripts/check-test-report.sh, scripts/check-workflows.sh) mit synthetischen Eingaben.
# shellcheck disable=SC2016  # ${{ ... }} in den Workflow-Beispielen bleibt wörtlich
set -euo pipefail
cd "$(dirname "$0")/.."

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
fails=0
ok() { echo "ok   $*"; }
fail() { echo "FAIL $*" >&2; fails=$((fails + 1)); }
# expect <0|1> <Name> <Befehl...>
expect() {
  local want="$1" name="$2" got=0
  shift 2
  "$@" > "$W/out" 2>&1 || got=1
  if [ "$got" = "$want" ]; then ok "$name"; else fail "$name (erwartet $want, war $got)"; sed 's/^/     /' "$W/out" >&2; fi
}
contains() { if grep -qF -- "$1" "$W/out"; then ok "$2"; else fail "$2 (fehlt in der Ausgabe: $1)"; fi; }

# ---- AK-ST1-1: Testprotokoll ----
report() { GITHUB_STEP_SUMMARY="" scripts/check-test-report.sh "$1"; }

# macOS-Format (XCTest) und Linux-Format (swift-corelibs-xctest)
cat > "$W/mac.log" << 'EOF'
Test Case '-[HubKitTests.PostgresTests testReadyOnlyAfterMigration]' passed (0.100 seconds).
/x/DMSOCRToolTests.swift:17: -[HubKitTests.DMSOCRToolTests testScan] : Test skipped - OCR-Test übersprungen: tesseract nicht installiert
Test Case '-[HubKitTests.DMSOCRToolTests testScan]' skipped (0.001 seconds).
	 Executed 2 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.101 (0.102) seconds
EOF
cat > "$W/linux.log" << 'EOF'
Test Case 'PostgresTests.testReadyOnlyAfterMigration' passed (0.1 seconds)
/x/DMSSearchTests.swift:482: DMSSearchTests.testPerf : Test skipped: AK-S1-7 Messlauf übersprungen
Test Case 'DMSSearchTests.testPerf' skipped (0.0 seconds)
	 Executed 2 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.1 (0.1) seconds
EOF
expect 0 "AK-ST1-1 grünes Protokoll (macOS-Format)" report "$W/mac.log"
contains "tesseract nicht installiert" "AK-ST1-1 Übersprungene mit Grund sichtbar (macOS)"
expect 0 "AK-ST1-1 grünes Protokoll (Linux-Format)" report "$W/linux.log"
contains "DMSSearchTests.testPerf" "AK-ST1-1 Übersprungene mit Namen sichtbar (Linux)"

# großes Protokoll wie in der CI: ein früher Treffer darf die Auswertung nicht durch eine abgebrochene Pipe kippen
{ cat "$W/linux.log"; awk 'BEGIN { for (i = 0; i < 20000; i++) printf "Test Case %cHealthTests.testSynthetic%d%c passed (0.1 seconds)\n", 39, i, 39 }'; } > "$W/big.log"
expect 0 "AK-ST1-1 großes Protokoll bleibt grün" report "$W/big.log"

GITHUB_STEP_SUMMARY="$W/summary.md" scripts/check-test-report.sh "$W/linux.log" > "$W/out" 2>&1 || true
if grep -qF "DMSSearchTests.testPerf" "$W/summary.md" 2> /dev/null; then ok "AK-ST1-1 Übersprungene in der Lauf-Zusammenfassung"; else fail "AK-ST1-1 Übersprungene in der Lauf-Zusammenfassung"; fi

# eine einzige Datenbank-Klasse übersprungen, PostgresTests lief: trotzdem rot
{ cat "$W/linux.log"; echo "/x/AuthTestSupport.swift:124: AuthTests.testLogin : Test skipped: Keine Postgres-Datenbank erreichbar"; } > "$W/partial.log"
expect 1 "AK-ST1-1 einzelner Datenbank-Test übersprungen ist rot" report "$W/partial.log"
{ cat "$W/mac.log"; echo "/x/MigrationRoleTests.swift:34: -[HubKitTests.MigrationRoleTests testRoles] : Test skipped - Test-Benutzer darf keine Rollen/Datenbanken anlegen (CREATEROLE und CREATEDB nötig)"; } > "$W/role.log"
expect 1 "AK-ST1-1 fehlende Datenbankrechte sind rot" report "$W/role.log"
# keine Datenbank: alle Postgres-Tests übersprungen, ohne bekannten Begründungstext
cat > "$W/nodb.log" << 'EOF'
Test Case 'PostgresTests.testReadyOnlyAfterMigration' skipped (0.0 seconds)
Test Case 'HealthTests.testHealth' passed (0.1 seconds)
	 Executed 2 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.1 (0.1) seconds
EOF
expect 1 "AK-ST1-1 Lauf ohne Datenbanktests ist rot" report "$W/nodb.log"
grep -v "Executed" "$W/linux.log" > "$W/abort.log"
expect 1 "AK-ST1-1 abgebrochener Lauf (ohne Abschlusszeile) ist rot" report "$W/abort.log"
{ cat "$W/linux.log"; echo "Test Case 'HealthTests.testHealth' failed (0.1 seconds)"; } > "$W/failed.log"
expect 1 "AK-ST1-1 fehlgeschlagener Test ist rot" report "$W/failed.log"
: > "$W/empty.log"
expect 1 "AK-ST1-1 leeres Protokoll ist rot" report "$W/empty.log"
expect 1 "AK-ST1-1 fehlendes Protokoll ist rot" report "$W/none.log"

# Obergrenze für Übersprungene (CI): ein zusätzlicher Skip (Mail, Mehrprozess) ist rot
limit() { GITHUB_STEP_SUMMARY="" LH_MAX_SKIPPED="$1" scripts/check-test-report.sh "$W/linux.log"; }
expect 0 "AK-ST1-1 Übersprungene innerhalb der Obergrenze" limit 1
expect 1 "AK-ST1-1 mehr Übersprungene als erlaubt ist rot" limit 0

# ---- AK-ST1-3: Workflow-Regeln ----
wf() { # wf <Verzeichnis> <zusätzliche Zeile>
  mkdir -p "$W/$1"
  {
    printf '%s\n' 'on: [push, pull_request]' 'permissions:' '  contents: read' 'jobs:' '  a:' '    runs-on: ubuntu-24.04' '    steps:'
    printf '%s\n' '      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1' "$2"
  } > "$W/$1/check.yml"
}
wf good '      - run: echo ok'
wf tag '      - uses: actions/setup-node@v7'
wf secret '      - run: echo ${{ secrets.TOKEN }}'
wf push '      - run: docker push example/image'
wf bpush '      - run: docker buildx build --push .'
wf release '      - run: gh release create v1'
wf write '      - run: echo ok'
sed 's/contents: read/contents: write/' "$W/write/check.yml" > "$W/write/w" && mv "$W/write/w" "$W/write/check.yml"
wf noperm '      - run: echo ok'
grep -v -e '^permissions:' -e 'contents: read' "$W/noperm/check.yml" > "$W/noperm/n" && mv "$W/noperm/n" "$W/noperm/check.yml"
wf target '      - run: echo ok'
sed 's/pull_request]/pull_request_target]/' "$W/target/check.yml" > "$W/target/t" && mv "$W/target/t" "$W/target/check.yml"
wf flow '      - { uses: actions/setup-node@v7 }'
wf flowok '      - { uses: actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1 }'
wf tojson '      - run: echo ${{ toJSON(secrets) }}'
mkdir -p "$W/leer"

expect 0 "AK-ST1-3 erlaubter Workflow" scripts/check-workflows.sh "$W/good"
expect 1 "AK-ST1-3 Action nur auf Tag gepinnt" scripts/check-workflows.sh "$W/tag"
expect 1 "AK-ST1-3 Secret" scripts/check-workflows.sh "$W/secret"
expect 1 "AK-ST1-3 alle Secrets über toJSON" scripts/check-workflows.sh "$W/tojson"
expect 1 "AK-ST1-3 ungepinnte Action in Flow-Schreibweise" scripts/check-workflows.sh "$W/flow"
expect 0 "AK-ST1-3 gepinnte Action in Flow-Schreibweise" scripts/check-workflows.sh "$W/flowok"
expect 1 "AK-ST1-3 Image-Push" scripts/check-workflows.sh "$W/push"
expect 1 "AK-ST1-3 Image-Push über buildx" scripts/check-workflows.sh "$W/bpush"
expect 1 "AK-ST1-3 Release" scripts/check-workflows.sh "$W/release"
expect 1 "AK-ST1-3 Schreibrecht" scripts/check-workflows.sh "$W/write"
expect 1 "AK-ST1-3 ohne permissions-Block" scripts/check-workflows.sh "$W/noperm"
expect 1 "AK-ST1-3 pull_request_target" scripts/check-workflows.sh "$W/target"
expect 1 "AK-ST1-3 keine Workflow-Datei ist rot" scripts/check-workflows.sh "$W/leer"
expect 0 "AK-ST1-3 Workflows dieses Repos" scripts/check-workflows.sh

# ---- WP-PA7 (AK-PA7-1): setup.sh nennt für den Probelauf auf localhost den Port in PUBLIC_URL ----
# Der Passkey ist an die Herkunft (Schema, Name, Port) gebunden; ohne Port in PUBLIC_URL scheitert die Einrichtung im Browser.
setup_dry() { env LH_MODE=3 LH_IMAGE=lab-hub:test "$@" deploy/setup.sh --dry-run --non-interactive; }
expect 0 "AK-PA7-1 setup.sh Trockenlauf localhost" setup_dry LH_DOMAIN=localhost LH_BACKEND_PORT=18480
contains "http://localhost:18480" "AK-PA7-1 localhost: PUBLIC_URL enthält den Port des Backends"
expect 0 "AK-PA7-1 setup.sh Trockenlauf mit Domain hinter TLS-Proxy" setup_dry LH_DOMAIN=hub.example.org LH_HTTPS=yes LH_BACKEND_PORT=18480
contains "https://hub.example.org " "AK-PA7-1 Domain hinter Proxy: PUBLIC_URL ohne Backend-Port"

# ---- WP-PA7 (AK-PA7-1): Secret-Dateien der Compose-Betriebsart sind für den Container-Nutzer (UID 10001) lesbar ----
# Auf Linux bleiben Besitzer und Modus der Host-Datei im Container erhalten; mit 0600 des Host-Nutzers scheitert der Start mit
# "Secret-Datei für DB_PASSWORD nicht lesbar". Das Verzeichnis bleibt 0700 und schützt die Dateien vor anderen Nutzern des Rechners.
mkdir -p "$W/setup-copy"
cp -R deploy "$W/setup-copy/deploy"
rm -rf "$W/setup-copy/deploy/compose/secrets" "$W/setup-copy/.env"
env LH_MODE=3 LH_IMAGE=lab-hub:test LH_DOMAIN=localhost LH_BACKEND_PORT=18480 LH_START=no LH_PROCEED=y "$W/setup-copy/deploy/setup.sh" --non-interactive > "$W/out" 2>&1 || { fail "AK-PA7-1 setup.sh (Kopie) läuft durch"; sed 's/^/     /' "$W/out" >&2; }
# shellcheck disable=SC2012  # ls reicht für den Modus einer Datei
mode() { ls -ld "$1" | cut -c1-10; }
want_mode() { if [ "$(mode "$2")" = "$3" ]; then ok "$1"; else fail "$1 (ist $(mode "$2"), erwartet $3)"; fi; }
want_mode "AK-PA7-1 Secret-Verzeichnis nur für den Besitzer" "$W/setup-copy/deploy/compose/secrets" "drwx------"
for f in lh_db_password lh_secret_key; do want_mode "AK-PA7-1 $f für UID 10001 lesbar" "$W/setup-copy/deploy/compose/secrets/$f" "-rw-r--r--"; done

# ---- WP-ST8: publizierende Workflows (docker.yml, release.yml, deploy-branch.yml) ----
pub() { # pub <Verzeichnis> <Datei> <Auslöser> <Rechte-Zeile auf Job-Ebene> <Schritt>
  mkdir -p "$W/$1"
  printf '%s\n' "on: $3" 'permissions:' '  contents: read' 'jobs:' '  a:' '    runs-on: ubuntu-24.04' '    permissions:' "      $4" '    steps:' "$5" > "$W/$1/$2"
}
LOGIN='      - uses: docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550
        with:
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker push example/image'
pub pubok image-build.yml '[push, pull_request]' 'packages: write' "$LOGIN"
pub relok release.yml '{push: {tags: ["v*"]}}' 'contents: write' '      - run: gh release create v1 --generate-notes'
pub pubsecret image-build.yml '[push]' 'packages: write' '      - run: echo ${{ secrets.NPM_TOKEN }}'
pub pubjson image-build.yml '[push]' 'packages: write' '      - run: echo ${{ toJSON(secrets) }}'
pub pubpr deploy-branch.yml '[push, pull_request]' 'contents: write' '      - run: git push origin deploy'
pub pubscope image-build.yml '[push]' 'issues: write' '      - run: echo ok'
pub pubtop image-build.yml '[push]' 'packages: write' '      - run: echo ok'
sed 's/^  contents: read/  contents: read\n  packages: write/' "$W/pubtop/image-build.yml" > "$W/pubtop/x" && mv "$W/pubtop/x" "$W/pubtop/image-build.yml"
pub pubother build.yml '[push]' 'packages: write' "$LOGIN"
expect 0 "AK-ST8 Image-Push mit GITHUB_TOKEN und packages: write auf Job-Ebene" scripts/check-workflows.sh "$W/pubok"
expect 0 "AK-ST8 Release mit contents: write auf Job-Ebene" scripts/check-workflows.sh "$W/relok"
expect 1 "AK-ST8 anderes Secret als GITHUB_TOKEN" scripts/check-workflows.sh "$W/pubsecret"
expect 1 "AK-ST8 alle Secrets über toJSON" scripts/check-workflows.sh "$W/pubjson"
expect 1 "AK-ST8 contents: write mit Auslöser pull_request" scripts/check-workflows.sh "$W/pubpr"
expect 1 "AK-ST8 Schreibrecht außer contents/packages" scripts/check-workflows.sh "$W/pubscope"
expect 1 "AK-ST8 Schreibrecht auf oberster Ebene" scripts/check-workflows.sh "$W/pubtop"
expect 1 "AK-ST8 Push nur in den benannten publizierenden Workflows" scripts/check-workflows.sh "$W/pubother"
pub nightok nightly.yml '[workflow_dispatch]' 'actions: write' '      - run: echo ${{ github.token }}'
pub nightbad nightly.yml '[workflow_dispatch]' 'contents: write' '      - run: echo ok'
expect 0 "nightly may start workflows" scripts/check-workflows.sh "$W/nightok"
expect 1 "nightly may not write contents" scripts/check-workflows.sh "$W/nightbad"

# ---- WP-ST8: Inhalt des Deploy-Branches ----
expect 0 "AK-ST8 Deploy-Inhalt exportieren" env LH_DEPLOY_SRC=HEAD scripts/sync-deploy-branch.sh --export "$W/deploy-export"
for f in deploy/setup.sh deploy/settings.sh deploy/update.sh .env.example deploy/swarm/stack.yaml docs/DEPLOYMENT.md README.md .gitignore; do
  if [ -e "$W/deploy-export/$f" ]; then ok "AK-ST8 Deploy-Inhalt enthält $f"; else fail "AK-ST8 Deploy-Inhalt ohne $f"; fi
done
if [ -e "$W/deploy-export/backend" ] || [ -e "$W/deploy-export/pwa" ]; then fail "AK-ST8 Deploy-Inhalt enthält Quellcode"; else ok "AK-ST8 Deploy-Inhalt ohne Quellcode"; fi

# ---- WP-ST8: settings.sh (ohne Docker, auf einer Kopie) ----
mkdir -p "$W/settings"
cp -R deploy "$W/settings/deploy"
rm -rf "$W/settings/deploy/compose/secrets" "$W/settings/.env"
env LH_MODE=3 LH_IMAGE=lab-hub:test LH_DOMAIN=localhost LH_BACKEND_PORT=18480 LH_START=no LH_PROCEED=y "$W/settings/deploy/setup.sh" --non-interactive > "$W/out" 2>&1 || fail "AK-ST8 setup.sh (Kopie für settings.sh)"
S="$W/settings/deploy/settings.sh"
expect 0 "AK-ST8 settings.sh --check auf frischer Einrichtung" "$S" --check
expect 0 "AK-ST8 settings.sh --show" "$S" --show
contains "lh_secret_key" "AK-ST8 --show nennt die Secrets"
if grep -qF -- "$(cat "$W/settings/deploy/compose/secrets/lh_secret_key")" "$W/out"; then fail "AK-ST8 --show zeigt den Schlüssel"; else ok "AK-ST8 --show zeigt keinen Schlüssel"; fi
expect 1 "AK-ST8 Passwort in .env abgelehnt" "$S" --set DB_PASSWORD=geheim
expect 1 "AK-ST8 SECRET_KEY in .env abgelehnt" "$S" --set SECRET_KEY=geheim
expect 1 "AK-ST8 unbekannte Einstellung abgelehnt" "$S" --set FOO_BAR=1
expect 1 "AK-ST8 Image nur über update.sh" "$S" --set LABHUB_IMAGE=x:y
expect 1 "AK-ST8 Wert mit Shell-Zeichen abgelehnt" "$S" --set TRUSTED_PROXIES='$(id)'
expect 1 "AK-ST8 Wahrheitswert geprüft" "$S" --set DMS_OCR_ENABLED=vielleicht
expect 1 "AK-ST8 Passkey-Domain geschützt" "$S" --set WEBAUTHN_RP_ID=other.example.org
cp "$W/settings/.env" "$W/env.before"
expect 0 "AK-ST8 Trockenlauf" "$S" --set DMS_OCR_ENABLED=false --dry-run
if cmp -s "$W/env.before" "$W/settings/.env"; then ok "AK-ST8 Trockenlauf schreibt nichts"; else fail "AK-ST8 Trockenlauf hat .env geändert"; fi
expect 0 "AK-ST8 Einstellungen setzen" "$S" --set DMS_OCR_ENABLED=false --set TRUSTED_PROXIES=10.0.0.0/24 --setup-token new
if grep -qx 'DMS_OCR_ENABLED=false' "$W/settings/.env" && grep -qx 'TRUSTED_PROXIES=10.0.0.0/24' "$W/settings/.env"; then ok "AK-ST8 Werte in .env"; else fail "AK-ST8 Werte fehlen in .env"; fi
contains "Einrichtungs-Token (nur jetzt sichtbar" "AK-ST8 Einrichtungs-Token einmal angezeigt"
want_mode "AK-ST8 .env bleibt 0600" "$W/settings/.env" "-rw-------"
expect 0 "AK-ST8 Einstellung entfernen" "$S" --unset TRUSTED_PROXIES --setup-token off
if grep -q '^TRUSTED_PROXIES=\|^SETUP_TOKEN=' "$W/settings/.env"; then fail "AK-ST8 --unset/--setup-token off"; else ok "AK-ST8 --unset/--setup-token off"; fi
printf 'DB_PASSWORD=klartext\n' >> "$W/settings/.env"
expect 1 "AK-ST8 --check findet Klartext-Passwort in .env" "$S" --check

# ---- Karte 72787880: ein falsch eingestellter S3-Speicher darf nicht als Erfolg durchgehen (docker und curl sind Ersatz) ----
mkdir -p "$W/s3bin" "$W/s3"
cp -R deploy "$W/s3/deploy"
rm -rf "$W/s3/deploy/compose/secrets" "$W/s3/.env"
printf key > "$W/s3key"
env LH_MODE=3 LH_IMAGE=lab-hub:test LH_DOMAIN=localhost LH_OBJECT_STORE=s3 LH_S3_ENDPOINT=http://s3.invalid LH_S3_BUCKET=b \
  LH_S3_ACCESS_KEY_FILE="$W/s3key" LH_S3_SECRET_KEY_FILE="$W/s3key" LH_START=no LH_PROCEED=y "$W/s3/deploy/setup.sh" --non-interactive > "$W/out" 2>&1 || fail "72787880 setup.sh mit s3"
cat > "$W/s3bin/docker" << 'EOS'
#!/usr/bin/env bash
case "$*" in
  *" ps -q backend") echo backend-1 ;;
  *storage-check) echo "$STUB_STORAGE_CHECK"; case "$STUB_STORAGE_CHECK" in *Ordnung*) ;; *) exit 1 ;; esac ;;
esac
EOS
printf '#!/bin/sh\nexit 0\n' > "$W/s3bin/curl"
chmod +x "$W/s3bin/docker" "$W/s3bin/curl"
s3_settings() { env PATH="$W/s3bin:$PATH" STUB_STORAGE_CHECK="$1" "$W/s3/deploy/settings.sh" "${@:2}"; }
expect 1 "72787880 --apply scheitert bei kaputtem S3-Speicher" s3_settings "storage-check: Zugriff verweigert" --apply
contains "storage-check: Zugriff verweigert" "72787880 --apply nennt die Ursache"
expect 1 "72787880 --check scheitert bei kaputtem S3-Speicher" s3_settings "storage-check: Zugriff verweigert" --check
expect 0 "72787880 --apply mit funktionierendem Speicher" s3_settings "storage-check: Objektspeicher ist in Ordnung." --apply
expect 0 "72787880 --apply mit älterem Image ohne storage-check" s3_settings "Unknown command" --apply
s3_update() { env PATH="$W/s3bin:$PATH" STUB_STORAGE_CHECK="$1" "$W/s3/deploy/update.sh" --yes --skip-backup-check; }
expect 1 "72787880 update.sh scheitert bei kaputtem S3-Speicher" s3_update "storage-check: Zugriff verweigert"
contains "storage-check: Zugriff verweigert" "72787880 update.sh nennt die Ursache"
expect 0 "72787880 update.sh mit funktionierendem Speicher" s3_update "storage-check: Objektspeicher ist in Ordnung."

# ---- Karte 3ADDF454: keine Doppel-Läufe (push nur auf main, PR-Läufe brechen den Vorgänger ab) ----
code=$(sed 's/^[[:space:]]*#.*$//' .github/workflows/ci.yml)
# Karte 19549773 (CI-Lärm 5.12.): Entwurfs-PRs überspringen jeden Job, „Ready for review“ startet den Lauf
if grep -Eq '^    types: \[.*ready_for_review' <<< "$code"; then ok "19549773 ci.yml: ready_for_review starts the run"; else fail "19549773 ci.yml: pull_request without ready_for_review"; fi
level_block=$(awk '/^  level:/ { p = 1; next } p && /^  [^ ]/ { p = 0 } p' <<< "$code")
if grep -q 'pull_request.draft' <<< "$level_block"; then ok "19549773 ci.yml: drafts skip the level job and with it every job"; else fail "19549773 ci.yml: level job runs on drafts"; fi
push_block=$(awk '/^  push:/ { p = 1; next } p && /^  [^ ]/ { p = 0 } p' <<< "$code") # erst ganz lesen: grep in der Pipe gäbe manchmal SIGPIPE
if grep -qx '    branches: \[main\]' <<< "$push_block"; then ok "3ADDF454 ci.yml: push nur auf main"; else fail "3ADDF454 ci.yml: push nicht auf main begrenzt"; fi
if grep -q '^concurrency:' <<< "$code" && grep -qF "cancel-in-progress: \${{ github.event_name == 'pull_request' }}" <<< "$code"; then ok "3ADDF454 ci.yml: PR-Läufe mit concurrency"; else fail "3ADDF454 ci.yml: concurrency fehlt"; fi
# the called workflows have no trigger of their own, otherwise they would run twice and past the level
for f in image-build.yml docker.yml bridge.yml dms-ocr-failure.yml; do
  triggers=$(awk '/^on:/ { p = 1; next } p && /^[^ ]/ { p = 0 } p && /^  [^ ]/' ".github/workflows/$f")
  if [ "$triggers" = "  workflow_call:" ] && grep -qF "uses: ./.github/workflows/$f" .github/workflows/ci.yml; then ok "$f runs only from ci.yml"; else fail "$f has own triggers or is not called by ci.yml"; fi
done
# Karte 19549773 and Lino 25.12.2026: the only schedule is the nightly full run; no macOS runners (Actions budget)
schedules=$(grep -lE '^[[:space:]]*schedule:' .github/workflows/*.yml || true)
if [ "$schedules" = .github/workflows/nightly.yml ] && ! grep -Eq '^[[:space:]]*(runs-on:.*macos|- macos)' .github/workflows/*.yml; then ok "19549773 only nightly is scheduled, no macOS runners"; else fail "19549773 schedule outside nightly.yml or macOS runner"; fi

# ---- Karte 3ADDF454: ein roter Test steht am Ende von ci-backend.sh, nicht nur tausende Zeilen weiter oben (CI 2.12.) ----
# docker ist hier ein Ersatz, der nur den Testlauf nachstellt; alles danach läuft wie echt durch das Skript.
mkdir -p "$W/bin"
cat > "$W/bin/docker" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  run) case "$*" in *"swift test"*)
      echo "/x/ExtractionRedosTests.swift:66: error: ExtractionRedosTests.testSlow : XCTAssertLessThan failed"
      echo "Test Case 'ExtractionRedosTests.testSlow' failed (4.7 seconds)"
      echo "Test Case 'PostgresTests.testReady' passed (0.1 seconds)"
      echo "	 Executed 2 tests, with 1 failure (0 unexpected) in 4.8 (4.8) seconds" ;;
    esac ;;
  create) echo helper ;;
esac
EOF
chmod +x "$W/bin/docker"
backend_stub() { env LH_TEST_S3_ENDPOINT=http://stub.invalid LH_TEST_SFTP_HOST=stub.invalid PATH="$W/bin:$PATH" GITHUB_ACTIONS=true GITHUB_STEP_SUMMARY="" LH_CI_TEST_LOG="$W/backend.log" scripts/ci-backend.sh; }
expect 1 "3ADDF454 roter Test macht ci-backend rot" backend_stub
tail -n 5 "$W/out" > "$W/tail"; cp "$W/tail" "$W/out"
contains "ci-backend: ROT" "3ADDF454 letzte Zeilen nennen, dass der Lauf rot ist"
contains "::error::/x/ExtractionRedosTests.swift:66: error: ExtractionRedosTests.testSlow" "3ADDF454 letzte Zeilen nennen den roten Test (Annotation)"

# ---- Card 6CCF18D4: split CI runs must still cover everything ----
# A shard without PostgresTests names its own database proof.
printf '%s\n' "Test Case 'AuthTests.testLogin' passed (0.1 seconds)" "	 Executed 1 tests, with 0 failures (0 unexpected) in 0.1 (0.1) seconds" > "$W/shard.log"
proof() { GITHUB_STEP_SUMMARY="" LH_DB_PROOF="$1" scripts/check-test-report.sh "$W/shard.log"; }
expect 0 "6CCF18D4 shard with its own database proof is green" proof AuthTests
expect 1 "6CCF18D4 shard whose database proof did not run is red" proof PostgresTests
# ci-backend.sh hands the shard expression to `swift test --skip`
sed 's/^  run) case/  run) printf "%s " "$@" > "$LH_STUB_ARGS"; case/' "$W/bin/docker" > "$W/bin/docker.new" && mv "$W/bin/docker.new" "$W/bin/docker"
chmod +x "$W/bin/docker"
LH_STUB_ARGS="$W/args" LH_CI_TEST_SKIP='Invoice|Auth' backend_stub > "$W/skip.out" 2>&1 || true
cp "$W/args" "$W/out"
contains '--skip "$2"' "6CCF18D4 ci-backend passes a skip expression to swift test"
contains 'Invoice|Auth' "6CCF18D4 ci-backend passes the shard expression"
cp "$W/skip.out" "$W/out"
if grep -qE 'veraPDF|E-Rechnung' "$W/out"; then fail "6CCF18D4 shard without render tests runs no PDF/XML validator"; else ok "6CCF18D4 shard without render tests runs no PDF/XML validator"; fi
# the three backend shards are one partition: A / B without A / everything without A and B
for line in 'shard: [first, second, third]' \
  'LH_CI_TEST_FILTER: ${{ matrix.shard == '\''first'\'' && env.SHARD_FIRST || matrix.shard == '\''second'\'' && env.SHARD_SECOND || '\'''\'' }}' \
  'LH_CI_TEST_SKIP: ${{ matrix.shard == '\''second'\'' && env.SHARD_FIRST || matrix.shard == '\''third'\'' && format('\''{0}|{1}'\'', env.SHARD_FIRST, env.SHARD_SECOND) || '\'''\'' }}'; do
  if grep -qF -- "$line" .github/workflows/ci.yml; then ok "6CCF18D4 ci.yml: $line"; else fail "6CCF18D4 ci.yml lacks: $line"; fi
done
if grep -qF -- '--shard=${{ matrix.shard }}/2' .github/workflows/ci.yml && grep -qF 'shard: [1, 2]' .github/workflows/ci.yml; then ok "6CCF18D4 mock E2E runs both halves"; else fail "6CCF18D4 mock E2E shards incomplete"; fi
# docker.yml: the takeover smoke runs on a runner that did a mode 1 smoke before
takeover_if="$(grep -A1 -E "name: Smoke-Test Übernahme" .github/workflows/docker.yml | sed -n 's/^ *if: //p')"
if [ "$takeover_if" = "matrix.suite == 'swarm' && matrix.part == 'db'" ]; then ok "6CCF18D4 takeover smoke follows a mode 1 smoke"; else fail "6CCF18D4 takeover smoke is not behind a mode 1 smoke: $takeover_if"; fi
# every smoke suite runs on its architecture, the parted ones in all their parts
for want in 'amd64 swarm, part: update' 'amd64 swarm, part: rollback' 'amd64 swarm, part: db' \
  'amd64 cluster, part: update' 'amd64 cluster, part: rollback' 'amd64 cluster, part: db' 'amd64 pinned' 'amd64 defaults' 'amd64 rest' \
  'arm64 swarm, part: update' 'arm64 swarm, part: rollback' 'arm64 swarm, part: db' 'arm64 rest'; do
  if grep -qF "pair: linux-${want%% *}, suite: ${want#* } }" .github/workflows/docker.yml; then ok "6CCF18D4 docker.yml runs $want"; else fail "6CCF18D4 docker.yml lacks $want"; fi
done
# the parts of the swarm smoke are one partition of the full run: the real dispatcher with its sections replaced by their names
smoke_parts() { # PART
  PATH='' "$BASH" -c "$(awk '/^(smoke_swarm|swarm_db)\(\) \{/,/^\}/' scripts/deploy-smoke.sh)"'
    say() { :; }; for f in swarm_setup swarm_update swarm_rollback smoke_backup_service smoke_db_operations; do eval "$f() { echo -n \"$f \"; }"; done
    PART="$1"; smoke_swarm' _ "$1"
}
while read -r part sections; do
  got="$(smoke_parts "$part" 2>&1 || true)"
  if [ "$got" = "$sections " ]; then ok "deploy-smoke part $part runs: $sections"; else fail "deploy-smoke part $part runs: $got (want $sections)"; fi
done << 'EOS'
all swarm_setup swarm_update swarm_rollback smoke_db_operations
update swarm_setup swarm_update
rollback swarm_setup swarm_rollback
db swarm_setup smoke_backup_service smoke_db_operations
EOS
expect 1 "deploy-smoke rejects an unknown part" env LH_SMOKE_PART=nothing scripts/deploy-smoke.sh lab-hub:none --mode 1
if grep -qF -- '-e LH_SMOKE_PART=' scripts/e2e-swarm-cluster.sh; then ok "e2e-swarm-cluster hands the part to the smoke"; else fail "e2e-swarm-cluster drops the part"; fi
# dms-ocr-failure.yml: every flow and its pictures belong to exactly one of the halves in the matrix
halves="$(awk '/^      - (name:|uses:)/ { if (step != "") print step "|" cond; step = ""; cond = "" }
  /^      - name: (E2E|Keep)/ { step = $0 } /^        if: / { cond = $0 } END { if (step != "") print step "|" cond }' .github/workflows/dms-ocr-failure.yml)"
unassigned="$(grep -vE '\|        if: matrix\.shard == [12]( &&|$)' <<< "$halves" || true)"
if grep -qF 'shard: [1, 2]' .github/workflows/dms-ocr-failure.yml && [ -n "$halves" ] && [ -z "$unassigned" ]; then ok "Backend E2E: every flow runs in one half"; else fail "Backend E2E: flows without a half: $unassigned"; fi
# an image job never builds an image itself
if grep -Eq '^ +file: Dockerfile|build-push-action' .github/workflows/docker.yml .github/workflows/dms-ocr-failure.yml; then fail "a test job builds the image again"; else ok "the test jobs take the images built once"; fi

# ---- Card C60FB99A: the PWA is built once per run, all images ship the same files ----
mkdir -p "$W/pwa-a/_app" "$W/pwa-b/_app" "$W/pwa-empty"
echo page | tee "$W/pwa-a/index.html" > "$W/pwa-b/index.html"
echo one | tee "$W/pwa-a/_app/app.A.js" > "$W/pwa-b/_app/app.A.js"
if scripts/check-pwa-files.sh "$W/pwa-a" "$W/pwa-b" >/dev/null 2>&1; then ok "C60FB99A same PWA files pass"; else fail "C60FB99A same PWA files rejected"; fi
mv "$W/pwa-b/_app/app.A.js" "$W/pwa-b/_app/app.B.js"
if scripts/check-pwa-files.sh "$W/pwa-a" "$W/pwa-b" >/dev/null 2>&1; then fail "C60FB99A other file name passes"; else ok "C60FB99A other file name is red"; fi
if scripts/check-pwa-files.sh "$W/pwa-empty" "$W/pwa-empty" >/dev/null 2>&1; then fail "C60FB99A missing PWA passes"; else ok "C60FB99A missing PWA is red"; fi
backend_builds=$(grep -cE '^ +file: Dockerfile$' .github/workflows/image-build.yml)
given=$(grep -cF 'build-contexts: pwa-files=${{ runner.temp }}/pwa-files' .github/workflows/image-build.yml || true)
if [ "$backend_builds" -ge 3 ] && [ "$given" = "$((backend_builds - 1))" ]; then ok "C60FB99A every backend image takes the PWA files built once"; else fail "C60FB99A a backend image builds its own PWA ($given of $((backend_builds - 1)))"; fi

# Card C60FB99A: the swarm smoke loads the page and its files through every replica. Two fake replicas behind one address, each
# request goes to the next one: the same files are green, files of another build are red.
cat > "$W/replicas.py" <<'PY'
import http.server, itertools, os, sys
turn = itertools.cycle(sys.argv[2:])
class Replica(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = os.path.join(next(turn), self.path.lstrip('/') or 'index.html')
        found = os.path.isfile(path)
        self.send_response(200 if found else 404)
        self.end_headers()
        if found:
            self.wfile.write(open(path, 'rb').read())
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(('127.0.0.1', 0), Replica)
open(sys.argv[1], 'w').write(str(server.server_port))
server.serve_forever()
PY
for r in a b c; do
  n=A; [ "$r" != c ] || n=B
  mkdir -p "$W/replica-$r/_app/immutable/entry"
  for f in app start; do echo "$f" > "$W/replica-$r/_app/immutable/entry/$f.$n.js"; done
  printf '<html><link href="/_app/immutable/entry/app.%s.js"><script>import("/_app/immutable/entry/start.%s.js")</script></html>\n' "$n" "$n" > "$W/replica-$r/index.html"
done
start_files() { # DIR DIR: result of the check against two replicas
  local pid rc=0
  rm -f "$W/port"; python3 "$W/replicas.py" "$W/port" "$@" & pid=$!
  for _ in $(seq 1 50); do [ -s "$W/port" ] && break; sleep 0.1; done
  scripts/check-start-files.sh "http://127.0.0.1:$(cat "$W/port")" 5 >/dev/null 2>&1 || rc=$?
  kill "$pid"; wait "$pid" 2>/dev/null || true
  return "$rc"
}
if start_files "$W/replica-a" "$W/replica-b"; then ok "C60FB99A start files of two equal replicas pass"; else fail "C60FB99A start files of two equal replicas rejected"; fi
rc=0; start_files "$W/replica-a" "$W/replica-c" || rc=$?
if [ "$rc" = 1 ]; then ok "C60FB99A start files of two different replicas are red"; else fail "C60FB99A start files of two different replicas: exit $rc"; fi
if grep -q 'scripts/check-start-files\.sh "\$BASE"' scripts/deploy-smoke.sh; then ok "C60FB99A the swarm smoke loads the start files"; else fail "C60FB99A the swarm smoke does not load the start files"; fi

# ---- Card A126305D: an E2E that CI no longer runs must not go unnoticed ----
# Executed = the `run:` commands of the workflows, the npm E2E commands and scripts/*.sh they call, and so on.
# Comments, path filters and docs are no call. Every gated spec and every scripts/e2e-*.sh is executed or listed below.
# Limit: a condition inside a called script is not evaluated (except E2E_PWA for the scan spec).
e2e_exceptions="pwa/e2e/device-login.spec.ts by hand: npm run test:e2e:devices
pwa/e2e/dms.spec.ts by hand: npm run test:e2e:dms and test:e2e:stack
pwa/e2e/stack-restart.spec.ts by hand: npm run test:e2e:stack-restart
pwa/e2e/dms-import.spec.ts by hand: runs in scripts/e2e-paperless-pwa.sh
scripts/e2e-paperless-import.sh by hand: mandatory cases in AGENTS.md
scripts/e2e-paperless-pwa.sh by hand: mandatory cases in AGENTS.md"
run_commands() {
  awk '
    { match($0, /^ */); ind = RLENGTH }
    block && NF && ind <= col { block = 0 }
    block { if ($0 !~ /^ *#/) print; next }
    /^ *(- )?run:/ { col = index($0, "run:") - 1; v = $0; sub(/^ *(- )?run: */, "", v); if (v ~ /^[|>]/) block = 1; else print v }
  ' "$@"
}
e2e_executed() { # root
  local root="$1" direct all seen=" " f name more=1
  direct="$(run_commands "$root"/.github/workflows/*.yml)"
  all="$direct"
  while [ "$more" = 1 ]; do
    more=0
    # shellcheck disable=SC2013 # npm script names are single words
    for name in $(grep -o 'test:e2e[a-z:-]*' <<< "$all" | sort -u); do
      case "$seen" in *" $name "*) continue ;; esac
      seen="$seen$name "; more=1
      all="$all
$(grep -F "\"$name\":" "$root/pwa/package.json")"
    done
    for f in "$root"/scripts/*.sh; do
      name="$(basename "$f")"
      # this file only talks about the other scripts
      case "$seen$name" in *" $name "*|*test-ci-gates.sh) continue ;; esac
      grep -qF "$name" <<< "$all" || continue
      seen="$seen$name "; more=1
      # the default spec of a shared setup only runs when a workflow calls that script itself, not through a wrapper
      if grep -qF "$name" <<< "$direct"; then
        all="$all
$(grep -v '^[[:space:]]*#' "$f")"
      else
        all="$all
$(grep -v '^[[:space:]]*#' "$f" | sed 's/\${E2E_SPEC:-[^}]*}//')"
      fi
    done
  done
  printf '%s\n' "$all"
  printf 'called: %s\n' "$seen"
}
e2e_orphans() { # root
  local root="$1" executed f rel name orphans=0
  executed="$(e2e_executed "$root")"
  for f in "$root"/pwa/e2e/*.spec.ts "$root"/scripts/e2e-*.sh; do
    rel="${f#"$root"/}"; name="$(basename "$f")"
    if grep -q "^$rel " <<< "$e2e_exceptions"; then continue; fi
    case "$rel" in
      *.spec.ts)
        grep -q 'test\.skip(' "$f" || continue
        if [ "$name" = scan.spec.ts ] && ! grep -q 'E2E_PWA=1 .*e2e-scan-bridge-sane\.sh' <<< "$executed"; then :
        elif grep -qF "e2e/$name" <<< "$executed"; then continue; fi ;;
      *)
        grep -q "^called:.* $name " <<< "$executed" && continue ;;
    esac
    echo "not run by CI: $rel"; orphans=1
  done
  return "$orphans"
}
expect 0 "A126305D every gated E2E is run by CI or listed as manual" e2e_orphans .
# Counter-check: drop one CI call from a copy, the check has to name what no longer runs.
without_call() { # workflow, sed pattern of the call
  rm -rf "$W/repo"; mkdir -p "$W/repo/.github" "$W/repo/pwa"
  cp -R .github/workflows "$W/repo/.github/"; cp -R scripts "$W/repo/"; cp -R pwa/e2e pwa/package.json "$W/repo/pwa/"
  sed "/$2/d" ".github/workflows/$1" > "$W/repo/.github/workflows/$1"
  e2e_orphans "$W/repo"
}
while read -r workflow call missing; do
  expect 1 "A126305D without $call in $workflow the check is red" without_call "$workflow" "$call"
  contains "not run by CI: $missing" "A126305D ... and names $missing"
done << 'EOF'
dms-ocr-failure.yml run:.*e2e-start\.sh pwa/e2e/start.spec.ts
dms-ocr-failure.yml run:.*e2e-backup\.sh pwa/e2e/backup.spec.ts
dms-ocr-failure.yml run:.*e2e-dms-ocr-failure\.sh pwa/e2e/dms-ocr-failure.spec.ts
dms-ocr-failure.yml run:.*e2e-dms-views-bulk\.sh scripts/e2e-dms-views-bulk.sh
dms-ocr-failure.yml run:.*e2e-dms-mail\.sh pwa/e2e/dms-mail.spec.ts
dms-ocr-failure.yml run:.*e2e-dms-mail-rules\.sh pwa/e2e/dms-mail-rules.spec.ts
bridge.yml E2E_PWA=1.*e2e-scan-bridge-sane\.sh pwa/e2e/scan.spec.ts
docker.yml scripts\/e2e-invoice-stack\.sh.* scripts/e2e-invoice-stack.sh
EOF

if [ "$fails" != 0 ]; then echo "test-ci-gates: $fails Fehler" >&2; exit 1; fi
echo "test-ci-gates: ok"
