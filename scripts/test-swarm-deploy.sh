#!/usr/bin/env bash
# Karte 612327B0: Deploy wie Todolino. Prüft ohne Docker (falsches `docker`): Aufbau deploy/swarm/, nur Passwörter und
# Schlüssel als Secret, alte Befehle laufen mit Hinweis weiter, update.sh übernimmt den Bestand aus deploy/.env.
# Der echte Lauf im Wegwerf-Swarm steht in scripts/deploy-smoke.sh.   Aufruf: scripts/test-swarm-deploy.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FEHL $*"; fail=1; }
has() { if grep -qF -- "$2" <<< "$1"; then ok "$3"; else bad "$3"; sed 's/^/     /' <<< "$1" | tail -n 15; fi; }
line() { if grep -qxF -- "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3 (Zeile $2 fehlt)"; fi; }

# ---- Aufbau wie Todolino ----
for f in deploy/swarm/setup.sh deploy/swarm/update.sh deploy/swarm/settings.sh scripts/swarm-deploy.sh; do
  if [ -x "$ROOT/$f" ]; then ok "vorhanden und ausführbar: $f"; else bad "fehlt: $f"; fi
done
for f in lib.sh lock.sh secrets.sh placement.sh changes.sh healthcheck.sh stack.yaml stack.db.yaml stack.pinned.yaml stack.env.example config-extra.tsv config-help.tsv; do
  if [ -f "$ROOT/deploy/swarm/$f" ]; then ok "vorhanden: deploy/swarm/$f"; else bad "fehlt: deploy/swarm/$f"; fi
done
for o in --env-file --tag --stack --dry-run --force --yes; do
  if grep -qF -- "$o" "$ROOT/deploy/swarm/update.sh" 2>/dev/null; then ok "update.sh kennt $o"; else bad "update.sh ohne $o"; fi
done
for o in --env-file --answers-file --non-interactive --reconfigure --stack --tag --swarm-init --skip-checks --no-deploy --dry-run --yes; do
  if grep -qF -- "$o)" "$ROOT/deploy/swarm/setup.sh" 2>/dev/null; then ok "setup.sh kennt $o"; else bad "setup.sh ohne $o"; fi
done

# stack.pinned.yaml wiederholt drei Blöcke aus stack.yaml (Anker reichen nicht über Dateigrenzen).
block() { awk -v k="$2:" '$1==k && /^x-/ {on=1; print; next} on && /^[^ ]/ {on=0} on && !/^[[:space:]]*#/' "$1"; }
for b in x-database x-backend x-backend-deploy; do
  a="$(block "$ROOT/deploy/swarm/stack.yaml" "$b")"; c="$(block "$ROOT/deploy/swarm/stack.pinned.yaml" "$b")"
  if [ -n "$a" ] && [ "$a" = "$c" ]; then ok "stack.pinned.yaml: $b wie in stack.yaml"; else bad "stack.pinned.yaml: $b weicht von stack.yaml ab"; fi
done

# `… | head -n 1` bricht unter pipefail ab, wenn mehr als eine Zeile kommt (SIGPIPE): update.sh endete so stumm.
# Mit sehr vielen Treffern passiert es sicher statt nur manchmal.
mkdir -p "$T/big"
# shellcheck disable=SC2016 # die Zeile steht wörtlich so in stack.yaml
for _ in $(seq 20000); do echo '    image: ${LABHUB_IMAGE_REPO:-registry.example.org/hub}:x'; done > "$T/big/stack.yaml"
# shellcheck disable=SC2016
got="$(bash -c 'set -euo pipefail; SCRIPT_DIR="$1"; . "$2/deploy/swarm/lib.sh"; b="$(stack_image_base)"; echo "$b"' _ "$T/big" "$ROOT" || true)"
if [ "$got" = registry.example.org/hub ]; then ok "Image-Name lesen übersteht viele Treffer"; else bad "Image-Name lesen bricht bei vielen Treffern ab"; fi

# ---- Arbeitskopie wie auf dem Server (Deploy-Branch) ----
fresh() { rm -rf "$T/w"; mkdir -p "$T/w"; cp -R "$ROOT/deploy" "$ROOT/scripts" "$T/w/"; rm -rf "$T/w/deploy/.env" "$T/w/deploy/swarm/stack.env" "$T/w/deploy/compose/secrets"; }

# Falsches docker: merkt sich Aufrufe und angelegte Secrets (Wert aus stdin).
mkdir -p "$T/bin"
cat > "$T/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
case "$1 $2" in
  "secret inspect") [ -f "$FAKE/secrets/$3" ] ;;
  "secret create") cat > "$FAKE/secrets/$3" ;;
  "info --format") case "$3" in *LocalNodeState*) echo active ;; *ControlAvailable*) echo true ;; *NodeID*) echo node1 ;; esac ;;
  "service inspect") exit 1 ;;
  "service ls"|"service ps") : ;;
  "config inspect") exit 1 ;;
  *) exit 0 ;;
esac
DOCKER
chmod +x "$T/bin/docker"
fake_reset() { rm -rf "$T/fake"; mkdir -p "$T/fake/secrets"; : > "$T/fake/calls"; }
run() { FAKE="$T/fake" PATH="$T/bin:$PATH" "$@" 2>&1; }

# ---- Ersteinrichtung mit Standardwerten (nichts anlegen, nur Env-Datei und Secrets) ----
fresh; fake_reset
out="$(run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 || true)"
E="$T/w/deploy/swarm/stack.env"
line "$E" LABHUB_STACK=labhub "Standard: Stack labhub"
line "$E" LABHUB_IMAGE_TAG=abc1234 "Image-Tag in der Env-Datei"
line "$E" BACKEND_PORT=8080 "Standard: Port 8080"
line "$E" DB_IN_STACK=true "Standard: PostgreSQL im Stack"
line "$E" DB_PASSWORD_SECRET=labhub_db_password "Env-Datei nennt nur den Secret-Namen"
for s in labhub_db_password labhub_secret_key labhub_setup_token; do
  if [ -s "$T/fake/secrets/$s" ]; then ok "Secret angelegt: $s"; else bad "Secret fehlt: $s"; echo "$out" | tail -n 15; continue; fi
  if grep -qF -- "$(cat "$T/fake/secrets/$s")" "$E"; then bad "Wert von $s steht in der Env-Datei"; else ok "Wert von $s nicht in der Env-Datei"; fi
done
if [ "$(ls "$T/fake/secrets" 2>/dev/null | wc -l | tr -d ' ')" = 3 ]; then ok "nur Passwörter und Schlüssel sind Secrets"; else bad "Secrets: $(ls "$T/fake/secrets" | tr '\n' ' ')"; fi
if grep -Eq '^[A-Z0-9_]*(PASSWORD|SECRET_KEY|SETUP_TOKEN)=' "$E" 2>/dev/null; then bad "Klartext-Geheimnis in stack.env"; else ok "kein Klartext-Geheimnis in stack.env"; fi

# Eigenes Image-Verzeichnis (eigene Registry, CI-Bau) muss in der Env-Datei landen, sonst zieht der Stack das Standard-Image.
fresh; fake_reset
run env SETUP_LABHUB_IMAGE_REPO=registry.example.org/hub "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 >/dev/null || true
line "$E" LABHUB_IMAGE_REPO=registry.example.org/hub "eigenes Image-Verzeichnis in der Env-Datei"
run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks >/dev/null || true
if [ "$(grep -c '^LABHUB_IMAGE_REPO=registry.example.org/hub$' "$E")" = 1 ]; then ok "zweiter Lauf behält es genau einmal"; else bad "zweiter Lauf: $(grep LABHUB_IMAGE_REPO "$E")"; fi
fresh; fake_reset
run env LH_MODE=1 LH_IMAGE=labhub-ci:smoke LH_START=no "$T/w/deploy/setup.sh" --non-interactive >/dev/null || true
line "$E" LABHUB_IMAGE_REPO=labhub-ci "alter Befehl mit LH_IMAGE: Image-Verzeichnis übernommen"
line "$E" LABHUB_IMAGE_TAG=smoke "alter Befehl mit LH_IMAGE: Tag übernommen"

# ---- Bestand: update.sh übernimmt deploy/.env ----
legacy() { # MODE
  cat > "$T/w/deploy/.env" <<ENV
# Von deploy/setup.sh erzeugt.
LABHUB_MODE=$1
LABHUB_STACK=hubalt
LABHUB_IMAGE=ghcr.io/magicalwig34653/lab-hub:e5416af
LABHUB_WORKER_IMAGE=ghcr.io/magicalwig34653/lab-hub:e5416af-worker
PUBLIC_URL=https://hub.example.org
WEBAUTHN_RP_ID=hub.example.org
BACKEND_REPLICAS=2
WORKER_REPLICAS=1
BACKEND_PORT=8123
OBJECT_STORE=fs
DB_HOST=$([ "$1" = 2 ] && echo pg.example.org || echo db)
DB_PORT=5432
DB_NAME=labhub
DB_USER=labhub
DB_TLS=disable
DMS_OCR_ENABLED=false
SETUP_TOKEN=altes-einrichtungs-token-123456
ENV
}
existing_secrets() { echo -n alt-db > "$T/fake/secrets/lh_db_password"; echo -n alt-key > "$T/fake/secrets/lh_secret_key"; }

fresh; fake_reset; legacy 1; existing_secrets
cp "$T/w/deploy/.env" "$T/legacy.before"
out="$(run "$T/w/deploy/swarm/update.sh" --tag 46c389c --dry-run || true)"
has "$out" "Bestand" "Trockenlauf erkennt den Bestand"
if [ ! -e "$T/w/deploy/swarm/stack.env" ] && cmp -s "$T/legacy.before" "$T/w/deploy/.env" && [ ! -e "$T/fake/secrets/hubalt_setup_token" ]; then ok "Trockenlauf ändert nichts"; else bad "Trockenlauf hat etwas geändert"; fi

# shellcheck disable=SC1091
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env deploy/swarm/stack.env' || true)"
E="$T/w/deploy/swarm/stack.env"
for l in LABHUB_STACK=hubalt LABHUB_IMAGE_TAG=e5416af DB_IN_STACK=true DB_PASSWORD_SECRET=lh_db_password SECRET_KEY_SECRET=lh_secret_key \
         SETUP_TOKEN_SECRET=hubalt_setup_token BACKEND_PORT=8123 PUBLIC_URL=https://hub.example.org DMS_OCR_ENABLED=false OBJECT_STORE=fs; do
  line "$E" "$l" "Übernahme: $l"
done
if [ "$(cat "$T/fake/secrets/hubalt_setup_token" 2>/dev/null)" = altes-einrichtungs-token-123456 ]; then ok "Übernahme: Einrichtungs-Token wird Secret"; else bad "Übernahme: Einrichtungs-Token-Secret fehlt"; fi
if grep -q 'altes-einrichtungs-token' "$E" 2>/dev/null; then bad "Token steht in stack.env"; else ok "Übernahme: Token nicht in stack.env"; fi
if grep -Eq '^(LABHUB_MODE|LABHUB_IMAGE|LABHUB_WORKER_IMAGE|SETUP_TOKEN)=' "$E" 2>/dev/null; then bad "alte Variablen in stack.env"; else ok "Übernahme: keine alten Variablen"; fi
if cmp -s "$T/legacy.before" "$T/w/deploy/.env"; then ok "alte deploy/.env bleibt unverändert"; else bad "alte deploy/.env geändert"; fi
if [ "$(cat "$T/fake/secrets/lh_db_password")" = alt-db ] && [ "$(cat "$T/fake/secrets/lh_secret_key")" = alt-key ]; then ok "vorhandene Secrets unangetastet"; else bad "vorhandene Secrets geändert"; fi

fresh; fake_reset; legacy 2; existing_secrets
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env deploy/swarm/stack.env' || true)"
line "$T/w/deploy/swarm/stack.env" DB_IN_STACK=false "Übernahme Betriebsart 2: externe Datenbank"
line "$T/w/deploy/swarm/stack.env" DB_HOST=pg.example.org "Übernahme Betriebsart 2: DB_HOST"

fresh; fake_reset; legacy 1   # Secrets fehlen: nichts schreiben
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env deploy/swarm/stack.env' || true)"
if [ ! -e "$T/w/deploy/swarm/stack.env" ]; then ok "ohne vorhandene Secrets keine Übernahme"; else bad "Übernahme trotz fehlender Secrets"; fi
has "$out" "lh_db_password" "Meldung nennt das fehlende Secret"

# ---- Alte Befehle: Hinweis und weiterreichen ----
fresh; fake_reset; legacy 1; existing_secrets
out="$(run "$T/w/deploy/update.sh" --image ghcr.io/magicalwig34653/lab-hub:46c389c --dry-run --yes --skip-backup-check || true)"
has "$out" "Hinweis: deploy/update.sh heißt jetzt deploy/swarm/update.sh" "alt update.sh: Hinweis"
has "$out" "lab-hub:46c389c" "alt update.sh --image läuft weiter"

fresh; fake_reset
out="$(run env LH_MODE=1 LH_IMAGE=ghcr.io/magicalwig34653/lab-hub:abc1234 LH_DOMAIN=hub.example.org LH_BACKEND_PORT=8200 "$T/w/deploy/setup.sh" --non-interactive --dry-run || true)"
has "$out" "Hinweis: deploy/setup.sh heißt jetzt deploy/swarm/setup.sh" "alt setup.sh: Hinweis"
has "$out" "hub.example.org" "alt setup.sh: LH_DOMAIN übernommen"
has "$out" "8200" "alt setup.sh: LH_BACKEND_PORT übernommen"

fresh; fake_reset; legacy 1; existing_secrets
(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env deploy/swarm/stack.env' >/dev/null) || true
out="$(run "$T/w/deploy/settings.sh" --show || true)"
has "$out" "Hinweis: deploy/settings.sh heißt jetzt deploy/swarm/settings.sh" "alt settings.sh: Hinweis"
has "$out" "BACKEND_PORT" "alt settings.sh --show läuft weiter"
out="$(run "$T/w/deploy/settings.sh" --set DMS_OCR_ENABLED=true || true)"
line "$T/w/deploy/swarm/stack.env" DMS_OCR_ENABLED=true "alt settings.sh --set läuft weiter"
out="$(run "$T/w/deploy/settings.sh" --set WEBAUTHN_RP_ID=other.example.org || true)"
line "$T/w/deploy/swarm/stack.env" WEBAUTHN_RP_ID=hub.example.org "Passkey-Domain bleibt geschützt"
out="$(run "$T/w/deploy/swarm/settings.sh" --set DB_PASSWORD=geheim || true)"
if grep -q '^DB_PASSWORD=' "$T/w/deploy/swarm/stack.env"; then bad "settings.sh schreibt ein Passwort"; else ok "settings.sh lehnt Passwort ab"; fi
out="$(run "$T/w/deploy/swarm/settings.sh" --check || true)"
has "$out" "0 Fehler" "settings.sh --check auf übernommenem Bestand"
out="$(printf 'neu' | run "$T/w/deploy/swarm/settings.sh" --secret SECRET_KEY || true)"
if [ ! -e "$T/fake/secrets/lh_secret_key_v2" ]; then ok "SECRET_KEY wird nicht rotiert"; else bad "SECRET_KEY rotiert (verschlüsselte Daten wären verloren)"; fi

# ---- Deploy-Branch ----
D="$T/export"
if (cd "$ROOT" && LH_DEPLOY_SRC="${LH_DEPLOY_SRC:-HEAD}" scripts/sync-deploy-branch.sh --export "$D" >/dev/null 2>&1); then ok "Deploy-Inhalt exportierbar"; else bad "Export fehlgeschlagen"; fi
for f in scripts/swarm-deploy.sh deploy/swarm/setup.sh deploy/swarm/update.sh deploy/swarm/settings.sh deploy/swarm/takeover.sh deploy/swarm/changes.sh deploy/setup.sh deploy/update.sh; do
  if [ -x "$D/$f" ]; then ok "Deploy-Branch enthält $f"; else bad "Deploy-Branch ohne $f"; fi
done

[ "$fail" = 0 ] && echo "test-swarm-deploy: ok" || echo "test-swarm-deploy: Fehler"
exit $fail
