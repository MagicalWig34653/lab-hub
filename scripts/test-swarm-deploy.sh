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
for f in lib.sh lock.sh secrets.sh placement.sh changes.sh healthcheck.sh stack.yaml stack.db.yaml stack.pinned.yaml config-extra.tsv config-help.tsv; do
  if [ -f "$ROOT/deploy/swarm/$f" ]; then ok "vorhanden: deploy/swarm/$f"; else bad "fehlt: deploy/swarm/$f"; fi
done
for o in --env-file --tag --stack --dry-run --force --yes; do
  if grep -qF -- "$o" "$ROOT/deploy/swarm/update.sh" 2>/dev/null; then ok "update.sh kennt $o"; else bad "update.sh ohne $o"; fi
done
for o in --env-file --answers-file --non-interactive --reconfigure --stack --tag --swarm-init --skip-checks --no-deploy --dry-run --yes; do
  if grep -qF -- "$o)" "$ROOT/deploy/swarm/setup.sh" 2>/dev/null; then ok "setup.sh kennt $o"; else bad "setup.sh ohne $o"; fi
done

# `docker stack deploy` silently drops the short form `tmpfs:`: with read_only the service then has no writable /tmp.
# Swarm files must mount it in the long form: `- { type: tmpfs, target: /tmp }` under `volumes:`.
short_tmpfs() { # FILE... : prints every short-form `tmpfs:` key (a value on the line, or a list below it)
  awk '
    FNR == 1 { at = "" }
    /^[[:space:]]*(#|$)/ { next }
    at != "" { if ($0 ~ /^[[:space:]]*- /) print at; at = "" }
    /^[[:space:]]*tmpfs:[[:space:]]*(#.*)?$/ { at = FILENAME ":" FNR; next }
    /^[[:space:]]*tmpfs:[[:space:]]*[^[:space:]{#]/ { print FILENAME ":" FNR }
  ' "$@"
}
found="$(cd "$ROOT" && short_tmpfs deploy/swarm/*.yaml)"
if [ -z "$found" ]; then ok "swarm files: no short-form tmpfs:"; else bad "swarm files: short-form tmpfs: (docker stack deploy drops it)"; sed 's/^/     /' <<< "$found"; fi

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
fresh() { rm -rf "$T/w"; mkdir -p "$T/w"; cp -R "$ROOT/deploy" "$ROOT/scripts" "$T/w/"; cp "$ROOT/.env.example" "$T/w/"; rm -rf "$T/w/.env" "$T/w/deploy/.env" "$T/w/.env" "$T/w/deploy/compose/secrets"; }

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
  "service ls") [ ! -f "$FAKE/dbservice" ] || cat "$FAKE/dbservice" ;;
  "service ps") : ;;
  "config inspect") exit 1 ;;
  # $FAKE/nodes: "id host state availability" per line; $FAKE/labels: ids of the nodes labelled labhub-db=true.
  "node ls")
    case "$*" in
      *node.label=labhub-db=true*) cat "$FAKE/labels" 2>/dev/null || true ;;
      *) while read -r id host state avail; do echo "$host|$state|$avail|$([ "$id" = node1 ] && echo true || echo false)"; done < "$FAKE/nodes" ;;
    esac ;;
  "node inspect") awk -v n="$3" '$1 == n || $2 == n {print; f = 1} END {exit !f}' "$FAKE/nodes" ;;
  "node update")
    touch "$FAKE/labels"; id="$(awk -v n="$5" '$1 == n || $2 == n {print $1}' "$FAKE/nodes")"
    grep -vx "$id" "$FAKE/labels" > "$FAKE/labels.new" || true; mv "$FAKE/labels.new" "$FAKE/labels"
    [ "$3" != --label-add ] || echo "$id" >> "$FAKE/labels" ;;
  *) exit 0 ;;
esac
DOCKER
chmod +x "$T/bin/docker"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/curl"; chmod +x "$T/bin/curl" # no network: every probe answers
fake_reset() { rm -rf "$T/fake"; mkdir -p "$T/fake/secrets"; : > "$T/fake/calls"; echo "node1 manager-1 ready active" > "$T/fake/nodes"; }
run() { FAKE="$T/fake" PATH="$T/bin:$PATH" "$@" 2>&1; }

# ---- Ersteinrichtung mit Standardwerten (nichts anlegen, nur Env-Datei und Secrets) ----
fresh; fake_reset
out="$(run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 || true)"
E="$T/w/.env"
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

# ---- Card 2197CF55: the node of the database is chosen in setup.sh (label labhub-db, exactly one node) ----
db_setup() { run env "$@" "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234; }
labels() { cat "$T/fake/labels" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
pinned() { if [ "$(labels)" = "$1" ]; then ok "$2"; else bad "$2 (label on: '$(labels)')"; fi; }
three_nodes() { printf '%s\n' "node1 manager-1 ready active" "node2 worker-1 ready active" "node3 worker-2 down active" > "$T/fake/nodes"; }
fresh; fake_reset; three_nodes
out="$(db_setup SETUP_DB_NODE=worker-1 || true)"
pinned node2 "DB_NODE pins the database to another node"
has "$out" "worker-1" "the summary names the node of the database"
out="$(db_setup || true)"
pinned node2 "a second run keeps the node"
fresh; fake_reset; three_nodes
db_setup >/dev/null || true
pinned node1 "without an answer: this node"
fresh; fake_reset; three_nodes
if out="$(db_setup SETUP_DB_NODE=nowhere)"; then bad "unknown node is refused"; else has "$out" "nowhere" "unknown node is refused"; fi
pinned "" "and nothing is labelled"
if out="$(db_setup SETUP_DB_NODE=worker-2)"; then bad "node that is down is refused"; else has "$out" "nicht bereit" "node that is down is refused"; fi
if out="$(db_setup SETUP_LABEL_DB_NODE=no)"; then bad "LABEL_DB_NODE=no without a label is refused"; else has "$out" "DB_NODE" "LABEL_DB_NODE=no without a label is refused"; fi
fresh; fake_reset; three_nodes; printf 'node1\nnode2\n' > "$T/fake/labels"
if out="$(db_setup)"; then bad "two labelled nodes need a choice"; else has "$out" "mehrere Knoten" "two labelled nodes need a choice"; fi
db_setup SETUP_DB_NODE=node2 >/dev/null || true
pinned node2 "the choice (by id) removes the label from the other node"
fresh; fake_reset; three_nodes
db_setup SETUP_DB_IN_STACK=false SETUP_DB_HOST=pg.example.org SETUP_DB_PASSWORD=x >/dev/null || true
pinned "" "external database: no label"
# A database that already runs is never moved by the label: its data would stay behind.
fresh; fake_reset; three_nodes; echo node1 > "$T/fake/labels"; echo labhub_db > "$T/fake/dbservice"
if out="$(db_setup SETUP_DB_NODE=worker-1)"; then bad "running database: setup does not move it"; else has "$out" "move-db.sh" "running database: setup does not move it"; fi
pinned node1 "and the label stays"

# Restore into the running stack: refuses before anything is touched (the real run: scripts/e2e-swarm-pinned.sh).
fresh; fake_reset
db_setup >/dev/null || true
if out="$(run "$T/w/deploy/swarm/restore.sh")"; then bad "restore without a name is refused"; else has "$out" "--list" "restore without a name names the list"; fi
if out="$(run "$T/w/deploy/swarm/restore.sh" 2026-12-31_020000 --yes)"; then bad "restore without a running database is refused"; else has "$out" "läuft nicht" "restore without a running database is refused"; fi
sed -i.bak 's/^DB_IN_STACK=true/DB_IN_STACK=false/' "$E"
if out="$(run "$T/w/deploy/swarm/restore.sh" 2026-12-31_020000 --yes)"; then bad "restore with an external database is refused"; else has "$out" "DB_IN_STACK=false" "restore with an external database is refused"; fi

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
if [ ! -e "$T/w/.env" ] && cmp -s "$T/legacy.before" "$T/w/deploy/.env" && [ ! -e "$T/fake/secrets/hubalt_setup_token" ]; then ok "Trockenlauf ändert nichts"; else bad "Trockenlauf hat etwas geändert"; fi

# shellcheck disable=SC1091
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env .env' || true)"
E="$T/w/.env"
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
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env .env' || true)"
line "$T/w/.env" DB_IN_STACK=false "Übernahme Betriebsart 2: externe Datenbank"
line "$T/w/.env" DB_HOST=pg.example.org "Übernahme Betriebsart 2: DB_HOST"

fresh; fake_reset; legacy 1   # Secrets fehlen: nichts schreiben
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env .env' || true)"
if [ ! -e "$T/w/.env" ]; then ok "ohne vorhandene Secrets keine Übernahme"; else bad "Übernahme trotz fehlender Secrets"; fi
has "$out" "lh_db_password" "Meldung nennt das fehlende Secret"

# Compose-.env ohne LABHUB_MODE (neue Vorlage): swarm/update.sh lehnt ab wie bei Betriebsart 3
fresh; fake_reset; legacy 3; sed '/^LABHUB_MODE=/d' "$T/w/deploy/.env" > "$T/nomode"; cp "$T/nomode" "$T/w/deploy/.env"; existing_secrets
for args in "" "--env-file $T/w/deploy/.env"; do
  # shellcheck disable=SC2086
  out="$(run "$T/w/deploy/swarm/update.sh" --tag 46c389c --dry-run $args || true)"
  has "$out" "Betriebsart 3 (Compose) bleibt bei deploy/update.sh" "Compose ohne LABHUB_MODE: Absage ${args:+mit --env-file}"
done
if [ ! -e "$T/w/.env" ]; then ok "Compose ohne LABHUB_MODE: nichts geschrieben"; else bad "stack.env aus Compose-.env"; fi

fresh; fake_reset; legacy 1; existing_secrets
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env .env' || true)"
if grep -Eq '^(BACKEND|WORKER)_REPLICAS=' "$T/w/.env"; then bad "Übernahme schreibt feste Replikate"; else ok "Übernahme ohne feste Werte"; fi
has "$out" "BACKEND_REPLICAS=2 wird nicht mehr gelesen" "Übernahme warnt vor festen Werten"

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
(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env .env' >/dev/null) || true
out="$(run "$T/w/deploy/settings.sh" --show || true)"
has "$out" "Hinweis: deploy/settings.sh heißt jetzt deploy/swarm/settings.sh" "alt settings.sh: Hinweis"
has "$out" "BACKEND_PORT" "alt settings.sh --show läuft weiter"
out="$(run "$T/w/deploy/settings.sh" --set DMS_OCR_ENABLED=true || true)"
line "$T/w/.env" DMS_OCR_ENABLED=true "alt settings.sh --set läuft weiter"
out="$(run "$T/w/deploy/settings.sh" --set WEBAUTHN_RP_ID=other.example.org || true)"
line "$T/w/.env" WEBAUTHN_RP_ID=hub.example.org "Passkey-Domain bleibt geschützt"
out="$(run "$T/w/deploy/swarm/settings.sh" --set DB_PASSWORD=geheim || true)"
if grep -q '^DB_PASSWORD=' "$T/w/.env"; then bad "settings.sh schreibt ein Passwort"; else ok "settings.sh lehnt Passwort ab"; fi
out="$(run "$T/w/deploy/swarm/settings.sh" --check || true)"
has "$out" "0 Fehler" "settings.sh --check auf übernommenem Bestand"
out="$(printf 'neu' | run "$T/w/deploy/swarm/settings.sh" --secret SECRET_KEY || true)"
if [ ! -e "$T/fake/secrets/lh_secret_key_v2" ]; then ok "SECRET_KEY wird nicht rotiert"; else bad "SECRET_KEY rotiert (verschlüsselte Daten wären verloren)"; fi

# ---- Ersteinrichtung: Prüfung ohne Warnung, Weg zum Schlüssel ----
fresh; fake_reset
out="$(run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 || true)"
has "$out" 'cat "$SECRET_KEY_FILE"' "ohne --save-generated: Befehl zum Sichern des Schlüssels"
if grep -qF -- "$(cat "$T/fake/secrets/labhub_secret_key")" <<< "$out"; then bad "Schlüssel steht in der Ausgabe"; else ok "Schlüssel steht nicht in der Ausgabe"; fi
chk="$(run "$T/w/deploy/swarm/settings.sh" --check || true)"
has "$chk" "0 Fehler, 0 Warnungen" "settings.sh --check nach der Ersteinrichtung ohne Warnung"
fresh; fake_reset
out="$(run "$T/w/deploy/swarm/setup.sh" --non-interactive --dry-run --skip-checks --tag abc1234 || true)"
has "$out" "--save-generated" "schon die Zusammenfassung nennt, dass der Schlüssel gesichert werden muss"

# ---- Datenbank ohne TLS (Karte 537C3024): keine Einstellung, alte Zeilen fallen weg ----
left="$(cd "$ROOT" && grep -lE 'DB_TLS|PGSSLMODE' .env.example deploy/swarm/config-extra.tsv deploy/swarm/db.sh deploy/swarm/stack.backup.yaml deploy/backup-common.sh deploy/settings.sh scripts/swarm-deploy.sh 2>/dev/null | tr '\n' ' ' || true)"
if [ -z "$left" ]; then ok "keine TLS-Einstellung in Vorlage, Tabelle und Skripten"; else bad "TLS-Einstellung noch in: $left"; fi
left="$(cd "$ROOT" && grep -h 'DB_TLS:' deploy/compose/compose.yaml deploy/swarm/stack*.yaml | grep -vE '^ *DB_TLS: disable$' || true)"
if [ -z "$left" ]; then ok "Stacks: Datenbank fest ohne TLS"; else bad "Stacks mit einstellbarem TLS: $left"; fi
fresh; fake_reset
run env SETUP_DB_IN_STACK=false SETUP_DB_HOST=pg.example.org SETUP_DB_PASSWORD=x SETUP_DB_TLS=require "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --tag abc1234 >/dev/null || true
if [ -f "$T/w/.env" ] && ! grep -q '^DB_TLS=' "$T/w/.env"; then ok "externe Datenbank: kein DB_TLS in der Env-Datei"; else bad "externe Datenbank: DB_TLS in der Env-Datei (oder keine Datei)"; fi
has "$(cat "$T/fake/calls")" "-e PGSSLMODE=disable" "Anmeldetest prüft wie die Anwendung ohne TLS"
echo DB_TLS=require >> "$T/w/.env"
out="$(run "$T/w/deploy/swarm/settings.sh" --set DMS_OCR_ENABLED=false || true)"
has "$out" "DB_TLS=require wird nicht mehr gelesen" "alte Zeile DB_TLS=require: Warnung"
if grep -q '^DB_TLS=' "$T/w/.env"; then bad "DB_TLS steht noch in .env"; else ok "alte Zeile DB_TLS entfernt"; fi
echo DB_TLS=disable >> "$T/w/.env"
out="$(run "$T/w/deploy/swarm/settings.sh" --set DMS_OCR_ENABLED=true || true)"
if grep -q '^DB_TLS=' "$T/w/.env" || grep -q 'DB_TLS=disable wird' <<< "$out"; then bad "DB_TLS=disable: Warnung oder Zeile bleibt"; else ok "DB_TLS=disable fällt still weg"; fi
fresh; fake_reset; legacy 2; existing_secrets; sed 's/^DB_TLS=disable$/DB_TLS=require/' "$T/w/deploy/.env" > "$T/tls"; cp "$T/tls" "$T/w/deploy/.env"
out="$(cd "$T/w" && run bash -c '. deploy/swarm/takeover.sh; takeover_env deploy/.env .env' || true)"
has "$out" "DB_TLS=require wird nicht mehr gelesen" "Übernahme externer Datenbank mit TLS: Warnung"
if [ -f "$T/w/.env" ] && ! grep -q '^DB_TLS=' "$T/w/.env"; then ok "Übernahme ohne DB_TLS"; else bad "Übernahme schreibt DB_TLS"; fi

# ---- Update: gescheitertes Rollout und Bereitschaft ----
# Falsches docker mit Zustand je Dienst (image, prev, state); swarm-deploy.sh ist durch einen Stub ersetzt.
mkdir -p "$T/bin2"
cat > "$T/bin2/docker" <<'DOCKER'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
[ ! -e "$FAKE/nodocker" ] || { echo "permission denied" >&2; exit 1; }
svc=""; for a in "$@"; do case "$a" in labhub_backend|labhub_worker) svc="$a" ;; esac; done
d="$FAKE/svc/$svc"
case "$1 $2" in
  "secret inspect") [ -f "$FAKE/secrets/$3" ] ;;
  "config inspect") exit 1 ;;
  "config create") cat >/dev/null ;;
  "service inspect")
    [ -n "$svc" ] && [ -d "$d" ] || exit 1
    case "$*" in
      *TaskTemplate*) cat "$d/image" ;;
      *UpdateStatus.State*) cat "$d/state" ;;
      *UpdateStatus.Message*) echo "update rolled back due to failure" ;;
      *Replicated.Replicas*) echo 1 ;;
    esac ;;
  "service ls") for x in "$FAKE"/svc/*; do echo "$(basename "$x") 1/1"; done ;;
  "service ps") case "$*" in *labhub_backup*) cat "$FAKE/backup-state" 2>/dev/null ;; esac ;;
  "service logs") cat "$FAKE/backup-log" 2>/dev/null ;;
  "service rollback") cp "$d/prev" "$d/image"; echo rollback_completed > "$d/state" ;;
  "service update") image=""; while [ $# -gt 0 ]; do [ "$1" != --image ] || image="$2"; shift; done
                    [ -z "$image" ] || echo "$image" > "$d/image" ;;
  *) exit 0 ;;
esac
DOCKER
cat > "$T/bin2/curl" <<'CURL'
#!/usr/bin/env bash
code="$(cat "$FAKE/ready" 2>/dev/null || echo 200)"
case "$*" in *http_code*) printf '%s' "$code" ;; *) [ "$code" = 200 ] ;; esac
CURL
chmod +x "$T/bin2/docker" "$T/bin2/curl"
REPO_IMG=ghcr.io/magicalwig34653/lab-hub
installed() { # frische Installation auf abc1234, beide Dienste laufen
  fresh; fake_reset
  run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 >/dev/null || true
  for s in backend worker; do mkdir -p "$T/fake/svc/labhub_$s"; echo completed > "$T/fake/svc/labhub_$s/state"; done
  echo "$REPO_IMG:abc1234" > "$T/fake/svc/labhub_backend/image"
  echo "$REPO_IMG:abc1234-worker" > "$T/fake/svc/labhub_worker/image"
  echo "Running 2 minutes ago" > "$T/fake/backup-state"
  echo "[backup 01:00:00Z] Sicherung geprüft: 2026-12-16_010000" > "$T/fake/backup-log"
  cat > "$T/w/scripts/swarm-deploy.sh" <<'STUB'
#!/usr/bin/env bash
# gibtsnicht: Image nicht ladbar, die Migration scheitert, kein Dienst wird angefasst.
[ "$LABHUB_IMAGE_TAG" != gibtsnicht ] || { echo "Migration failed: x" >&2; exit 1; }
for s in backend worker; do
  d="$FAKE/svc/labhub_$s"; suffix=""; [ "$s" = backend ] || suffix=-worker
  cp "$d/image" "$d/prev"; echo "ghcr.io/magicalwig34653/lab-hub:$LABHUB_IMAGE_TAG$suffix" > "$d/image"; echo completed > "$d/state"
done
# kaputt-<dienst>: dieser Dienst startet nicht, Swarm rollt nur ihn zurück.
case "$LABHUB_IMAGE_TAG" in
  kaputt-*) d="$FAKE/svc/labhub_${LABHUB_IMAGE_TAG#kaputt-}"; cp "$d/prev" "$d/image"; echo rollback_completed > "$d/state" ;;
esac
STUB
}
update() { rc=0; out="$(FAKE="$T/fake" PATH="$T/bin2:$PATH" LH_READY_PAUSE=0 "$T/w/deploy/swarm/update.sh" --yes "$@" 2>&1)" || rc=$?; }
runs() { if [ "$(cat "$T/fake/svc/labhub_$1/image")" = "$2" ]; then ok "$3"; else bad "$3 (läuft mit $(cat "$T/fake/svc/labhub_$1/image"))"; fi; }
for broken in backend worker; do
  installed; update --tag "kaputt-$broken"
  if [ "$rc" != 0 ]; then ok "$broken kaputt: update.sh meldet Fehler"; else bad "$broken kaputt: Exit 0"; fi
  runs backend "$REPO_IMG:abc1234" "$broken kaputt: Backend läuft wieder mit dem alten Stand"
  runs worker "$REPO_IMG:abc1234-worker" "$broken kaputt: Worker läuft wieder mit dem alten Stand"
  line "$T/w/.env" LABHUB_IMAGE_TAG=abc1234 "$broken kaputt: stack.env wieder auf dem alten Tag"
  has "$out" "labhub_worker läuft wieder mit $REPO_IMG:abc1234-worker" "$broken kaputt: Meldung nennt den Stand je Dienst"
  has "$out" "docker service ps labhub_$broken" "$broken kaputt: Meldung nennt den nächsten Schritt"
done
installed; : > "$T/fake/nodocker"; update --tag gut1234
if [ "$rc" != 0 ]; then ok "kein Zugriff auf Docker: update.sh meldet Fehler"; else bad "kein Zugriff auf Docker: Exit 0"; fi
has "$out" "darf dieser Benutzer" "kein Zugriff auf Docker: update.sh nennt Ursache und Ausweg"
if grep -q 'setup.sh' <<< "$out"; then bad "kein Zugriff auf Docker: rät zu setup.sh"; else ok "kein Zugriff auf Docker: kein falscher Rat"; fi
installed; update --tag gibtsnicht
if [ "$rc" = 1 ]; then ok "Version fehlt: update.sh meldet Fehler"; else bad "Version fehlt: Exit $rc"; fi
runs backend "$REPO_IMG:abc1234" "Version fehlt: Backend unverändert"
line "$T/w/.env" LABHUB_IMAGE_TAG=abc1234 "Version fehlt: stack.env auf dem alten Tag"
has "$out" "labhub_worker läuft unverändert mit $REPO_IMG:abc1234-worker" "Version fehlt: Meldung nennt den Stand je Dienst"
has "$out" "lab-hub läuft mit dem Stand von vorher" "Version fehlt: Meldung in einem Satz"
has "$out" "docker service ps labhub_migrate" "Version fehlt: Meldung nennt den nächsten Schritt"
installed; update --tag gut1234
if [ "$rc" = 0 ]; then ok "gutes Update: Exit 0"; else bad "gutes Update: Exit $rc"; fi
has "$out" "/ready -> 200" "gutes Update zeigt das Ergebnis der Bereitschaftsprüfung"
installed; echo 503 > "$T/fake/ready"; update --tag gut1234
if [ "$rc" != 0 ]; then ok "nicht bereit: Exit ungleich 0"; else bad "nicht bereit: Exit 0"; fi
has "$out" "/ready -> 503" "nicht bereit: Statuscode wird gezeigt"
if grep -q 'Fertig nach' <<< "$out"; then bad "nicht bereit: meldet trotzdem Done"; else ok "nicht bereit: kein Done"; fi

# ---- Sicherung: genau `deploy/backup.sh`, ohne Angaben ----
mkdir -p "$T/bin3"
cat > "$T/bin3/docker" <<'DOCKER'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
[ ! -e "$FAKE/nodocker" ] || { echo "permission denied" >&2; exit 1; }
[ "$1" != info ] || exit 0
[ ! -e "$FAKE/down" ] || { [ "$1" != ps ] || exit 0; exit 1; }
case "$1" in
  ps) case "$*" in *_db*) echo dbcid ;; *_backend*) echo becid ;; esac ;;
  # Im Bestand heißen die Secret-Dateien anders (lh_*): feste Pfade scheitern, nur die Variablen des Containers passen immer.
  exec) case "$*" in *pg_dump*) echo PGDUMP ;; *DB_PASSWORD_FILE*) printf 'geheim-extern' ;; *SECRET_KEY_FILE*) echo der-schluessel ;; */run/secrets/*) exit 1 ;; esac ;;
  run) echo PGDUMP ;;
  cp) mkdir -p "$3/ab"; echo objekt > "$3/ab/datei" ;;
esac
DOCKER
chmod +x "$T/bin3/docker"
backup() { rm -rf "${T:?}/home"; mkdir -p "$T/home"; rc=0; out="$(cd "$T/w" && env -u DB_NAME -u DB_HOST -u DB_USER -u LH_PG_CONTAINER HOME="$T/home" FAKE="$T/fake" PATH="$T/bin3:$PATH" deploy/backup.sh 2>&1)" || rc=$?; }
saved() { if [ "$rc" = 0 ] && ls "$T"/home/labhub-backups/*/db.dump >/dev/null 2>&1; then ok "$1"; else bad "$1 (Exit $rc)"; sed 's/^/     /' <<< "$out" | tail -n 5; fi; }
installed; backup; saved "neue Installation: deploy/backup.sh ohne Angaben"
if ls "$T"/home/labhub-backups/*/objects/ab/datei >/dev/null 2>&1; then ok "Sicherung enthält die Dateien (OBJECT_STORE=fs)"; else bad "Sicherung ohne Dateien"; fi
has "$out" "labhub-backups/" "Ausgabe nennt den Ordner der Sicherung"
fresh; fake_reset; legacy 1; backup; saved "Bestand vor der Umstellung (deploy/.env): deploy/backup.sh ohne Angaben"
has "$(cat "$T/fake/calls")" "service.name=hubalt_db" "Bestand: richtiger Stack"
shown="$(sed -n 's/^Anzeigen: //p' <<< "$out")"
has "$(FAKE="$T/fake" PATH="$T/bin3:$PATH" bash -c "$shown" 2>&1 || true)" "der-schluessel" "Bestand: der genannte Befehl zeigt den Schlüssel"
fresh; fake_reset; legacy 2; backup; saved "externe Datenbank: deploy/backup.sh ohne Angaben"
has "$(cat "$T/fake/calls")" "-h pg.example.org" "externe Datenbank: richtiger Host"
if grep -q 'geheim-extern' "$T/fake/calls"; then bad "Passwort als Argument"; else ok "externe Datenbank: Passwort nicht als Argument"; fi
installed; : > "$T/fake/down"; backup
if [ "$rc" != 0 ]; then ok "Datenbank läuft nicht: Fehler"; else bad "Datenbank läuft nicht: Exit 0"; fi
has "$out" "labhub_db" "Datenbank läuft nicht: Meldung nennt den Dienst"
installed; : > "$T/fake/nodocker"; backup
if [ "$rc" != 0 ]; then ok "kein Zugriff auf Docker: Fehler"; else bad "kein Zugriff auf Docker: Exit 0"; fi
has "$out" "darf dieser Benutzer" "kein Zugriff auf Docker: Meldung nennt Ursache und Ausweg"
fresh; fake_reset; backup
if [ "$rc" != 0 ]; then ok "noch nichts eingerichtet: Fehler"; else bad "noch nichts eingerichtet: Exit 0"; fi
has "$out" "deploy/swarm/setup.sh" "noch nichts eingerichtet: Meldung nennt den nächsten Schritt"

# ---- .env in der Wurzel; die alte deploy/swarm/stack.env gilt eine Version lang mit Hinweis (Karte 71E3020A) ----
installed
if [ -f "$T/w/.env" ] && [ ! -e "$T/w/deploy/swarm/stack.env" ]; then ok "setup.sh schreibt ./.env"; else bad "setup.sh schreibt nicht ./.env"; fi
update --tag gut1234
if grep -q 'Bitte umziehen' <<< "$out"; then bad "Umzugs-Hinweis trotz ./.env"; else ok "kein Hinweis mit ./.env"; fi
installed; mv "$T/w/.env" "$T/w/deploy/swarm/stack.env"; update --tag gut1234
if [ "$rc" = 0 ]; then ok "nur stack.env: update.sh läuft"; else bad "nur stack.env: Exit $rc"; fi
has "$out" "Bitte umziehen: mv " "nur stack.env: Hinweis nennt den Umzug"
line "$T/w/deploy/swarm/stack.env" LABHUB_IMAGE_TAG=gut1234 "nur stack.env: Tag in der alten Datei"
if [ ! -e "$T/w/.env" ]; then ok "nur stack.env: nichts still verschoben"; else bad "./.env angelegt"; fi
out="$(run "$T/w/deploy/swarm/settings.sh" --set DMS_OCR_ENABLED=false || true)"
has "$out" "Bitte umziehen" "nur stack.env: settings.sh weist hin"
line "$T/w/deploy/swarm/stack.env" DMS_OCR_ENABLED=false "nur stack.env: settings.sh schreibt dorthin"
backup; saved "nur stack.env: deploy/backup.sh ohne Angaben"
has "$out" "Bitte umziehen" "nur stack.env: backup.sh weist hin"
# Eine Compose-Installation in ./.env überschreibt die Swarm-Einrichtung nie.
fresh; fake_reset
printf 'LABHUB_MODE=3\nLABHUB_STACK=labhub\nLABHUB_IMAGE=reg/lab-hub:1\n' > "$T/w/.env"; cp "$T/w/.env" "$T/compose.before"
rc=0; out="$(run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234)" || rc=$?
if [ "$rc" != 0 ] && cmp -s "$T/compose.before" "$T/w/.env"; then ok "Compose-.env bleibt unberührt"; else bad "setup.sh überschreibt eine Compose-.env (Exit $rc)"; fi
# Compose-Befehle: ./.env, sonst die alte deploy/.env mit Hinweis
out="$(cd "$T/w" && run deploy/update.sh --dry-run || true)"
has "$out" "Aktuelles Image: reg/lab-hub:1" "deploy/update.sh liest ./.env"
mv "$T/w/.env" "$T/w/deploy/.env"
out="$(cd "$T/w" && run deploy/update.sh --dry-run || true)"
has "$out" "Aktuelles Image: reg/lab-hub:1" "deploy/update.sh liest die alte deploy/.env"
has "$out" "Bitte umziehen: mv " "deploy/update.sh weist auf den Umzug hin"

# ---- Tags sha-<kurz> (F1, Karte 71E3020A): neuester Stand, auch für Images von vor der Umstellung ----
newest() { # TAG_MIT_DEM_DIGEST_VON_LATEST
  bash -c 'set -euo pipefail; hit="$2"; . "$1/deploy/swarm/lib.sh"; say() { :; }; die() { echo "die: $*"; exit 1; }
    registry_token() { echo t; }; revision_of() { echo abc1234ffff; }
    digest_of() { case "$1" in latest|"$hit") echo D1 ;; esac; }
    curl() { echo "{\"tags\":[\"latest\",\"sha-1111111\",\"sha-2222222-worker\",\"sha-3333333\",\"4444444\"]}"; }
    REPO=x; find_newest_sha_tag; echo "$TAG"' _ "$ROOT" "$1" 2>&1 || true
}
for t in sha-abc1234 abc1234 sha-3333333 4444444; do
  got="$(newest "$t")"
  if [ "$got" = "$t" ]; then ok "neuester Tag: $t"; else bad "neuester Tag $t (ist: $got)"; fi
done
# ---- --rollback: der Tag von vor dem letzten Update ----
installed; update --rollback
if [ "$rc" != 0 ]; then ok "ohne Vorgänger: --rollback meldet Fehler"; else bad "ohne Vorgänger: Exit 0"; fi
has "$out" "LABHUB_IMAGE_TAG_PREVIOUS" "ohne Vorgänger: Meldung nennt den Grund"
update --tag sha-def5678
line "$T/w/.env" LABHUB_IMAGE_TAG_PREVIOUS=abc1234 "Update merkt sich den Vorgänger"
update --rollback
if [ "$rc" = 0 ]; then ok "--rollback: Exit 0"; else bad "--rollback: Exit $rc"; fi
runs backend "$REPO_IMG:abc1234" "--rollback: Backend läuft mit dem Vorgänger"
line "$T/w/.env" LABHUB_IMAGE_TAG=abc1234 "--rollback: Env-Datei nennt den Vorgänger"

installed; update --tag sha-def5678; update --image registry.example.org/hub:sha-0001111
if grep -q '^LABHUB_IMAGE_TAG_PREVIOUS=' "$T/w/.env"; then bad "anderes Repository: alter Vorgänger bleibt stehen"; else ok "anderes Repository: kein Vorgänger (Tag allein wäre falsch)"; fi

# ---- Gegenlesen 71E3020A: eine .env in der Wurzel darf eine bestehende Installation nie verdrängen ----
dev() { printf 'DB_PASSWORD=nur-entwicklung\nDB_NAME=labhub\n' > "$T/w/.env"; cp "$T/w/.env" "$T/dev.before"; }
fresh; fake_reset; legacy 1; dev
out="$(cd "$T/w" && run deploy/swarm/update.sh --dry-run --tag sha-abc1234 || true)"
has "$out" "$T/w/deploy/.env" "Bestand + Entwicklungs-.env: update.sh nimmt den Bestand"
if cmp -s "$T/dev.before" "$T/w/.env"; then ok "Entwicklungs-.env unberührt"; else bad "Entwicklungs-.env geändert"; fi
rc=0; out="$(run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234)" || rc=$?
if [ "$rc" != 0 ] && cmp -s "$T/dev.before" "$T/w/.env"; then ok "Bestand + Entwicklungs-.env: setup.sh richtet nicht neu ein"; else bad "setup.sh richtet über den Bestand ein (Exit $rc)"; fi
installed; mv "$T/w/.env" "$T/w/deploy/swarm/stack.env"; cp "$ROOT/.env.example" "$T/w/.env"; update --tag sha-def5678
line "$T/w/deploy/swarm/stack.env" LABHUB_IMAGE_TAG=sha-def5678 "kopierte Vorlage: die echte stack.env gilt weiter"
has "$out" "$T/w/.env gibt es auch" "kopierte Vorlage: Hinweis nennt beide Dateien, kein blindes mv"
if grep -q "Bitte umziehen: mv" <<< "$out"; then bad "Hinweis würde .env überschreiben"; else ok "kein mv auf eine vorhandene .env"; fi
installed; update --tag sha-def5678; sed 's/^LABHUB_IMAGE_TAG=.*/LABHUB_IMAGE_TAG=latest/' "$T/w/.env" > "$T/env.latest"; cp "$T/env.latest" "$T/w/.env"
echo "$REPO_IMG:latest" > "$T/fake/svc/labhub_backend/image"; update --tag sha-0002222
if grep -q '^LABHUB_IMAGE_TAG_PREVIOUS=' "$T/w/.env"; then bad "von latest: veralteter Vorgänger bleibt"; else ok "von latest: veralteter Vorgänger entfernt"; fi

# ---- Übergang von den alten Server-Skripten: sie kennen nur blanke 7-Zeichen-Tags (Abnahme f-3cf09065) ----
tagblock="$(sed -n '/- name: Tags bestimmen/,/- name: Manifest-Listen/p' "$ROOT/.github/workflows/ci.yml" | sed -n '/run: |/,$p' | sed '1d;$d')"
for ref in refs/heads/main refs/tags/v1.2.3; do
  : > "$T/gh-out"
  GITHUB_SHA=abcdef1234567 GITHUB_REF="$ref" GITHUB_REF_NAME="${ref##*/}" GITHUB_OUTPUT="$T/gh-out" bash -c "$tagblock"
  has " $(sed 's/^list=//' "$T/gh-out") " " abcdef1 " "$ref: blanker Tag für alte Skripte"
  has " $(sed 's/^list=//' "$T/gh-out") " " sha-abcdef1 " "$ref: sha-Tag"
done
has "$(grep -h 'no commit tag\|kein Commit-Tag' "$ROOT/deploy/swarm/lib.sh")" "git pull --ff-only" "Tag-Suche erfolglos: Rat zuerst git pull"
for doc in docs/DEPLOYMENT.md deploy/README.md docs/BETRIEB.md; do
  first="$(sed -n '/^## 4\. Update/,$p' "$ROOT/$doc")"; [ -n "$first" ] || first="$(cat "$ROOT/$doc")"   # DEPLOYMENT.md: §4
  first="$(grep -E '^(git pull --ff-only|deploy/swarm/update\.sh)' <<< "$first" | sed -n 1p || true)"
  has "$first" "git pull --ff-only" "$doc: git pull steht vor update.sh"
done

# ---- Feste Stellschrauben und ableitbare Passkey-Domain ----
installed; E="$T/w/.env"
if grep -Eq '^(BACKEND_REPLICAS|WORKER_REPLICAS|BACKEND_CPU_LIMIT|BACKEND_MEMORY_LIMIT)=' "$E"; then bad "setup.sh schreibt feste Werte"; else ok "setup.sh schreibt keine festen Werte"; fi
out="$(run "$T/w/deploy/swarm/settings.sh" --set BACKEND_REPLICAS=3 || true)"
if grep -q '^BACKEND_REPLICAS=' "$E"; then bad "settings.sh setzt Replikate"; else ok "settings.sh lehnt Replikate ab"; fi
printf 'BACKEND_CPU_LIMIT=4\n' >> "$E"
out="$(run "$T/w/deploy/swarm/settings.sh" --set DMS_OCR_ENABLED=false || true)"
has "$out" "BACKEND_CPU_LIMIT=4 wird nicht mehr gelesen" "settings.sh warnt und räumt auf"
if grep -q '^BACKEND_CPU_LIMIT=' "$E"; then bad "settings.sh lässt feste Zeile stehen"; else ok "feste Zeile entfernt"; fi
printf 'WORKER_REPLICAS=4\n' >> "$E"
update --tag def5678
has "$out" "WORKER_REPLICAS=4 wird nicht mehr gelesen" "update.sh warnt"
if grep -q '^WORKER_REPLICAS=' "$E"; then bad "update.sh lässt feste Zeile stehen"; else ok "update.sh entfernt feste Zeile"; fi
sed '/^WEBAUTHN_RP_ID=/d' "$E" > "$T/norp"; cp "$T/norp" "$E"
out="$(run "$T/w/deploy/swarm/settings.sh" --check || true)"
has "$out" "0 Fehler" "settings.sh --check ohne WEBAUTHN_RP_ID"
before="$(grep '^PUBLIC_URL=' "$E")"
run "$T/w/deploy/swarm/settings.sh" --set PUBLIC_URL=https://other.example.net >/dev/null || true
if grep -qxF "$before" "$E"; then ok "ohne RP-Zeile: fremder Host abgelehnt"; else bad "PUBLIC_URL still geändert"; fi

# ---- Datenbank ohne Handarbeit: Sicherung, Upgrade, Umzug, Speichergrenze ----
installed; E="$T/w/.env"
for l in BACKUP_ENABLED=true BACKUP_TARGET=labhub-backups BACKUP_INTERVAL_HOURS=24 BACKUP_KEEP=14; do line "$E" "$l" "Ersteinrichtung: $l"; done
chk="$(run "$T/w/deploy/swarm/settings.sh" --check || true)"
has "$chk" "0 Fehler, 0 Warnungen" "settings.sh --check kennt die Sicherungs-Werte"
run "$T/w/deploy/swarm/settings.sh" --set BACKUP_TARGET=/srv/labhub-backups --set BACKUP_KEEP=30 --set DB_MEMORY_LIMIT=2G >/dev/null || true
for l in BACKUP_TARGET=/srv/labhub-backups BACKUP_KEEP=30 DB_MEMORY_LIMIT=2G; do line "$E" "$l" "settings.sh: $l"; done
for wrong in BACKUP_TARGET=relativ BACKUP_KEEP=0 DB_MEMORY_LIMIT=viel PG_MAJOR=18 DB_VOLUME=anderes; do
  before="$(cat "$E")"; run "$T/w/deploy/swarm/settings.sh" --set "$wrong" >/dev/null || true
  if [ "$before" = "$(cat "$E")" ]; then ok "settings.sh lehnt $wrong ab"; else bad "settings.sh nimmt $wrong an"; fi
done
run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks >/dev/null || true
line "$E" BACKUP_KEEP=30 "zweiter Lauf behält die Werte"
if [ "$(grep -c '^BACKUP_TARGET=' "$E")" = 1 ]; then ok "BACKUP_TARGET genau einmal"; else bad "BACKUP_TARGET doppelt"; fi
fresh; fake_reset
run env SETUP_DB_IN_STACK=false SETUP_DB_HOST=pg.example.org SETUP_DB_PASSWORD=x "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 >/dev/null || true
line "$T/w/.env" BACKUP_ENABLED=false "externe Datenbank: Sicherungsdienst aus (ihr Betreiber sichert)"

# Upgrade: angekündigt nur, wenn verlangt oder die Skripte eine neuere Version bringen.
installed
update --tag def5678 --dry-run --pg-major 18
has "$out" "PostgreSQL 17 -> 18" "update.sh --pg-major 18 kündigt das Upgrade an"
update --tag def5678 --dry-run
if grep -q 'PostgreSQL 17 ->' <<< "$out"; then bad "Upgrade ohne Anlass"; else ok "ohne neuere Version kein Upgrade"; fi
update --tag def5678 --dry-run --pg-major 16
if [ "$rc" != 0 ]; then ok "update.sh lehnt eine ältere Hauptversion ab"; else bad "--pg-major 16 angenommen"; fi

# Umzug: Zielknoten nötig, externe Datenbank abgelehnt.
installed
rc=0; out="$(run "$T/w/deploy/swarm/move-db.sh")" || rc=$?
if [ "$rc" = 64 ]; then ok "move-db.sh ohne Knoten: Aufruf erklärt"; else bad "move-db.sh ohne Knoten: $rc"; fi
echo DB_IN_STACK=false >> "$T/w/.env"
out="$(run "$T/w/deploy/swarm/move-db.sh" knoten2 --yes || true)"
has "$out" "DB_IN_STACK=false" "move-db.sh lehnt die externe Datenbank ab"

# Dieselben Dateien im Stack und in db.sh (Sicherung vor Upgrade und Umzug).
want="$(bash -c '. "$1/deploy/swarm/db.sh"; backup_files | while read -r k f; do echo "$k $f $(backup_path "$k")"; done' _ "$ROOT" 2>/dev/null | sort || true)"
have="$(for k in service backup restore common secrets; do
  f="$(sed -n "s|^  backup-$k: { file: \([^,]*\),.*|\1|p" "$ROOT/deploy/swarm/stack.backup.yaml" 2>/dev/null)"; f="${f#./}"
  t="$(sed -n "s/^      - { source: backup-$k, target: \([^ ]*\) }/\1/p" "$ROOT/deploy/swarm/stack.backup.yaml" 2>/dev/null)"
  echo "$k $f $t"; done | sort)"
if [ -n "$want" ] && [ "$want" = "$have" ]; then ok "stack.backup.yaml und db.sh nennen dieselben Dateien"; else bad "Dateiliste weicht ab"; diff <(echo "$want") <(echo "$have") | sed 's/^/     /'; fi

# Vor dem Update: läuft der Sicherungsdienst, wird keine Handsicherung verlangt.
ask() { rc=0; out="$(printf '%s\n' "$1" | FAKE="$T/fake" PATH="$T/bin2:$PATH" LH_READY_PAUSE=0 "$T/w/deploy/swarm/update.sh" --tag def5678 2>&1)" || rc=$?; }
installed; ask n
has "$out" "sichert alle 24 h mit Test-Restore" "update.sh nennt den Sicherungsdienst"
has "$out" "Letzte Meldung: [backup 01:00:00Z] Sicherung geprüft: 2026-12-16_010000" "update.sh zeigt die letzte Sicherung"
has "$out" "Abgebrochen" "Nein bricht ab"
if grep -q 'deploy/backup.sh' <<< "$out"; then bad "Handsicherung verlangt, obwohl der Dienst sichert"; else ok "keine Handsicherung verlangt"; fi
installed; echo "[backup 01:00:00Z] FEHLER: Test-Restore fehlgeschlagen, x.ungeprueft zählt nicht als Sicherung" > "$T/fake/backup-log"; ask n
has "$out" "letzte Sicherung ist fehlgeschlagen" "update.sh warnt nach gescheiterter Sicherung"
has "$out" "deploy/backup.sh" "dann: vorher von Hand sichern"
installed; : > "$T/fake/backup-state"; ask n
has "$out" "labhub_backup läuft nicht" "update.sh meldet den stehenden Dienst"
has "$out" "deploy/backup.sh" "dann: Handsicherung"
installed; echo BACKUP_ENABLED=false >> "$T/w/.env"; ask n
has "$out" "Datenbank gesichert (deploy/backup.sh)?" "ohne Sicherungsdienst bleibt die Frage"
if grep -q 'Back up the database first' "$ROOT/deploy/swarm/update.sh"; then bad "Kopfkommentar verlangt noch die Handsicherung"; else ok "Kopfkommentar ohne Pflicht zur Handsicherung"; fi
installed; update --tag gut1234
if [ "$rc" = 0 ]; then ok "Update mit laufendem Sicherungsdienst: Exit 0"; else bad "Exit $rc: $out"; fi
installed; echo "Rejected 1 second ago" > "$T/fake/backup-state"; update --tag gut1234
if [ "$rc" = 3 ]; then ok "Update ohne laufende Sicherung: Exit 3"; else bad "Exit $rc statt 3"; fi
has "$out" "Die Sicherung läuft NICHT" "und die Meldung sagt es"
runs backend "$REPO_IMG:gut1234" "das Update selbst bleibt ausgerollt"

# Sicherungsziel als Host-Pfad: angelegt auf dem Datenbank-Knoten; ein nicht startender Dienst wird gemeldet.
bk() { J="$T/job" run bash -c '. "$1/deploy/swarm/db.sh"; STACK=labhub PG_MAJOR=17 BACKUP_CONSTRAINT="node.labels.labhub-db == true" BACKUP_TARGET="$2"
  db_job() { echo "JOB $*" > "$J"; echo angelegt; }; docker() { case "$*" in *CurrentState*Error*) echo "$STATE invalid mount config" ;; *CurrentState*) echo "$STATE" ;; esac; }
  '"$2" _ "$ROOT" "$1" || true; }
out="$(bk labhub-backups 'backup_target_ensure && echo FERTIG')"
if [[ "$out" == FERTIG ]]; then ok "Volume als Ziel: kein Auftrag"; else bad "Volume: $out"; fi
out="$(bk /srv/sicherung 'backup_target_ensure; cat "$J"')"
if [[ "$out" == *"JOB backupdir postgres:17"*"node.labels.labhub-db == true"*"type=bind,source=/,target=/host"*"P=/srv/sicherung"* ]]; then
  ok "Host-Pfad wird per Auftrag auf dem Datenbank-Knoten angelegt"; else bad "Auftrag: $out"; fi
has "$out" "Sicherungsziel /srv/sicherung auf dem Datenbank-Knoten angelegt" "und das wird gesagt"
out="$(STATE='Running 3 seconds ago' BACKUP_START_TIMEOUT=3 bk labhub-backups 'backup_service_check && echo LAEUFT')"
if [ "$out" = LAEUFT ]; then ok "laufender Sicherungsdienst: ohne Meldung"; else bad "laufend: $out"; fi
out="$(STATE='Rejected 2 seconds ago' BACKUP_START_TIMEOUT=3 bk /srv/sicherung 'backup_service_check && echo LAEUFT')"
has "$out" "Die Sicherung läuft NICHT" "nicht startender Dienst wird gemeldet"
has "$out" "invalid mount config" "mit dem Grund von Docker"
if grep -q LAEUFT <<< "$out"; then bad "Prüfung meldet Erfolg"; else ok "Prüfung schlägt fehl"; fi
for f in scripts/swarm-deploy.sh:backup_target_ensure scripts/swarm-deploy.sh:backup_service_check deploy/swarm/setup.sh:backup_service_running; do
  if grep -q "${f#*:}" "$ROOT/${f%:*}"; then ok "${f%:*} ruft ${f#*:}"; else bad "${f%:*} ohne ${f#*:}"; fi
done

# Speichergrenze.
mem() { run bash -c '. "$1/deploy/swarm/db.sh"; STACK=labhub DB_MEMORY_LIMIT="$2"; db_memory >/dev/null && echo "$DB_MEMORY $DB_SHARED_BUFFERS $DB_CACHE_SIZE"' _ "$ROOT" "$1" || true; }
fake_reset
if [ "$(mem 2G)" = "2048M 512MB 1536MB" ]; then ok "DB_MEMORY_LIMIT=2G"; else bad "2G: $(mem 2G)"; fi
if [ "$(mem auto)" = "1024M 256MB 768MB" ]; then ok "auto ohne laufende Datenbank: 1G"; else bad "auto: $(mem auto)"; fi
# auto mit laufender Datenbank: Bestand in MB ($1) und Speicher des Knotens in GiB ($2), Stufen und Kappung auf den halben Knoten.
stufe() { run bash -c '. "$1/deploy/swarm/db.sh"; STACK=labhub DB_MEMORY_LIMIT=auto
  db_node_of() { echo node1; }; db_size_mb() { echo "$MB"; }; docker() { case "$1 $2" in "node inspect") echo $(( GIB * 1073741824 )) ;; esac; }
  db_memory >/dev/null && echo "$DB_MEMORY $DB_SHARED_BUFFERS $DB_CACHE_SIZE"' _ "$ROOT" || true; }
for f in "1023 32 1024M 256MB 768MB" "1024 32 2048M 512MB 1536MB" "4095 32 2048M 512MB 1536MB" "4096 32 4096M 1024MB 3072MB" \
         "16383 32 4096M 1024MB 3072MB" "16384 32 8192M 2048MB 6144MB" "16384 8 4096M 1024MB 3072MB" "4096 4 2048M 512MB 1536MB" "16384 1 1024M 256MB 768MB"; do
  read -r mb gib want <<< "$f"
  got="$(MB=$mb GIB=$gib stufe)"
  if [ "$got" = "$want" ]; then ok "auto: Bestand $mb MB, Knoten $gib GiB -> ${want%% *}"; else bad "auto $mb MB / $gib GiB: $got statt $want"; fi
done

# Umschalten auf ein neues Volume. `docker service update` entfernt mit --mount-rm auch ein gleichzeitig angehängtes Volume mit
# demselben Ziel: die Datenbank liefe dann auf einem leeren, namenlosen Volume.
switch() { run bash -c '. "$1/deploy/swarm/db.sh"; STACK=labhub
  docker() { case "$1 $2" in "service update") echo "$*" >&2 ;; "service ls") echo "labhub_db 1/1" ;; "service inspect") echo "neu " ;; esac; }
  db_switch postgres:18 neu "$2" "$3" 2>&1' _ "$ROOT" "$1" "$2" || true; }
out="$(switch /var/lib/postgresql /var/lib/postgresql)"
if [[ "$out" == *"--mount-add type=volume,source=neu,target=/var/lib/postgresql "* && "$out" != *--mount-rm* ]]; then
  ok "Umschalten auf gleiches Ziel (Umzug): neues Volume ersetzt das alte"; else bad "gleiches Ziel: $out"; fi
out="$(switch /var/lib/postgresql /var/lib/postgresql/data)"
if [[ "$out" == *"--mount-rm /var/lib/postgresql/data "* ]]; then ok "Umschalten auf anderes Ziel (17 -> 18) entfernt das alte"; else bad "anderes Ziel: $out"; fi

# ---- Abbruch und Teilfehler bei Upgrade und Umzug ----
dbsh() { local c="$1"; shift; run bash -c '. "$1/deploy/swarm/db.sh"; STACK=labhub; R="$1"; shift; '"$c" _ "$ROOT" "$@" || true; }
# Alle Schritte als Attrappen; $1 = env-Datei.
stubs='db_node_of() { echo node1; }; db_defaults() { PG_MAJOR=17 DB_VOLUME=alt DB_DATA_DIR=/d BACKUP_TARGET=x; }
  db_stop_writers() { echo STOP; }; db_resume_writers() { echo RESUME; }; db_backup_now() { :; }; db_space_check() { :; }; db_copy() { :; }
  db_switch() { echo "SWITCH $1 $2 $(grep "^DB_SWITCH=" "$E" || echo ohne-Marke)"; }; E="$1"; docker() { return 1; }'
renv="$T/renv"

# Card 7DBE565C: too little space for the backup, on the node the copy goes to, or for the chosen backup: nothing is stopped.
printf 'X=1\n' > "$renv"
for short in 'db_backup_now() { [ "${1:-}" != space ]; }' 'db_space_check() { [ "$2 $3" != "node2 node" ]; }' 'db_fill_space() { return 1; }'; do
  out="$(dbsh "$stubs; $short"'; db_replace "$E" 18 node2' "$renv")"
  has "$out" "Nicht begonnen" "zu wenig Platz (${short%%(*}): abgelehnt"
  case "$out" in *STOP*|*SWITCH*) bad "zu wenig Platz: die Anwendung wurde angehalten" ;; *) ok "zu wenig Platz (${short%%(*}): nichts angehalten" ;; esac
done

printf 'X=1\n' > "$renv"
out="$(dbsh "$stubs"'; db_replace "$E" 18 node2' "$renv")"
has "$out" "SWITCH postgres:18" "Umschalten läuft"
has "$out" "DB_SWITCH=node1" "während des Umschaltens steht die Marke in der Env-Datei"
if ! grep -q DB_SWITCH "$renv" && grep -qx PG_MAJOR=18 "$renv"; then ok "nach Erfolg: Marke weg, PG_MAJOR=18"; else bad "Env nach Erfolg: $(tr '\n' ' ' < "$renv")"; fi

printf 'X=1\n' > "$renv"
out="$(dbsh "$stubs"'; db_copy() { kill -TERM $$; sleep 1; }; db_replace "$E" 18 node2; echo DANACH' "$renv")"
if [[ "$out" == *RESUME* && "$out" != *DANACH* && "$out" != *SWITCH* ]] && ! grep -q PG_MAJOR "$renv"; then
  ok "Abbruch beim Kopieren: Anwendung läuft wieder, nichts umgestellt"; else bad "Abbruch beim Kopieren: $out"; fi

printf 'X=1\n' > "$renv"
out="$(dbsh "$stubs"'; db_switch() { echo "SWITCH $1 $2"; if [ "$1" = postgres:18 ]; then kill -HUP $$; sleep 1; fi; }; db_replace "$E" 18 node2' "$renv")"
if [[ "$out" == *"SWITCH postgres:17 alt"*RESUME* ]] && grep -qx PG_MAJOR=17 "$renv" && ! grep -q DB_SWITCH "$renv"; then
  ok "Abbruch beim Umschalten: zurück auf den alten Stand"; else bad "Abbruch beim Umschalten: $out | $(tr '\n' ' ' < "$renv")"; fi

mkdir -p "$T/envdir"
out="$(dbsh "$stubs"'; db_replace "$E" 18 node2' "$T/envdir")"
if [[ "$out" != *STOP* && "$out" != *SWITCH* ]]; then ok "Env-Datei nicht schreibbar: nichts angehalten"; else bad "nicht schreibbar: $out"; fi
if [ "$(dbsh 'db_env_set "$1" A 1 2>/dev/null && echo ja || echo nein' "$T/envdir")" = nein ]; then ok "db_env_set meldet Fehler"; else bad "db_env_set verschluckt Fehler"; fi

out="$(dbsh 'docker() { echo "$*" >&2; case "$*" in *--label-rm*) return 1 ;; esac; }; db_label alt neu && echo FERTIG')"
if [[ "$out" == *"--label-add labhub-db=true neu"* ]]; then ok "Label setzen auch ohne altes Label"; else bad "db_label: $out"; fi

fresh; fake_reset
rc=0; out="$(DB_SWITCH=node1 run "$T/w/scripts/swarm-deploy.sh")" || rc=$?
if [ "$rc" != 0 ] && [[ "$out" == *unterbrochen*node1* ]] && ! grep -qE 'stack deploy|config create' "$T/fake/calls"; then
  ok "Deploy lehnt nach unterbrochenem Umschalten ab"; else bad "Deploy trotz DB_SWITCH: $rc $out"; fi

fresh; fake_reset; printf 'OBJECT_STORE=fs\nDB_IN_STACK=true\n' > "$T/w/.env"
out="$(run "$T/w/deploy/swarm/move-db.sh" knoten2 --yes || true)"
has "$out" "--files-shared" "move-db.sh mit Dateien im Volume nur, wenn geteilt"

# Sicherungsziel als Pfad: auf dem Zielknoten muss es ihn geben.
mkdir -p "$T/bin2"
cat > "$T/bin2/docker" <<'DOCKER'
#!/usr/bin/env bash
case "$*" in
  *"{{.Description.Hostname}}"*) echo knoten2 ;;
  *"{{.Status.State}}"*) echo "ready active" ;;
  *"{{.Node}}"*) echo knoten1 ;;
  "service ps labhub_pathcheck"*) echo "Rejected 1 second ago|invalid mount config" ;;
  "service create"*|"service rm"*|"service logs"*) : ;;
  "service update"*|"service scale"*|"node update"*|"config create"*) echo "$*" >> "$FAKE/changed" ;;
  *) exit 1 ;;
esac
DOCKER
chmod +x "$T/bin2/docker"
fresh; fake_reset; printf 'DB_IN_STACK=true\nBACKUP_TARGET=/srv/sicherung\n' > "$T/w/.env"
rc=0; out="$(DB_JOB_TIMEOUT=4 FAKE="$T/fake" PATH="$T/bin2:$PATH" "$T/w/deploy/swarm/move-db.sh" knoten2 --yes 2>&1)" || rc=$?
if [ "$rc" != 0 ] && [[ "$out" == *"/srv/sicherung"*fehlt* ]] && [ ! -e "$T/fake/changed" ]; then
  ok "move-db.sh prüft das Sicherungsziel auf dem Zielknoten"; else bad "Zielpfad: $rc $out"; fi

# Ein laufendes Upgrade hält die Sperre, auch von einem anderen Manager aus gesehen.
out="$(run bash -c '. "$1/deploy/swarm/lock.sh"; STACK=labhub; LOCK_CREATED=1 LOCK_HOST=anderer LOCK_PID=1
  lock_migration_state() { echo "none -"; }; docker() { [ "$*" = "service inspect labhub_db-next" ]; }; lock_assess; echo "$LOCK_STATE"' _ "$ROOT" || true)"
if [ "$out" = busy ]; then ok "Sperre gilt während Upgrade und Umzug"; else bad "Sperre während Umzug: $out"; fi

# S3: die Zugangsdaten kommen nur mit OBJECT_STORE=s3 dazu; ein S3-Server ist nie Teil des Stacks.
ok_s3=1
for f in "$ROOT/deploy/swarm/stack.s3.yaml" "$ROOT/deploy/compose/compose.s3.yaml"; do grep -q '^ *image:' "$f" && ok_s3=0; done
if [ "$ok_s3" = 1 ]; then ok "S3-Overlays ohne eigenen S3-Server"; else bad "S3-Overlay bringt ein Image mit"; fi
if [ "$(grep '^version:' "$ROOT/deploy/swarm/stack.s3.yaml")" = "$(grep '^version:' "$ROOT/deploy/swarm/stack.yaml")" ]; then ok "stack.s3.yaml: version wie stack.yaml"; else bad "stack.s3.yaml: version passt nicht (docker stack deploy lehnt ab)"; fi
for mode in fs s3; do
  fresh; fake_reset; printf 'OBJECT_STORE=%s\nDB_IN_STACK=true\n' "$mode" > "$T/w/.env"
  run env OBJECT_STORE="$mode" "$T/w/scripts/swarm-deploy.sh" >/dev/null &
  s3_pid=$!
  for _ in $(seq 50); do grep -q 'stack deploy' "$T/fake/calls" && break; sleep 0.2; done
  kill "$s3_pid" 2>/dev/null || true; wait "$s3_pid" 2>/dev/null || true
  got=0; grep 'stack deploy' "$T/fake/calls" | grep -q 's3\.yaml' && got=1
  want=0; [ "$mode" != s3 ] || want=1
  if grep -q 'stack deploy' "$T/fake/calls" && [ "$got" = "$want" ]; then ok "swarm-deploy.sh mit OBJECT_STORE=$mode: S3-Overlay=$want"; else bad "swarm-deploy.sh mit OBJECT_STORE=$mode: S3-Overlay=$got"; fi
done

# ---- Cards D028238B / 632E142A: OBJECT_STORE=s3 is asked for, both keys become secrets and are rotated when changed ----
s3_answers() { # FILE ACCESS SECRET
  printf 'OBJECT_STORE=s3\nS3_ENDPOINT=https://s3.example.org\nS3_BUCKET=labhub\nS3_REGION=garage\nS3_ACCESS_KEY=%s\nS3_SECRET_KEY=%s\n' "$2" "$3" > "$1"
}
s3_setup() { run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 "$@"; }
is() { if [ "$(cat "$1" 2>/dev/null)" = "$2" ]; then ok "$3"; else bad "$3"; fi; }
silent() { if grep -qF -e AKIA- -e SECRET- <<< "$1" || grep -qF -e AKIA- -e SECRET- "$T/w/.env" "$T/fake/calls"; then bad "$2"; else ok "$2"; fi; }

fresh; fake_reset
if out="$(run env SETUP_OBJECT_STORE=s3 "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234)"; then bad "s3 without endpoint is refused"; else has "$out" S3_ENDPOINT "s3 without endpoint is refused"; fi
if out="$(run env SETUP_OBJECT_STORE=s3 SETUP_S3_ENDPOINT=https://s3.example.org SETUP_S3_BUCKET=labhub "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234)"; then bad "s3 without keys is refused"; else has "$out" S3_ACCESS_KEY "s3 without keys is refused"; fi

fresh; fake_reset; E="$T/w/.env"
s3_answers "$T/s3.answers" AKIA-ONE SECRET-ONE
out="$(s3_setup --answers-file "$T/s3.answers" || true)"
is "$T/fake/secrets/labhub_s3_access_key" AKIA-ONE "setup: access key is a secret"
is "$T/fake/secrets/labhub_s3_secret_key" SECRET-ONE "setup: secret key is a secret"
for l in OBJECT_STORE=s3 S3_ENDPOINT=https://s3.example.org S3_BUCKET=labhub S3_REGION=garage S3_ACCESS_KEY_SECRET=labhub_s3_access_key S3_SECRET_KEY_SECRET=labhub_s3_secret_key; do
  line "$E" "$l" "setup: $l"
done
silent "$out" "setup: key values only in the secrets"
out="$(s3_setup || true)"
if [ -s "$E" ] && [ ! -e "$T/fake/secrets/labhub_s3_access_key_v2" ]; then ok "second run without keys changes nothing"; else bad "second run without keys rotated"; fi
s3_answers "$T/s3.answers" AKIA-TWO SECRET-TWO
out="$(s3_setup --reconfigure --answers-file "$T/s3.answers" || true)"
is "$T/fake/secrets/labhub_s3_access_key_v2" AKIA-TWO "second run with new keys rotates the access key"
is "$T/fake/secrets/labhub_s3_secret_key_v2" SECRET-TWO "second run with new keys rotates the secret key"
line "$E" S3_ACCESS_KEY_SECRET=labhub_s3_access_key_v2 "env file names the new secret"
line "$E.retire" labhub_s3_access_key "old secret is marked for removal"
silent "$out" "rotation: key values only in the secrets"

out="$(printf 'AKIA-THREE\n' | run "$T/w/deploy/swarm/settings.sh" --secret S3_ACCESS_KEY || true)"
is "$T/fake/secrets/labhub_s3_access_key_v3" AKIA-THREE "settings --secret rotates the access key"
line "$E" S3_ACCESS_KEY_SECRET=labhub_s3_access_key_v3 "settings: env file names the new secret"
silent "$out" "settings: key value only in the secret"

fresh; fake_reset
run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 --stack lab2 >/dev/null || true
if run "$T/w/deploy/swarm/settings.sh" --set OBJECT_STORE=s3 >/dev/null; then bad "settings: s3 without endpoint and bucket refused"; else ok "settings: s3 without endpoint and bucket refused"; fi
if run "$T/w/deploy/swarm/settings.sh" --set S3_ENDPOINT=https://s3.example.org/path >/dev/null; then bad "settings: endpoint with path refused"; else ok "settings: endpoint with path refused"; fi
run "$T/w/deploy/swarm/settings.sh" --set OBJECT_STORE=s3 --set S3_ENDPOINT=https://s3.example.org --set S3_BUCKET=labhub >/dev/null || true
line "$E" OBJECT_STORE=s3 "settings: switch to s3"
printf 'AKIA-ONE\n' | run "$T/w/deploy/swarm/settings.sh" --secret S3_ACCESS_KEY >/dev/null || true
is "$T/fake/secrets/lab2_s3_access_key" AKIA-ONE "settings: first key gets the stack's secret name"
line "$E" S3_ACCESS_KEY_SECRET=lab2_s3_access_key "settings: env file names that secret"
# shellcheck disable=SC1091
out="$(cd "$T/w" && run bash -c '. deploy/swarm/secrets.sh; env_missing_secrets_report .env' || true)"
has "$out" labhub_s3_secret_key "update check names the missing S3 secret"

# Compose: files in compose/secrets (directory 0700; the files must be readable for the container user 10001)
fresh; fake_reset; E="$T/w/.env"; S="$T/w/deploy/compose/secrets"
printf 'AKIA-ONE\n' > "$T/ak"; printf 'SECRET-ONE\n' > "$T/sk"
out="$(run env LH_MODE=3 LH_IMAGE=lab-hub:test LH_OBJECT_STORE=s3 LH_S3_ENDPOINT=https://s3.example.org LH_S3_BUCKET=labhub LH_S3_ACCESS_KEY_FILE="$T/ak" LH_S3_SECRET_KEY_FILE="$T/sk" "$T/w/deploy/setup.sh" --non-interactive || true)"
is "$S/lh_s3_access_key" AKIA-ONE "compose setup: access key file"
is "$S/lh_s3_secret_key" SECRET-ONE "compose setup: secret key file"
# shellcheck disable=SC2012
if [ "$(ls -ld "$S" 2>/dev/null | cut -c1-10)" = drwx------ ]; then ok "compose: secrets directory 0700"; else bad "compose: secrets directory not 0700"; fi
for l in OBJECT_STORE=s3 S3_ENDPOINT=https://s3.example.org S3_BUCKET=labhub; do line "$E" "$l" "compose setup: $l"; done
has "$(cat "$T/fake/calls")" compose.s3.yaml "compose setup starts with compose.s3.yaml"
silent "$out" "compose setup: key values only in the files"
: > "$T/fake/calls"
printf 'AKIA-TWO\n' > "$T/in"
out="$(run "$T/w/deploy/settings.sh" --secret S3_ACCESS_KEY --apply < "$T/in" || true)"
is "$S/lh_s3_access_key" AKIA-TWO "compose settings --secret replaces the access key"
has "$(cat "$T/fake/calls")" compose.s3.yaml "compose apply uses compose.s3.yaml"
has "$(cat "$T/fake/calls")" "--force-recreate --no-deps backend worker" "compose apply recreates the services that read the keys"
silent "$out" "compose settings: key value only in the file"
if run "$T/w/deploy/settings.sh" --set S3_ACCESS_KEY=x >/dev/null; then bad "compose: key refused in .env"; else ok "compose: key refused in .env"; fi

# ---- Deploy-Branch ----
D="$T/export"
if (cd "$ROOT" && LH_DEPLOY_SRC="${LH_DEPLOY_SRC:-HEAD}" scripts/sync-deploy-branch.sh --export "$D" >/dev/null 2>&1); then ok "Deploy-Inhalt exportierbar"; else bad "Export fehlgeschlagen"; fi
for f in scripts/swarm-deploy.sh deploy/swarm/setup.sh deploy/swarm/update.sh deploy/swarm/move-db.sh deploy/swarm/backup-service.sh deploy/swarm/settings.sh deploy/swarm/takeover.sh deploy/swarm/changes.sh deploy/setup.sh deploy/update.sh; do
  if [ -x "$D/$f" ]; then ok "Deploy-Branch enthält $f"; else bad "Deploy-Branch ohne $f"; fi
done

# Card D028238B: every docs/*.md named in a file of the branch deploy is part of the branch
missing=""
# VORLAGE-DATEI[...] in docs/BETRIEB.md marks a file of the server template that lab-hub deliberately does not have.
for f in $(grep -rhv 'VORLAGE-DATEI\[' "$D" | grep -oE 'docs/[A-Za-z0-9_-]+\.md' | sort -u); do [ -f "$D/$f" ] || missing+=" $f"; done
if [ -z "$missing" ]; then ok "every referenced guide is in the branch deploy"; else bad "branch deploy without:$missing"; fi

# Acceptance f-4d318e30: the S3 guide points only at files the branch has, the README lists it, the hidden prompt names the key.
if grep -qE 'scripts/test-s3-server\.sh|cd backend' "$D/docs/ANLEITUNG-S3.md"; then bad "S3 guide points at files the branch does not have"; else ok "S3 guide without pointers into the source repository"; fi
has "$(cat "$D/README.md")" docs/ANLEITUNG-S3.md "README of the branch lists the S3 guide"
fresh; fake_reset
run "$T/w/deploy/swarm/setup.sh" --non-interactive --no-deploy --skip-checks --tag abc1234 >/dev/null || true
out="$(FAKE="$T/fake" PATH="$T/bin:$PATH" python3 -I -c '
import os, pty, sys, time
pid, fd = pty.fork()
if pid == 0: os.execv(sys.argv[1], [sys.argv[1], "--secret", "S3_ACCESS_KEY"])
seen = b""
while True:
    try: chunk = os.read(fd, 4096)
    except OSError: break
    if not chunk: break
    seen += chunk
    if seen.endswith(b": "): time.sleep(0.5); os.write(fd, b"AKIA-TTY\n"); seen += b"\n"
print(seen.decode())
' "$T/w/deploy/swarm/settings.sh" 2>&1 || true)"
has "$out" "S3-Zugangsschlüssel (S3_ACCESS_KEY) (Eingabe wird nicht angezeigt)" "settings --secret names the key in words"
silent "$out" "typed key is not echoed"

# ---- Rollback to a version that does not know the newest job kind (card 6C642911) ----
# Runs the worker start command of each stack file against a fake of the old image: like the real one it refuses the
# whole list when it contains an unknown kind.
mkdir -p "$T/oldimg"
cat > "$T/oldimg/docker-entrypoint.sh" <<'OLD'
#!/bin/sh
unknown=
for k in $(echo "$3" | tr , ' '); do
  case " $KNOWN " in *" $k "*) ;; *) unknown="$unknown${unknown:+,}$k" ;; esac
done
if [ -n "$unknown" ]; then echo "Kein Handler für: $unknown" >&2; exit 1; fi
echo "started $3"
OLD
chmod +x "$T/oldimg/docker-entrypoint.sh"
# Prints entrypoint script, then "--" and the command list of the worker service (compose interpolation: $$ is $).
worker_start() { # FILE KNOWN
  local script list
  script="$(awk '/^  worker:/ {w=1; next} w && /^  [^ ]/ {w=0} w && /^      - \|/ {s=1; next} s && !/^        / && !/^$/ {s=0} s {sub(/^        /,""); gsub(/\$\$/,"$"); print}' "$1")"
  list="$(awk '/^  worker:/ {w=1; next} w && /^  [^ ]/ {w=0} w && /^    command:/' "$1" | sed 's/.*--kinds"*, "//; s/"\]$//')"
  KNOWN="$2" PATH="$T/oldimg:$PATH" /bin/sh -c "${script:-exec docker-entrypoint.sh \"\$@\"}" worker worker --kinds "$list" 2>&1
}
for f in deploy/swarm/stack.yaml deploy/compose/compose.yaml; do
  all="$(awk '/^  worker:/ {w=1; next} w && /^  [^ ]/ {w=0} w && /^    command:/' "$ROOT/$f" | sed 's/.*--kinds"*, "//; s/"\]$//' | tr , ' ')"
  older="$(echo "$all" | tr ' ' '\n' | grep -vx webhook.deliver | tr '\n' ' ')"
  out="$(worker_start "$ROOT/$f" "$older" || true)"
  has "$out" "started $(echo $older | tr ' ' ,)" "$f: older worker starts with the kinds it knows"
  has "$out" "does not know job kind webhook.deliver" "$f: skipped kind is logged"
  out="$(worker_start "$ROOT/$f" "$all" || true)"
  has "$out" "started $(echo $all | tr ' ' ,)" "$f: current worker starts with the full list"
  if grep -qF "skipping" <<< "$out"; then bad "$f: current worker skips a kind"; else ok "$f: current worker skips nothing"; fi
done

# ---- Internal webhook targets: settable like the DMS switch (card 6C642911) ----
fresh
printf 'LABHUB_IMAGE_TAG=sha-abc1234\nDB_IN_STACK=true\n' > "$T/w/.env"
out="$(run "$T/w/deploy/swarm/settings.sh" --list || true)"
has "$out" "WEBHOOK_ALLOW_INTERNAL_TARGETS" "swarm settings --list names the webhook switch"
out="$(run "$T/w/deploy/swarm/settings.sh" --set WEBHOOK_ALLOW_INTERNAL_TARGETS=true || true)"
line "$T/w/.env" WEBHOOK_ALLOW_INTERNAL_TARGETS=true "swarm settings --set stores the webhook switch"
out="$(run "$T/w/deploy/swarm/settings.sh" --set WEBHOOK_ALLOW_INTERNAL_TARGETS=vielleicht || true)"
line "$T/w/.env" WEBHOOK_ALLOW_INTERNAL_TARGETS=true "swarm settings rejects a non-boolean webhook switch"
printf 'LABHUB_STACK=labhub\nLABHUB_IMAGE=reg/lab-hub:x\n' > "$T/w/compose.env"
out="$(run "$T/w/deploy/settings.sh" --env-file "$T/w/compose.env" --set WEBHOOK_ALLOW_INTERNAL_TARGETS=vielleicht || true)"
has "$out" "true oder false" "compose settings rejects a non-boolean webhook switch"

# ---- Card 7B6E2581: nothing set must reach the hub as "not set" (own network allowed), a written default would turn into an explicit true or false ----
for f in deploy/compose/compose.yaml deploy/swarm/stack.yaml deploy/swarm/stack.pinned.yaml; do
  for v in DMS_ALLOW_INTERNAL_TARGETS WEBHOOK_ALLOW_INTERNAL_TARGETS; do
    # shellcheck disable=SC2016 # the literal text of the file
    other="$(grep "$v:" "$ROOT/$f" | grep -vF "$v: \${$v:-}" || true)"
    if [ -n "$other" ]; then bad "$f passes $v on unchanged"; else ok "$f passes $v on unchanged"; fi
  done
done
fresh
printf 'LABHUB_IMAGE_TAG=sha-abc1234\nDB_IN_STACK=true\n' > "$T/w/.env"
out="$(run "$T/w/deploy/swarm/settings.sh" --list || true)"
if grep -qE '^DMS_ALLOW_INTERNAL_TARGETS +\(leer\)' <<< "$out"; then ok "swarm settings shows the switch as empty by default"; else bad "swarm settings shows the switch as empty by default"; fi
out="$(run "$T/w/deploy/swarm/settings.sh" --info DMS_ALLOW_INTERNAL_TARGETS || true)"
has "$out" "fremde Firmen" "swarm settings explains when to block the own network"

[ "$fail" = 0 ] && echo "test-swarm-deploy: ok" || echo "test-swarm-deploy: Fehler"
exit $fail
