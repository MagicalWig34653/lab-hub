#!/usr/bin/env bash
# Ersteinrichtung von LAB hub auf einem einzelnen Docker-Host (Compose). Docker Swarm richtet jetzt deploy/swarm/setup.sh ein;
# dieser Befehl reicht die Betriebsarten 1 und 2 mit einem Hinweis dorthin weiter (gleiche LH_*-Variablen).
#
# Betriebsarten:
#   1  Docker Swarm, PostgreSQL im Stack     -> deploy/swarm/setup.sh
#   2  Docker Swarm, externe PostgreSQL      -> deploy/swarm/setup.sh
#   3  Einzelner Docker-Host (Compose), PostgreSQL im Compose-Projekt
#
# Aufruf: deploy/setup.sh [--dry-run] [--non-interactive] [--save-generated DIR]   Später ändern: deploy/settings.sh
#   --dry-run          nichts schreiben, keine Docker-Aufrufe; zeigt nur den Plan (Passwörter werden nie ausgegeben)
#   --non-interactive  keine Fragen; Werte aus Umgebungsvariablen LH_* (siehe unten), fehlende Pflichtwerte sind ein Fehler
#   --save-generated   erzeugte Geheimnisse zusätzlich in dieses Verzeichnis schreiben (Modus 0600), z. B. für den Passwortmanager
#
# Umgebungsvariablen für --non-interactive: LH_MODE (1|2|3), LH_STACK, LH_IMAGE, LH_DOMAIN, LH_HTTPS (yes|no),
#   LH_DB_HOST, LH_DB_PORT, LH_DB_NAME, LH_DB_USER, LH_DB_PASSWORD_FILE (externe DB),
#   LH_BACKEND_PORT, LH_BACKEND_BIND (nur Betriebsart 3), LH_OBJECT_STORE (fs|db, Standard fs auf dem
#   Volume labhub-objects; s3 = S3-Server außerhalb), LH_LABEL_DB_NODE (yes|no), LH_START (yes|no).
#   Bei s3: LH_S3_ENDPOINT, LH_S3_BUCKET, LH_S3_REGION, LH_S3_ACCESS_KEY_FILE, LH_S3_SECRET_KEY_FILE
#   (Betriebsart 1 und 2: SETUP_S3_…, siehe deploy/swarm/setup.sh --help).
# Geheimnisse werden nie ausgegeben und nie als Kommandozeilenargument übergeben.
set -euo pipefail
umask 077

DRY=0; NONINT=0; SAVE_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --non-interactive) NONINT=1; shift ;;
    --save-generated) SAVE_DIR="${2:?Wert für --save-generated fehlt}"; shift 2 ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
  esac
done

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=swarm/secrets.sh
. "$HERE/swarm/secrets.sh"
ENV_FILE="$(cd "$HERE/.." && pwd)/.env"
die() { echo "Fehler: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 wird benötigt"; }

# ask VAR "Frage" "Standard" [LH_NAME]: Wert aus LH_NAME, sonst Frage, sonst Standard
ask() {
  local var="$1" prompt="$2" default="${3:-}" envname="${4:-}" value=""
  if [ -n "$envname" ] && [ -n "${!envname:-}" ]; then value="${!envname}"
  elif [ "$NONINT" = 1 ]; then value="$default"
  else
    read -r -p "$prompt${default:+ [$default]}: " value || true
    value="${value:-$default}"
  fi
  printf -v "$var" '%s' "$value"
}
confirm() { # confirm "Frage" default(y|n) [LH_NAME]
  local answer="" default="${2:-n}" envname="${3:-}"
  if [ -n "$envname" ] && [ -n "${!envname:-}" ]; then answer="${!envname}"
  elif [ "$NONINT" = 1 ]; then answer="$default"
  else read -r -p "$1 [$( [ "$default" = y ] && echo J/n || echo j/N )]: " answer || true; fi
  case "${answer:-$default}" in j|J|y|Y|yes|ja|Ja) return 0 ;; n|N|no|nein) return 1 ;; *) [ "$default" = y ] ;; esac
}
validate_name() { [[ "$2" =~ ^[A-Za-z0-9_.-]+$ ]] || die "$1: nur Buchstaben, Ziffern, _ . - erlaubt"; }
random_password() { openssl rand -base64 36 | tr -d '/+=\n' | cut -c1-40; }

say "LAB hub – Einrichtung"
say "----------------------"
say "1) Docker Swarm, PostgreSQL im Stack"
say "2) Docker Swarm, externe PostgreSQL"
say "3) Einzelner Docker-Host (Compose), PostgreSQL im Compose-Projekt"
ask MODE "Betriebsart" "1" LH_MODE
case "$MODE" in 1|2|3) ;; *) die "Betriebsart muss 1, 2 oder 3 sein" ;; esac

if [ "$MODE" != 3 ]; then
  say ""
  say "Hinweis: deploy/setup.sh heißt jetzt deploy/swarm/setup.sh (Docker Swarm). Ich rufe es jetzt auf."
  # LH_* -> Antworten des neuen Skripts (SETUP_<NAME>)
  pass() { [ -z "${!1:-}" ] || export "SETUP_$2=${!1}"; }
  pass LH_STACK LABHUB_STACK; pass LH_DOMAIN PUBLIC_DOMAIN
  pass LH_BACKEND_PORT BACKEND_PORT; pass LH_OBJECT_STORE OBJECT_STORE; pass LH_DB_HOST DB_HOST; pass LH_DB_PORT DB_PORT
  pass LH_DB_NAME DB_NAME; pass LH_DB_USER DB_USER; pass LH_DB_PASSWORD_FILE DB_PASSWORD_FILE
  pass LH_LABEL_DB_NODE LABEL_DB_NODE; pass LH_DB_NODE DB_NODE
  pass LH_S3_ENDPOINT S3_ENDPOINT; pass LH_S3_BUCKET S3_BUCKET; pass LH_S3_REGION S3_REGION
  pass LH_S3_ACCESS_KEY_FILE S3_ACCESS_KEY_FILE; pass LH_S3_SECRET_KEY_FILE S3_SECRET_KEY_FILE
  if [ "$MODE" = 1 ]; then export SETUP_DB_IN_STACK=true; else export SETUP_DB_IN_STACK=false; fi
  if [ -n "${LH_IMAGE:-}" ]; then
    img="$LH_IMAGE"
    if [[ "${img##*/}" == *:* ]]; then export SETUP_LABHUB_IMAGE_TAG="${img##*:}"; img="${img%:*}"; else export SETUP_LABHUB_IMAGE_TAG=latest; fi
    [ "$img" = ghcr.io/magicalwig34653/lab-hub ] || export SETUP_LABHUB_IMAGE_REPO="$img"
  fi
  if [ -n "${LH_HTTPS:-}" ] && [ -n "${LH_DOMAIN:-}" ]; then
    case "$LH_HTTPS" in n|N|no|nein) export SETUP_PUBLIC_URL="http://$LH_DOMAIN" ;; *) export SETUP_PUBLIC_URL="https://$LH_DOMAIN" ;; esac
  fi
  args=()
  [ "$DRY" = 0 ] || args+=(--dry-run)
  [ "$NONINT" = 0 ] || args+=(--non-interactive)
  [ -z "$SAVE_DIR" ] || args+=(--save-generated "$SAVE_DIR")
  case "${LH_START:-}" in n|N|no|nein) args+=(--no-deploy) ;; esac
  exec "$HERE/swarm/setup.sh" ${args[@]+"${args[@]}"}
fi
[ "$DRY" = 1 ] || need docker
need openssl

ask STACK "Name des Stacks/Projekts" "labhub" LH_STACK; validate_name "Stackname" "$STACK"
ask IMAGE "Container-Image des Backends (z. B. ghcr.io/ORG/lab-hub:latest)" "" LH_IMAGE
[ -n "$IMAGE" ] || die "Image fehlt (noch kein Registry-Image? dann lokal bauen und hier den lokalen Namen angeben)"
ask DOMAIN "Öffentliche Domain (z. B. hub.example.org, ohne https://)" "localhost" LH_DOMAIN
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+$ ]] || die "Domain ungültig"
if [ "$DOMAIN" = "localhost" ]; then HTTPS_DEFAULT=n; else HTTPS_DEFAULT=y; fi
if confirm "Wird die Domain über HTTPS (Reverse Proxy mit TLS) erreicht?" "$HTTPS_DEFAULT" LH_HTTPS; then SCHEME=https; else SCHEME=http; fi
PUBLIC_URL="$SCHEME://$DOMAIN"
WEBAUTHN_RP_ID="$DOMAIN"
say "  Hinweis: Die Passkey-Domain ($WEBAUTHN_RP_ID) lässt sich später nicht ändern, ohne alle Passkeys zu entwerten."

ask OBJECT_STORE "Objektspeicher (fs = Volume labhub-objects, db = in PostgreSQL, s3 = S3-Server außerhalb)" "fs" LH_OBJECT_STORE
case "$OBJECT_STORE" in fs|db|s3) ;; *) die "Objektspeicher: fs, db oder s3 (docs/ANLEITUNG-S3.md)" ;; esac
# shellcheck disable=SC2034 # filled by key_value, written through ${!var}
S3_ACCESS_KEY="" S3_SECRET_KEY=""
if [ "$OBJECT_STORE" = s3 ]; then
  say "  Der S3-Server läuft außerhalb; Bucket und Zugangsschlüssel legen Sie dort an (docs/ANLEITUNG-S3.md)."
  ask S3_ENDPOINT "Adresse des S3-Servers" "" LH_S3_ENDPOINT; s3_valid_endpoint "$S3_ENDPOINT" || die "S3_ENDPOINT: $S3_ENDPOINT_HINT"
  ask S3_BUCKET "Name des vorhandenen Buckets" "" LH_S3_BUCKET; s3_valid_bucket "$S3_BUCKET" || die "S3_BUCKET: $S3_BUCKET_HINT"
  ask S3_REGION "Region (leer = us-east-1)" "" LH_S3_REGION; s3_valid_region "$S3_REGION" || die "S3_REGION: Buchstaben, Ziffern, _ -"
  # key_value VAR "Label": from LH_<VAR>_FILE, else typed (hidden); never from an argument or the .env
  key_value() {
    local var="$1" file="LH_$1_FILE" value=""
    if [ -n "${!file:-}" ]; then [ -r "${!file}" ] || die "$file nicht lesbar"; value="$(tr -d '\r\n' < "${!file}")"
    elif [ "$DRY" = 1 ]; then value=dry-run
    elif [ "$NONINT" = 0 ]; then sec_read_hidden "$2" || die "Eingabe abgebrochen"; value="$SECRET_VALUE"
    fi
    [ -n "$value" ] || die "$var fehlt ($file angeben)"
    printf -v "$var" '%s' "$value"
  }
  key_value S3_ACCESS_KEY "S3-Zugangsschlüssel"
  key_value S3_SECRET_KEY "S3-Geheimschlüssel"
fi

DB_NAME=labhub; DB_USER=labhub; DB_PORT=5432; DB_HOST=db
ask DB_NAME "Datenbankname" "$DB_NAME" LH_DB_NAME; validate_name "Datenbankname" "$DB_NAME"
ask DB_USER "Datenbankbenutzer" "$DB_USER" LH_DB_USER; validate_name "Datenbankbenutzer" "$DB_USER"

BACKEND_PORT=8080; BACKEND_BIND=127.0.0.1
ask BACKEND_PORT "Port des Backends" "$BACKEND_PORT" LH_BACKEND_PORT; [[ "$BACKEND_PORT" =~ ^[0-9]+$ ]] || die "Port: Zahl"
ask BACKEND_BIND "Lokale Adresse des Backends" "$BACKEND_BIND" LH_BACKEND_BIND; [[ "$BACKEND_BIND" =~ ^[0-9A-Za-z.:-]+$ ]] || die "Adresse ungültig"
# WP-PA7: Probelauf auf localhost ohne Proxy (z. B. per SSH-Tunnel): der Browser ruft das Backend selbst auf, die Herkunft des Passkeys
# enthält den Port. Hinter einem TLS-Proxy mit echter Domain bleibt PUBLIC_URL ohne Backend-Port.
if [ "$DOMAIN" = "localhost" ] && [ "$SCHEME" = http ] && [ "$BACKEND_PORT" != 80 ]; then PUBLIC_URL="$PUBLIC_URL:$BACKEND_PORT"; fi

say ""
say "Zusammenfassung"
say "  Betriebsart:      $MODE   Stack: $STACK   Image: $IMAGE"
say "  Adresse:          $PUBLIC_URL   (Passkey-Domain: $WEBAUTHN_RP_ID)"
say "  Port:             $BACKEND_PORT   Objektspeicher: $OBJECT_STORE"
[ "$OBJECT_STORE" != s3 ] || say "  S3:               $S3_ENDPOINT   Bucket: $S3_BUCKET   Schlüssel: als Secret-Dateien"
say "  Datenbank:        $DB_USER@$DB_HOST:$DB_PORT/$DB_NAME   Passwort: erzeugt"
say "  Dateien:          $ENV_FILE, $HERE/compose/secrets/"
[ "$DRY" = 1 ] && { say ""; say "Trockenlauf: nichts geschrieben, nichts gestartet."; exit 0; }
for f in "$ENV_FILE" "$HERE/.env"; do
  [ ! -e "$f" ] || die "$f existiert bereits; bitte prüfen oder verschieben (setup.sh überschreibt nichts)"
done
confirm "Fortfahren?" y LH_PROCEED || die "Abgebrochen"

# Geheimnisse erzeugen (nie ausgeben)
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
random_password | tr -d '\n' > "$TMP/lh_db_password"
openssl rand -base64 32 | tr -d '\n' > "$TMP/lh_secret_key"

if [ -n "$SAVE_DIR" ]; then
  mkdir -p "$SAVE_DIR"; chmod 700 "$SAVE_DIR"
  for f in lh_db_password lh_secret_key; do [ ! -e "$SAVE_DIR/$f" ] || die "$SAVE_DIR/$f existiert bereits"; cp "$TMP/$f" "$SAVE_DIR/$f"; chmod 600 "$SAVE_DIR/$f"; done
  say "Geheimnisse gespeichert in $SAVE_DIR (Modus 0600). Docker zeigt Secrets später nicht mehr an."
else
  say "Hinweis: Ohne --save-generated sind erzeugte Geheimnisse später nicht mehr lesbar. Für Datenbank-Backups und Wiederherstellung unbedingt sichern."
fi

mkdir -p "$HERE/compose/secrets"; chmod 700 "$HERE/compose/secrets"
# WP-PA7: Auf Linux bleiben Besitzer und Modus der Host-Datei im Container erhalten; die Container laufen als UID 10001 und könnten 0600-Dateien
# des Host-Nutzers nicht lesen ("Secret-Datei … nicht lesbar"). Deshalb 0644 in einem Verzeichnis, das nur der Besitzer betreten darf (0700).
for f in lh_db_password lh_secret_key; do [ ! -e "$HERE/compose/secrets/$f" ] || die "compose/secrets/$f existiert bereits"; cp "$TMP/$f" "$HERE/compose/secrets/$f"; chmod 644 "$HERE/compose/secrets/$f"; done

if [ "$OBJECT_STORE" = s3 ]; then
  for f in lh_s3_access_key lh_s3_secret_key; do
    var="S3_${f#lh_s3_}"; var="$(printf '%s' "$var" | tr '[:lower:]' '[:upper:]')"
    printf '%s' "${!var}" > "$HERE/compose/secrets/$f"; chmod 644 "$HERE/compose/secrets/$f"
  done
fi

cat > "$ENV_FILE" <<EOF
# Von deploy/setup.sh erzeugt. Enthält keine Passwörter (die liegen in compose/secrets/).
LABHUB_STACK=$STACK
LABHUB_IMAGE=$IMAGE
LABHUB_WORKER_IMAGE=${IMAGE}-worker
PUBLIC_URL=$PUBLIC_URL
WEBAUTHN_RP_ID=$WEBAUTHN_RP_ID
BACKEND_PORT=$BACKEND_PORT
OBJECT_STORE=$OBJECT_STORE
DB_HOST=$DB_HOST
DB_PORT=$DB_PORT
DB_NAME=$DB_NAME
DB_USER=$DB_USER
BACKEND_BIND=$BACKEND_BIND
EOF
COMPOSE_FILES=(-f "$HERE/compose/compose.yaml")
if [ "$OBJECT_STORE" = s3 ]; then
  printf 'S3_ENDPOINT=%s\nS3_BUCKET=%s\nS3_REGION=%s\n' "$S3_ENDPOINT" "$S3_BUCKET" "$S3_REGION" >> "$ENV_FILE"
  COMPOSE_FILES+=(-f "$HERE/compose/compose.s3.yaml")
fi
chmod 600 "$ENV_FILE"
say "Konfiguration geschrieben: $ENV_FILE"

confirm "Jetzt starten?" y LH_START || { say "Später starten: siehe deploy/README.md"; exit 0; }
set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a
docker compose --env-file "$ENV_FILE" "${COMPOSE_FILES[@]}" up -d
if [ "$OBJECT_STORE" = s3 ]; then
  for _ in $(seq 1 60); do curl -fsS --max-time 3 "http://$BACKEND_BIND:$BACKEND_PORT/ready" >/dev/null 2>&1 && break; sleep 2; done
  storage_check docker compose --env-file "$ENV_FILE" "${COMPOSE_FILES[@]}" exec -T backend docker-entrypoint.sh ||
    die "Gestartet, aber der S3-Speicher funktioniert nicht: Hochladen schlägt fehl. Angaben mit deploy/settings.sh korrigieren (docs/ANLEITUNG-S3.md)."
fi
say "Gestartet: $PUBLIC_URL (lokal ${BACKEND_BIND:-127.0.0.1}:${BACKEND_PORT:-8080}); Reverse Proxy mit TLS davorschalten."
say "Erstes Konto: deploy/settings.sh --setup-token new --apply zeigt das Einrichtungs-Token, dann $PUBLIC_URL/setup öffnen."
