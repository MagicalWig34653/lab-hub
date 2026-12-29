#!/usr/bin/env bash
# Setup wizard for a production Docker Swarm: asks for (or reads) all settings of the lab-hub stack, validates them,
# writes the env file (.env in the project root, mode 600, gitignored), creates the Swarm secrets, deploys
# (migration first, then rollout via scripts/swarm-deploy.sh) and verifies readiness.
#
# Usage: deploy/swarm/setup.sh [options]
#   --env-file FILE      env file to write and, when it exists, to read as defaults (default: .env in the project root)
#   --answers-file FILE  KEY=VALUE answers (same names as in the env file, plus the secret values DB_PASSWORD (or
#                        DB_PASSWORD_FILE), SECRET_KEY, SETUP_TOKEN, and PUBLIC_DOMAIN, CHECK_NETWORK, SWARM_ADVERTISE_ADDR,
#                        DB_NODE (hostname or id of the node the database is pinned to, default: this node)); the file is parsed, never executed. With OBJECT_STORE=s3 also S3_ENDPOINT,
#                        S3_BUCKET, S3_REGION and S3_ACCESS_KEY, S3_SECRET_KEY (or *_FILE). A key given for an existing
#                        secret replaces it under a new name (rotation).
#   --non-interactive    never prompt; take answers (file, SETUP_<KEY> env vars, existing env file, defaults)
#   --reconfigure        prompt again for every value, existing env values are the defaults
#                        (without it an existing env file is reused as is: idempotent re-run)
#   --stack NAME         stack name (default: labhub)
#   --tag TAG            image tag instead of the newest <sha> tag
#   --swarm-init         non-interactive: run `docker swarm init` when no swarm is active
#   --skip-checks        skip the connectivity check of an external database
#   --no-deploy          write env file and create secrets only
#   --dry-run            no docker calls, no secrets; shows the plan and writes the env file to a temp directory
#   --save-generated DIR also write generated secrets into this directory (mode 600), for the password manager
#   --yes                do not ask for the final confirmation
# Secret values are never written to the env file and never printed (except a generated setup token, once).
# TLS and the reverse proxy are external.
# An installation of the old deploy/setup.sh (deploy/.env) is not set up again: deploy/swarm/update.sh takes it over.
#
# Abweichungen von Todolino (Karte 612327B0): PostgreSQL, wahlweise im Stack (Entscheidung F2); Worker und Objektspeicher;
# keine Apple-/Push-/Mail-Fragen (gibt es in lab-hub nicht; S3 wird
# bei OBJECT_STORE=s3 abgefragt); --save-generated, weil man den Schlüssel SECRET_KEY zum
# Wiederherstellen eines Backups braucht und Docker ihn nicht mehr herausgibt.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENV_FILE=""   # Standard: <Wurzel>/.env (env_default_file)
ANSWERS_FILE=""
NONINTERACTIVE=0
RECONFIGURE=0
STACK_ARG=""
TAG_ARG=""
SWARM_INIT=0
SKIP_CHECKS=0
NO_DEPLOY=0
DRY=0
YES=0
SAVE_DIR=""

# shellcheck source=secrets.sh
. "$SCRIPT_DIR/secrets.sh"
# shellcheck source=takeover.sh
. "$SCRIPT_DIR/takeover.sh"
# shellcheck source=db.sh
. "$SCRIPT_DIR/db.sh"

while [ $# -gt 0 ]; do
  case "$1" in
    --env-file) need_value "$@"; ENV_FILE="$2"; shift 2 ;;
    --answers-file) need_value "$@"; ANSWERS_FILE="$2"; shift 2 ;;
    --non-interactive) NONINTERACTIVE=1; shift ;;
    --reconfigure) RECONFIGURE=1; shift ;;
    --stack) need_value "$@"; STACK_ARG="$2"; shift 2 ;;
    --tag) need_value "$@"; TAG_ARG="$2"; shift 2 ;;
    --swarm-init) SWARM_INIT=1; shift ;;
    --skip-checks) SKIP_CHECKS=1; shift ;;
    --no-deploy) NO_DEPLOY=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --save-generated) need_value "$@"; SAVE_DIR="$2"; shift 2 ;;
    -y|--yes) YES=1; shift ;;
    -h|--help) sed -n '2,33p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
  esac
done

START_TIME=$(date +%s)
elapsed() { local t=$(( $(date +%s) - START_TIME )); printf '%02d:%02d' $((t / 60)) $((t % 60)); }
say() { printf '[%s] %s\n' "$(elapsed)" "$*"; }
warn() { printf '[%s] WARNUNG: %s\n' "$(elapsed)" "$*" >&2; }
die() { echo "[$(elapsed)] Fehler: $*" >&2; exit 1; }
STEP=0
step() { STEP=$((STEP + 1)); printf '\n[%s] == Schritt %d: %s\n' "$(elapsed)" "$STEP" "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 wird benötigt, ist aber nicht installiert"; }
interactive() { [ "$NONINTERACTIVE" = 0 ] && [ -t 0 ]; }
if [ "$NONINTERACTIVE" = 0 ] && [ ! -t 0 ]; then
  die "keine Terminal-Eingabe: --non-interactive mit --answers-file verwenden"
fi

# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

# ---------------------------------------------------------------- answer sources
# Parsed KEY=VALUE files (never sourced): answers go to A_<KEY>, the existing env file to E_<KEY>.
parse_kv() { # file prefix
  local file="$1" prefix="$2" line key val
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *=*) ;; *) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    key="${key#"${key%%[![:space:]]*}"}"; key="${key%"${key##*[![:space:]]}"}"
    [[ "$key" =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
    case "$val" in \"*\") val="${val#\"}"; val="${val%\"}" ;; \'*\') val="${val#\'}"; val="${val%\'}" ;; esac
    printf -v "${prefix}${key}" '%s' "$val"
  done < "$file"
}
if [ -z "$ENV_FILE" ]; then
  ENV_FILE="$(env_default_file "$REPO_ROOT")"
  if ! env_is_install "$ENV_FILE" && grep -q '^LABHUB_MODE=[12]' "$REPO_ROOT/deploy/.env" 2>/dev/null; then
    die "Hier gibt es schon eine Installation (deploy/.env). Übernehmen und aktualisieren: deploy/swarm/update.sh"
  fi
  ! env_is_old_layout "$ENV_FILE" || die "${ENV_FILE} gehört zu einer Compose-Installation oder den früheren Skripten. Aktualisieren: deploy/update.sh (nichts geändert)."
  env_default_note "$REPO_ROOT" "$ENV_FILE"
fi
HAVE_ENV=0
if [ -f "$ENV_FILE" ]; then HAVE_ENV=1; parse_kv "$ENV_FILE" E_; fi
if [ -n "$ANSWERS_FILE" ]; then
  [ -f "$ANSWERS_FILE" ] || die "Antwortdatei nicht gefunden: $ANSWERS_FILE"
  parse_kv "$ANSWERS_FILE" A_
fi
if [ "$HAVE_ENV" = 1 ]; then
  if ! incomplete_msg="$(env_incomplete_report "$ENV_FILE" 2>&1)"; then
    echo "$incomplete_msg"; echo "Das Skript übernimmt die vorhandenen Werte und fragt nur nach den fehlenden."
  fi
fi
REUSE=0
if [ "$HAVE_ENV" = 1 ] && [ "$RECONFIGURE" = 0 ]; then REUSE=1; fi

# Value precedence: answers file > SETUP_<KEY> environment > existing env file > default.
# Sets SRC to the origin ("answer", "env", "existing" or "default") and echoes the value.
SRC=default
LV=""
lookup() { # key default -> LV (value) and SRC; not for use inside $(...)
  local k="$1" d="$2" v
  v="A_$k"; if [ -n "${!v+x}" ]; then SRC=answer; LV="${!v}"; return 0; fi
  v="SETUP_$k"; if [ -n "${!v+x}" ]; then SRC="env"; LV="${!v}"; return 0; fi
  v="E_$k"; if [ -n "${!v+x}" ]; then SRC=existing; LV="${!v}"; return 0; fi
  SRC=default; LV="$d"
}
get() { lookup "$@"; printf '%s' "$LV"; } # value only (safe in $(...))
# valid_<name> functions return 0/1 and print a hint to stderr on failure.
ask() { # VAR "German prompt" default validator [explanation]
  local var="$1" prompt="$2" def="$3" validator="$4" help="${5:-}" cur val src
  lookup "$var" "$def"; cur="$LV"; src="$SRC"
  if [ "$NONINTERACTIVE" = 1 ] || { [ "$REUSE" = 1 ] && [ "$src" != default ]; } || [ "$src" = answer ] || [ "$src" = env ]; then
    if "$validator" "$cur" 2>/dev/null; then printf -v "$var" '%s' "$cur"; return 0; fi
    if [ "$NONINTERACTIVE" = 1 ] || [ "$src" = answer ] || [ "$src" = env ]; then
      "$validator" "$cur" || true
      die "ungültiger oder fehlender Wert für $var ('$cur', Quelle: $src)"
    fi
  fi
  [ -z "$help" ] || printf '\n%s\n' "$help"
  while :; do
    printf '%s [%s]: ' "$prompt" "$cur"
    IFS= read -r val || die "Eingabe abgebrochen"
    val="${val:-$cur}"
    if "$validator" "$val"; then printf -v "$var" '%s' "$val"; return 0; fi
  done
}
confirm() { # prompt default(y|n) -> 0 for yes
  local prompt="$1" def="$2" a hint='[j/N]'
  [ "$def" = y ] && hint='[J/n]'
  if ! interactive; then [ "$def" = y ]; return; fi
  printf '%s %s ' "$prompt" "$hint"
  IFS= read -r a || die "Eingabe abgebrochen"
  a="${a:-$def}"
  case "$a" in y|Y|j|J|ja|Ja|yes) return 0 ;; *) return 1 ;; esac
}

# ---------------------------------------------------------------- validators
bad() { echo "  ungültig: $*" >&2; return 1; }
valid_stack() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,40}$ ]] || bad "Stack-Name: Kleinbuchstaben, Ziffern, '-', beginnt mit Buchstabe"; }
valid_tag() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || bad "Image-Tag (z. B. abc1234, 1.2.0, latest)"; }
valid_host() { [[ "$1" =~ ^[A-Za-z0-9_]([A-Za-z0-9_.-]*[A-Za-z0-9_])?$ ]] || bad "Hostname oder IPv4-Adresse"; }
valid_domain() { { valid_host "$1" 2>/dev/null && { [[ "$1" == *.* ]] || [ "$1" = localhost ]; } && [ "$1" = "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" ]; } || bad "Domain in Kleinbuchstaben, z. B. hub.example.org"; }
valid_origin() {
  local o="$1" hostport host
  [[ "$o" =~ ^https?://[a-z0-9.-]+(:[0-9]{1,5})?$ ]] || { bad "Adresse wie https://hub.example.org (ohne Pfad und Schrägstrich am Ende)"; return 1; }
  hostport="${o#*://}"; host="${hostport%%:*}"
  case "$host" in
    "$WEBAUTHN_RP_ID"|*."$WEBAUTHN_RP_ID") ;;
    *) bad "Host '$host' muss die Passkey-Domain '$WEBAUTHN_RP_ID' sein oder darunter liegen"; return 1 ;;
  esac
}
valid_port() { { [[ "$1" =~ ^[0-9]{1,5}$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; } || bad "Port 1-65535"; }
valid_ident() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$ ]] || bad "Name aus Buchstaben, Ziffern, _ . -"; }
valid_bool() { [[ "$1" == true || "$1" == false ]] || bad "true oder false"; }
valid_target() { [[ "$1" = labhub-backups || "$1" =~ ^/[A-Za-z0-9_./-]+$ ]] || bad "labhub-backups oder ein absoluter Pfad ohne Leerzeichen"; }
valid_db_node() {
  [ "$DRY" = 0 ] || return 0
  db_node_info "$1" >/dev/null || { bad "Knoten '$1' gibt es nicht oder der Name ist mehrdeutig (docker node ls)"; return 1; }
  db_node_ready "$1" || bad "Knoten '$1' ist nicht bereit (docker node ls)"
}
valid_count() { [[ "$1" =~ ^[1-9][0-9]{0,2}$ ]] || bad "Zahl von 1 bis 999"; }
valid_storage() { [[ "$1" == fs || "$1" == db || "$1" == s3 ]] || bad "fs (Volume, Standard), db (in PostgreSQL) oder s3 (docs/ANLEITUNG-S3.md)"; }

valid_s3_endpoint() { s3_valid_endpoint "$1" || bad "S3_ENDPOINT: $S3_ENDPOINT_HINT"; }
valid_s3_bucket() { s3_valid_bucket "$1" || bad "S3_BUCKET: $S3_BUCKET_HINT"; }
valid_s3_region() { s3_valid_region "$1" || bad "S3_REGION: Buchstaben, Ziffern, _ -"; }

# ---------------------------------------------------------------- docker helpers
docker_ok() { [ "$DRY" = 1 ] && return 1; docker "$@" >/dev/null 2>&1; }
secret_exists() { docker_ok secret inspect "$1"; }

# Returns the secret value from the answers/environment: <KEY> or <KEY>_FILE (path); empty when none.
provided_secret() {
  local key="$1" v f
  f="$(get "${key}_FILE" '')"; if [ -n "$f" ]; then [ -r "$f" ] || die "${key}_FILE nicht lesbar: $f"; tr -d '\r\n' < "$f"; return; fi
  v="A_$key"; if [ -n "${!v-}" ]; then printf '%s' "${!v}"; return; fi
  v="SETUP_$key"; if [ -n "${!v-}" ]; then printf '%s' "${!v}"; return; fi
}
# prompt_secret KEY label -> value in SECRET_VALUE (hidden input; empty = none)
prompt_secret() {
  local label="$2"
  SECRET_VALUE="$(provided_secret "$1")"
  [ -z "$SECRET_VALUE" ] || return 0
  [ "$NONINTERACTIVE" = 0 ] || return 0
  sec_read_hidden "$label" || die "Eingabe abgebrochen"
}

# ---------------------------------------------------------------- Step 1: preflight
step "Voraussetzungen prüfen"
need curl
need openssl
[ "$DRY" = 1 ] || need docker
SWARM_CREATED=0
if [ "$DRY" = 1 ]; then
  say "Trockenlauf: keine Docker-Aufrufe (Swarm-Status, Secrets und Verbindungstests entfallen)."
else
  docker info >/dev/null 2>&1 || die "Docker-Daemon nicht erreichbar (docker info schlägt fehl)"
  swarm_state="$(docker info --format '{{.Swarm.LocalNodeState}}')"
  case "$swarm_state" in
    active)
      [ "$(docker info --format '{{.Swarm.ControlAvailable}}')" = true ] || die "dieser Knoten ist ein Swarm-Worker; das Skript muss auf einem Manager laufen"
      say "Swarm aktiv, dieser Knoten ist Manager." ;;
    inactive)
      say "Docker Swarm ist auf diesem Host nicht aktiv."
      go=0
      if [ "$NONINTERACTIVE" = 1 ]; then
        [ "$SWARM_INIT" = 1 ] || die "kein aktiver Swarm; mit --swarm-init erlauben oder manuell 'docker swarm init' ausführen"
        go=1
      else
        confirm "'docker swarm init' jetzt ausführen (macht diesen Host zum Swarm-Manager)?" n && go=1
        [ "$go" = 1 ] || die "ohne Swarm kein Stack-Deploy; abgebrochen"
      fi
      adv="$(get SWARM_ADVERTISE_ADDR '')"
      if [ -z "$adv" ] && [ "$NONINTERACTIVE" = 0 ]; then
        printf 'Advertise-Adresse für den Swarm (IP oder Interface, leer = automatisch): '; IFS= read -r adv || die "Eingabe abgebrochen"
      fi
      if [ -n "$adv" ]; then docker swarm init --advertise-addr "$adv" >/dev/null; else docker swarm init >/dev/null; fi
      SWARM_CREATED=1
      say "Swarm initialisiert." ;;
    *) die "Swarm-Status '$swarm_state' wird nicht unterstützt (erwartet: active oder inactive)" ;;
  esac
fi

# ---------------------------------------------------------------- Step 2: stack and image
step "Stack und Image"
STACK_DEFAULT="${STACK_ARG:-labhub}"
ask LABHUB_STACK "Stack-Name" "$STACK_DEFAULT" valid_stack "Der Stack-Name bestimmt die Namen der Dienste (<name>_backend, <name>_worker, <name>_migrate)."
[ -z "$STACK_ARG" ] || LABHUB_STACK="$STACK_ARG"
valid_stack "$LABHUB_STACK" || die "ungültiger Stack-Name"
if [ "$DRY" = 0 ] && docker_ok service inspect "${LABHUB_STACK}_backend"; then
  say "Stack '$LABHUB_STACK' läuft bereits: das Skript führt ein Update (Migration + Rolling Update) aus."
fi

DEFAULT_BASE="$(stack_image_base)"; [ -n "$DEFAULT_BASE" ] || die "Image-Name nicht aus stack.yaml lesbar"
IMAGE_BASE="$(get LABHUB_IMAGE_REPO '')"; IMAGE_BASE="${IMAGE_BASE:-$DEFAULT_BASE}"
REPO="${IMAGE_BASE#ghcr.io/}" # used by lib.sh
export REPO
tag_default=""
if [ -n "$TAG_ARG" ]; then
  tag_default="$TAG_ARG"
else
  lookup LABHUB_IMAGE_TAG ''; cur="$LV"
  if [ -n "$cur" ] && [ "$SRC" != default ] && { [ "$REUSE" = 1 ] || [ "$NONINTERACTIVE" = 1 ] || [ "$SRC" = answer ]; }; then
    tag_default="$cur"
  else
    say "Suche das neueste Image-Tag auf ghcr.io ..."
    found="$( (find_newest_sha_tag >&2 2>/dev/null; printf '%s' "$TAG") || true)"
    if [ -n "$found" ]; then
      tag_default="$found"
    else
      warn "neuestes Tag nicht ermittelbar (Registry nicht erreichbar?); Vorschlag: latest"
      tag_default="${cur:-latest}"
    fi
  fi
fi
ask LABHUB_IMAGE_TAG "Image-Tag (${IMAGE_BASE})" "$tag_default" valid_tag "Empfohlen: ein fest gepinntes <commit>- oder Versions-Tag statt 'latest'."
[ -z "$TAG_ARG" ] || LABHUB_IMAGE_TAG="$TAG_ARG"
[ "$LABHUB_IMAGE_TAG" != latest ] || warn "'latest' folgt jedem voll geprüften Stand von main; für Produktion ein festes Tag wählen."

# ---------------------------------------------------------------- Step 3: public address and passkeys
step "Öffentliche Adresse und Passkeys"
dom_default="$(get PUBLIC_DOMAIN '')"
[ -n "$dom_default" ] || dom_default="$(get WEBAUTHN_RP_ID 'localhost')"
ask PUBLIC_DOMAIN "Öffentliche Domain" "$dom_default" valid_domain \
  "Unter dieser Domain erreichen Browser die Anwendung (TLS und Reverse Proxy liegen außerhalb dieses Stacks). localhost = Probelauf."
ask WEBAUTHN_RP_ID "Passkey-Domain (nackte Domain)" "$PUBLIC_DOMAIN" valid_domain \
  "Die Passkeys sind an diese Domain gebunden; eine spätere Änderung macht alle Passkeys unbrauchbar."
ask BACKEND_PORT "Veröffentlichter Port auf den Swarm-Knoten (Reverse Proxy zeigt hierauf)" "8080" valid_port
if [ "$PUBLIC_DOMAIN" = localhost ]; then url_default="http://localhost:$BACKEND_PORT"; else url_default="https://$PUBLIC_DOMAIN"; fi
ask PUBLIC_URL "Adresse im Browser" "$url_default" valid_origin
case "$PUBLIC_URL" in http://localhost*) ;; http://*) warn "Adresse ohne https: Passkeys funktionieren nur auf localhost ohne TLS." ;; esac

# ---------------------------------------------------------------- Step 4: resources
step "Replikate, Ressourcen und Speicher"
ask OBJECT_STORE "Dateien speichern in: fs (Volume), db (PostgreSQL) oder s3 (S3-Server)" "fs" valid_storage \
  "fs bei mehreren Knoten braucht ein geteiltes Volume (NFS), siehe docs/DEPLOYMENT.md."
if [ "$OBJECT_STORE" = s3 ]; then
  ask S3_ENDPOINT "Adresse des S3-Servers" "" valid_s3_endpoint \
    "Der S3-Server läuft außerhalb des Stacks; Bucket und Zugangsschlüssel legen Sie dort an (docs/ANLEITUNG-S3.md)."
  ask S3_BUCKET "Name des vorhandenen Buckets" "" valid_s3_bucket
  ask S3_REGION "Region (leer = us-east-1)" "" valid_s3_region
fi

# ---------------------------------------------------------------- Step 5: PostgreSQL
step "PostgreSQL"
# The database stays on one node (label labhub-db). Sets DB_NODE (hostname) and DB_NODE_ID; the label itself is set further down.
DB_NODE_ID=""
choose_db_node() {
  local STACK="$LABHUB_STACK" labelled count user self info default help
  if [ "$DRY" = 1 ]; then DB_NODE="$(get DB_NODE 'dieser Knoten')"; return 0; fi
  labelled="$(db_labelled_nodes)"; count="$(grep -c . <<< "$labelled" || true)"
  user="$(db_label_user)"
  self="$(docker info --format '{{.Swarm.NodeID}}')"
  default="$self"
  if [ "$user" = "${STACK}_db" ] && [ -n "$(db_node_of "$user")" ]; then default="$(db_node_of "$user")"
  elif [ "$count" = 1 ]; then default="$labelled"; fi
  if [ -z "$(get DB_NODE '')" ]; then
    if [ "$count" = 0 ]; then
      # LABEL_DB_NODE=no: answer of the former commands, "do not label anything for me"
      case "$(get LABEL_DB_NODE '')" in no|false) die "Der Datenbankdienst braucht einen festen Knoten: DB_NODE=<knoten> angeben (docker node ls)" ;; esac
    elif [ "$count" -gt 1 ] && [ "$NONINTERACTIVE" = 1 ] && [ "$user" != "${STACK}_db" ]; then
      die "Das Label labhub-db=true tragen mehrere Knoten; die Datenbank braucht genau einen: DB_NODE=<knoten> angeben (docker node ls)"
    fi
  fi
  info="$(db_node_info "$default")" || die "Knoten $default ist nicht lesbar (docker node ls)"
  default="$(cut -d' ' -f2 <<< "$info")"
  if [ -n "$user" ] && [ "$count" = 1 ] && [ -z "$(get DB_NODE '')" ]; then
    DB_NODE="$default" # already runs there: nothing to ask
  else
    help="Auf diesem Knoten läuft die Datenbank fest, nur dort liegen ihre Daten. Knoten im Swarm:"
    help+=$'\n'"$(docker node ls --format '{{.Hostname}}|{{.Status}}|{{.Availability}}|{{.Self}}' | awk -F'|' '{printf "  %s%s%s\n", $1, ($4 == "true" ? " (dieser Knoten)" : ""), (tolower($2) == "ready" && tolower($3) == "active" ? "" : " - nicht bereit")}')"
    ask DB_NODE "Knoten für die Datenbank" "$default" valid_db_node "$help"
  fi
  info="$(db_node_info "$DB_NODE")" || die "Knoten $DB_NODE gibt es nicht (docker node ls)"
  DB_NODE_ID="${info%% *}"; DB_NODE="$(cut -d' ' -f2 <<< "$info")"
  [ -n "$user" ] && [ "$labelled" != "$DB_NODE_ID" ] || return 0
  if [ "$user" != "${STACK}_db" ]; then die "Der Dienst $user nutzt das Label labhub-db schon auf einem anderen Knoten; hier denselben Knoten wählen."; fi
  [ "$DB_NODE" = "$(db_node_of "$user")" ] || die "Die Datenbank läuft schon auf einem anderen Knoten. Umziehen mit ihren Daten: deploy/swarm/move-db.sh $DB_NODE"
}
ask DB_IN_STACK "PostgreSQL im Stack betreiben (true) oder eine externe nutzen (false)" "true" valid_bool \
  "true: ein Datenbank-Dienst fest auf einem Knoten, die Daten liegen dort im Volume. Welcher Knoten, fragt das Skript gleich."
ask DB_NAME "DB_NAME" "labhub" valid_ident
ask DB_USER "DB_USER" "labhub" valid_ident
if [ "$DB_IN_STACK" = true ]; then
  DB_HOST=db; DB_PORT=5432
  choose_db_node
else
  ask DB_HOST "DB_HOST" "$(get DB_HOST '')" valid_host "Die Datenbank (PostgreSQL 17) muss von allen Swarm-Knoten erreichbar sein."
  ask DB_PORT "DB_PORT" "5432" valid_port
fi
# Secret-Namen werden nicht abgefragt; Rotation (settings.sh) hängt _v2, _v3 an
DB_PASSWORD_SECRET="$(get DB_PASSWORD_SECRET "${LABHUB_STACK}_db_password")"
SECRET_KEY_SECRET="$(get SECRET_KEY_SECRET "${LABHUB_STACK}_secret_key")"
SETUP_TOKEN_SECRET="$(get SETUP_TOKEN_SECRET "${LABHUB_STACK}_setup_token")"

if [ "$OBJECT_STORE" = s3 ]; then
  S3_ACCESS_KEY_SECRET="$(get S3_ACCESS_KEY_SECRET '')"; S3_SECRET_KEY_SECRET="$(get S3_SECRET_KEY_SECRET '')"
  [ -n "$S3_ACCESS_KEY_SECRET" ] || S3_ACCESS_KEY_SECRET="$(s3_secret_default "$LABHUB_STACK" "${E_OBJECT_STORE:-}" access_key)"
  [ -n "$S3_SECRET_KEY_SECRET" ] || S3_SECRET_KEY_SECRET="$(s3_secret_default "$LABHUB_STACK" "${E_OBJECT_STORE:-}" secret_key)"
fi

# ---------------------------------------------------------------- Sicherung
step "Sicherung"
backup_default=true; [ "$DB_IN_STACK" = true ] || backup_default=false
ask BACKUP_ENABLED "Geplante Sicherung mit Test-Restore als Dienst im Stack (true/false)" "$backup_default" valid_bool \
  "Der Dienst <stack>_backup sichert Datenbank und Dateien regelmäßig und spielt jede Sicherung zur Probe zurück."
BACKUP_TARGET="$(get BACKUP_TARGET labhub-backups)"; BACKUP_INTERVAL_HOURS="$(get BACKUP_INTERVAL_HOURS 24)"; BACKUP_KEEP="$(get BACKUP_KEEP 14)"
if [ "$BACKUP_ENABLED" = true ]; then
  ask BACKUP_TARGET "Ziel der Sicherungen (labhub-backups = Volume, oder absoluter Pfad)" "labhub-backups" valid_target \
    "Am besten ein Verzeichnis auf einer anderen Platte oder einem Netzlaufwerk: dann überlebt die Sicherung den Ausfall des Knotens."
  ask BACKUP_INTERVAL_HOURS "Abstand zwischen zwei Sicherungen in Stunden" "24" valid_count
  ask BACKUP_KEEP "So viele geprüfte Sicherungen behalten" "14" valid_count
fi
# Nur eine wirklich neue Datenbank bekommt die Version dieser Skripte; eine vorhandene hebt update.sh an.
PG_MAJOR="$(get PG_MAJOR '')"
if [ -z "$PG_MAJOR" ] && [ "$HAVE_ENV" = 0 ] && [ "$DB_IN_STACK" = true ] && ! docker_ok volume inspect "${LABHUB_STACK}_labhub-db" \
   && ! docker_ok service inspect "${LABHUB_STACK}_db"; then PG_MAJOR="$PG_TARGET"; fi

# ---------------------------------------------------------------- Step 6: secrets
step "Secrets"
# Per secret: status exists | create | rotate (S3 keys only); value in SV_<KEY> (never printed).
SECRET_KEYS="DB_PASSWORD SECRET_KEY SETUP_TOKEN"
[ "$OBJECT_STORE" != s3 ] || SECRET_KEYS="$SECRET_KEYS S3_ACCESS_KEY S3_SECRET_KEY"
secret_name() {
  case "$1" in DB_PASSWORD) echo "$DB_PASSWORD_SECRET" ;; SECRET_KEY) echo "$SECRET_KEY_SECRET" ;; SETUP_TOKEN) echo "$SETUP_TOKEN_SECRET" ;; S3_ACCESS_KEY) echo "$S3_ACCESS_KEY_SECRET" ;; S3_SECRET_KEY) echo "$S3_SECRET_KEY_SECRET" ;; esac
}
secret_label() {
  case "$1" in DB_PASSWORD) echo "Datenbank-Passwort" ;; SECRET_KEY) echo "Schlüssel für verschlüsselte Daten" ;; SETUP_TOKEN) echo "Einrichtungs-Token" ;; S3_ACCESS_KEY) echo "S3-Zugangsschlüssel" ;; S3_SECRET_KEY) echo "S3-Geheimschlüssel" ;; esac
}
GENERATED_TOKEN=0
GENERATED_KEYS=""
for key in $SECRET_KEYS; do
  name="$(secret_name "$key")"
  if secret_exists "$name" && [[ $key == S3_* ]]; then
    # A given key (answers file, SETUP_…, …_FILE, or typed with --reconfigure) replaces the secret under a new name.
    SECRET_VALUE="$(provided_secret "$key")"
    if [ -z "$SECRET_VALUE" ] && [ "$RECONFIGURE" = 1 ] && interactive; then
      sec_read_hidden "Neuer $(secret_label "$key") für Secret '$name'" keep || die "Eingabe abgebrochen"
    fi
    if [ -n "$SECRET_VALUE" ]; then
      new="$(sec_next_name "$name")"
      printf -v "SS_$key" '%s' rotate
      printf -v "OLD_$key" '%s' "$name"
      printf -v "${key}_SECRET" '%s' "$new"
      printf -v "SV_$key" '%s' "$SECRET_VALUE"
    else
      printf -v "SS_$key" '%s' exists
      say "Secret '$name' ($(secret_label "$key")) existiert bereits und bleibt unverändert."
    fi
    continue
  fi
  if secret_exists "$name"; then
    printf -v "SS_$key" '%s' exists
    say "Secret '$name' ($(secret_label "$key")) existiert bereits und bleibt unverändert."
    prompt_val="$(provided_secret "$key")"
    # An existing secret cannot be read back; a provided value is kept only for connectivity checks.
    printf -v "SV_$key" '%s' "$prompt_val"
    continue
  fi
  printf -v "SS_$key" '%s' create
  SECRET_VALUE="$(provided_secret "$key")"
  if [ -z "$SECRET_VALUE" ]; then
    case "$key" in
      SETUP_TOKEN) SECRET_VALUE="$(sec_random_hex)"; GENERATED_TOKEN=1; GENERATED_KEYS+=" $key" ;;
      SECRET_KEY) SECRET_VALUE="$(sec_random_b64)"; GENERATED_KEYS+=" $key" ;;
      DB_PASSWORD)
        if [ "$DB_IN_STACK" = true ]; then SECRET_VALUE="$(sec_random_hex)"; GENERATED_KEYS+=" $key"
        elif [ "$DRY" = 1 ]; then SECRET_VALUE="dry-run-placeholder"
        else
          prompt_secret "$key" "$(secret_label "$key") für Secret '$name'"
          [ -n "$SECRET_VALUE" ] || die "kein Wert für $key angegeben (${key} oder ${key}_FILE in der Antwortdatei)"
        fi ;;
      S3_*)
        if [ "$DRY" = 1 ]; then SECRET_VALUE="dry-run-placeholder"
        else
          prompt_secret "$key" "$(secret_label "$key") für Secret '$name'"
          [ -n "$SECRET_VALUE" ] || die "kein Wert für $key angegeben (${key} oder ${key}_FILE in der Antwortdatei)"
        fi ;;
    esac
  fi
  [ -n "$SECRET_VALUE" ] || die "Zufallswert für $key konnte nicht erzeugt werden"
  printf -v "SV_$key" '%s' "$SECRET_VALUE"
done
SECRET_VALUE=""

# ---------------------------------------------------------------- Step 7: connectivity check
step "Verbindungsprüfung"
CHECK_NETWORK="$(get CHECK_NETWORK '')"
if [ "$DB_IN_STACK" = true ]; then
  say "entfällt: PostgreSQL läuft im Stack."
elif [ "$SKIP_CHECKS" = 1 ] || [ "$DRY" = 1 ]; then
  say "übersprungen ($([ "$DRY" = 1 ] && echo Trockenlauf || echo --skip-checks))."
elif [ -z "${SV_DB_PASSWORD-}" ]; then
  say "Datenbank: Passwort liegt nur im vorhandenen Secret vor, Anmeldetest übersprungen."
else
  net_args=()
  [ -z "$CHECK_NETWORK" ] || net_args=(--network "$CHECK_NETWORK")
  say "Datenbank: postgres:17 Wegwerf-Container, 'select 1' gegen ${DB_HOST}:${DB_PORT}/${DB_NAME} ..."
  if PGPASSWORD="$SV_DB_PASSWORD" docker run --rm "${net_args[@]+"${net_args[@]}"}" -e PGPASSWORD -e PGSSLMODE=disable -e PGCONNECT_TIMEOUT=10 postgres:17 \
      psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -Atc 'select 1' >/dev/null 2>&1; then
    say "Datenbank erreichbar, Anmeldung erfolgreich."
  else
    warn "Datenbank nicht erreichbar oder Anmeldung fehlgeschlagen (Host, Port, Benutzer, Passwort, Datenbank, Firewall)."
    if [ "$NONINTERACTIVE" = 1 ]; then die "Verbindungsprüfung fehlgeschlagen (mit --skip-checks überspringbar)"; fi
    confirm "Trotzdem fortfahren?" n || die "abgebrochen"
  fi
fi

# ---------------------------------------------------------------- Step 8: summary and confirmation
step "Zusammenfassung"
if [ "$DRY" = 1 ]; then
  OUT_ENV="$(mktemp -d)/.env"
else
  OUT_ENV="$ENV_FILE"
fi
cat <<EOF
Stack:             $LABHUB_STACK
Image:             ${IMAGE_BASE}:${LABHUB_IMAGE_TAG}
Adresse:           $PUBLIC_URL (Passkey-Domain $WEBAUTHN_RP_ID)
Port:              $BACKEND_PORT
PostgreSQL:        $DB_USER@$DB_HOST:$DB_PORT/$DB_NAME ($([ "$DB_IN_STACK" = true ] && echo "im Stack, fest auf Knoten $DB_NODE" || echo "extern, ohne TLS"))
Dateien:           $OBJECT_STORE$([ "$OBJECT_STORE" != s3 ] || printf ' (%s, Bucket %s, Region %s)' "$S3_ENDPOINT" "$S3_BUCKET" "${S3_REGION:-us-east-1}")
Sicherung:         $([ "$BACKUP_ENABLED" = true ] && echo "alle $BACKUP_INTERVAL_HOURS h nach $BACKUP_TARGET, $BACKUP_KEEP behalten, mit Test-Restore" || echo "kein Dienst (selbst sichern: deploy/backup.sh)")
Env-Datei:         $OUT_ENV (Modus 600)
EOF
for key in $SECRET_KEYS; do
  status="SS_$key"
  case "${!status}" in
    exists) st="vorhanden, bleibt unverändert" ;;
    rotate) st="neuer Wert, wird angelegt (ersetzt das bisherige Secret)" ;;
    *) st="wird angelegt"
       if [ "$key" = SETUP_TOKEN ] && [ "$GENERATED_TOKEN" = 1 ]; then st="$st (zufällig erzeugt, wird einmal angezeigt)"; fi ;;
  esac
  printf 'Secret %-28s %s\n' "$(secret_name "$key")" "$st"
done
echo "Danach: Migration (scripts/swarm-deploy.sh), Rolling Update, Bereitschaftsprüfung."
echo "Sichern Sie vor einem Update einer bestehenden Installation die Datenbank (deploy/backup.sh)."
if [ "$SS_SECRET_KEY" != exists ] && [ -z "$SAVE_DIR" ] && [[ " $GENERATED_KEYS " == *" SECRET_KEY "* ]]; then
  echo
  echo "Wichtig: Den neuen Schlüssel (SECRET_KEY) braucht jede Wiederherstellung einer Sicherung. Er wird nicht angezeigt."
  echo "Am Ende steht der Befehl, mit dem Sie ihn sichern. Alternativ jetzt abbrechen und mit --save-generated VERZEICHNIS starten."
fi
if [ "$DRY" = 0 ] && [ "$YES" = 0 ] && [ "$NONINTERACTIVE" = 0 ]; then
  confirm "Mit diesen Einstellungen fortfahren?" n || die "abgebrochen; es wurde nichts geändert"
fi

# ---------------------------------------------------------------- Step 9: env file
step "Env-Datei schreiben"
write_env() {
  local target="$1" tmp line
  mkdir -p "$(dirname "$target")"
  tmp="$(umask 077; mktemp "${target}.XXXXXX")"
  {
    echo "# Generated by deploy/swarm/setup.sh. No secret values in this file."
    echo "# Used by deploy/swarm/update.sh and scripts/swarm-deploy.sh. Re-run setup.sh --reconfigure to change values."
    local k
    for k in LABHUB_STACK LABHUB_IMAGE_TAG PUBLIC_DOMAIN PUBLIC_URL WEBAUTHN_RP_ID BACKEND_PORT OBJECT_STORE DB_IN_STACK DB_HOST DB_PORT DB_NAME DB_USER \
             DB_PASSWORD_SECRET SECRET_KEY_SECRET SETUP_TOKEN_SECRET BACKUP_ENABLED BACKUP_TARGET BACKUP_INTERVAL_HOURS BACKUP_KEEP; do
      printf '%s=%s\n' "$k" "${!k}"
    done
    if [ "$OBJECT_STORE" = s3 ]; then
      for k in S3_ENDPOINT S3_BUCKET S3_REGION S3_ACCESS_KEY_SECRET S3_SECRET_KEY_SECRET; do printf '%s=%s\n' "$k" "${!k}"; done
    fi
    [ -z "$PG_MAJOR" ] || printf 'PG_MAJOR=%s\n' "$PG_MAJOR"
    # Eigenes Image-Verzeichnis (Antwort, SETUP_… oder vorhandene Datei); das Standard-Image steht in stack.yaml.
    [ "$IMAGE_BASE" = "$DEFAULT_BASE" ] || printf 'LABHUB_IMAGE_REPO=%s\n' "$IMAGE_BASE"
    # Everything else already in the file (settings.sh: documents, placement, own image repository ...) is carried over.
    if [ -f "$ENV_FILE" ]; then
      while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^([A-Z][A-Z0-9_]*)= ]] || continue
        case "${BASH_REMATCH[1]}" in
          LABHUB_STACK|LABHUB_IMAGE_TAG|PUBLIC_DOMAIN|PUBLIC_URL|WEBAUTHN_RP_ID|BACKEND_PORT) ;;
          OBJECT_STORE|DB_IN_STACK|DB_HOST|DB_PORT|DB_NAME|DB_USER) ;;
          BACKUP_ENABLED|BACKUP_TARGET|BACKUP_INTERVAL_HOURS|BACKUP_KEEP|PG_MAJOR) ;;
          S3_ACCESS_KEY|S3_SECRET_KEY) ;;
          S3_ENDPOINT|S3_BUCKET|S3_REGION|S3_ACCESS_KEY_SECRET|S3_SECRET_KEY_SECRET) [ "$OBJECT_STORE" = s3 ] || printf '%s\n' "$line" ;;
          DB_PASSWORD_SECRET|SECRET_KEY_SECRET|SETUP_TOKEN_SECRET|DB_PASSWORD|SECRET_KEY|SETUP_TOKEN|LABHUB_IMAGE_REPO) ;;
          *) if fixed_value "${BASH_REMATCH[1]}" >/dev/null; then warn_fixed "${BASH_REMATCH[1]}" "${line#*=}"; else printf '%s\n' "$line"; fi ;;
        esac
      done < "$ENV_FILE"
    fi
  } > "$tmp"
  chmod 600 "$tmp"
  if [ -f "$target" ]; then
    if cmp -s "$tmp" "$target"; then rm -f "$tmp"; say "Env-Datei unverändert: $target"; return; fi
    cp -p "$target" "${target}.bak"; chmod 600 "${target}.bak"
    say "Vorherige Version gesichert als ${target}.bak"
  fi
  mv "$tmp" "$target"; chmod 600 "$target"
  say "Env-Datei geschrieben: $target (Modus 600)"
}
write_env "$OUT_ENV"

if [ "$DRY" = 1 ]; then
  step "Trockenlauf: geplante Aktionen"
  for key in $SECRET_KEYS; do
    status="SS_$key"
    [ "${!status}" = exists ] || echo "  docker secret create $(secret_name "$key") -   (Wert nicht angezeigt)"
  done
  [ "$DB_IN_STACK" != true ] || echo "  docker node update --label-add labhub-db=true   ($DB_NODE)"
  echo "  scripts/swarm-deploy.sh   (STACK=$LABHUB_STACK, Migration, danach Rollout)"
  echo "  Rollout abwarten, GET $PUBLIC_URL/ready prüfen"
  say "Trockenlauf beendet; es wurden keine Docker-Aufrufe ausgeführt."
  exit 0
fi

# ---------------------------------------------------------------- Step 10: create secrets
step "Secrets anlegen"
if [ -n "$SAVE_DIR" ]; then (umask 077; mkdir -p "$SAVE_DIR"); chmod 700 "$SAVE_DIR"; fi
for key in $SECRET_KEYS; do
  name="$(secret_name "$key")"
  status="SS_$key"; value="SV_$key"
  if [ "${!status}" = exists ]; then continue; fi
  if secret_exists "$name"; then say "Secret '$name' wurde inzwischen angelegt, unverändert gelassen."; continue; fi
  old="OLD_$key"
  if [ -n "$SAVE_DIR" ] && [[ " $GENERATED_KEYS " == *" $key "* ]]; then
    [ ! -e "$SAVE_DIR/$name" ] || die "$SAVE_DIR/$name existiert bereits"
    (umask 077; printf '%s' "${!value}" > "$SAVE_DIR/$name")
  fi
  printf '%s' "${!value}" | docker secret create "$name" - >/dev/null
  say "Secret '$name' angelegt."
  if [ "${!status}" = rotate ]; then
    sec_retire_add "$ENV_FILE" "${!old}"
    say "Das alte Secret '${!old}' wird nach dem nächsten erfolgreichen Rollout entfernt."
  fi
done
if [ -n "$SAVE_DIR" ]; then
  say "Erzeugte Geheimnisse liegen auch in $SAVE_DIR (Modus 0600)."
fi
# Der Schlüssel lässt sich später nur noch aus einem laufenden Backend lesen.
KEY_COMMAND="docker exec \$(docker ps -qf label=com.docker.swarm.service.name=${LABHUB_STACK}_backend | head -n 1) sh -c 'cat \"\$SECRET_KEY_FILE\"'; echo"
KEY_UNSAVED=0
if [ -z "$SAVE_DIR" ] && [[ " $GENERATED_KEYS " == *" SECRET_KEY "* ]]; then KEY_UNSAVED=1; fi
if [ "$GENERATED_TOKEN" = 1 ]; then
  cat <<EOF

  ======================================================================
  EINRICHTUNGS-TOKEN (wird nur jetzt einmal angezeigt, jetzt notieren):

      $SV_SETUP_TOKEN

  Es steht danach nur noch im Swarm-Secret '$SETUP_TOKEN_SECRET'.
  ======================================================================
EOF
fi
for key in $SECRET_KEYS; do printf -v "SV_$key" '%s' ''; done

if [ "$DB_IN_STACK" = true ] && [ "$(db_labelled_nodes)" != "$DB_NODE_ID" ]; then
  db_pin "$DB_NODE_ID" || die "Label labhub-db ließ sich nicht auf Knoten $DB_NODE setzen"
  say "Datenbank fest auf Knoten $DB_NODE (Label labhub-db=true)."
fi
if [ "$NO_DEPLOY" = 1 ]; then
  say "--no-deploy: Env-Datei und Secrets sind bereit. Deploy später mit: set -a; . $ENV_FILE; set +a; STACK=$LABHUB_STACK $REPO_ROOT/scripts/swarm-deploy.sh"
  [ "$KEY_UNSAVED" = 0 ] || printf 'Sobald lab-hub läuft, den Schlüssel im Passwortmanager sichern:\n  %s\n' "$KEY_COMMAND"
  exit 0
fi

# ---------------------------------------------------------------- Step 11: deploy
step "Deploy (Migration, dann Rollout)"
(
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
  export STACK="$LABHUB_STACK"
  "$REPO_ROOT/scripts/swarm-deploy.sh"
)
step "Rollout abwarten"
wait_for_rollout "${LABHUB_STACK}_backend" 600
wait_for_pinned_rollout "${LABHUB_STACK}_backend-pinned" 600
wait_for_pinned_rollout "${LABHUB_STACK}_worker" 600
sec_retire_run "$ENV_FILE" "$LABHUB_STACK"
docker service ps "${LABHUB_STACK}_backend" --filter desired-state=running --format 'table {{.Name}}\t{{.Node}}\t{{.Image}}\t{{.CurrentState}}'

# ---------------------------------------------------------------- Step 12: verify
step "Prüfung: Bereitschaft"
HEALTH_OK=0
if check_ready "$PUBLIC_URL" "$BACKEND_PORT" "$LABHUB_STACK"; then HEALTH_OK=1; fi
if [ "$HEALTH_OK" = 1 ] && ! check_object_store "$LABHUB_STACK"; then
  echo "Fehler: Der S3-Speicher funktioniert nicht: Hochladen schlägt fehl. Angaben mit deploy/swarm/settings.sh korrigieren (docs/ANLEITUNG-S3.md)." >&2
  HEALTH_OK=0
fi

echo
echo "Nächste Schritte"
echo "  1. App öffnen: $PUBLIC_URL/setup"
echo "  2. Erstes Konto (Owner) mit Passkey registrieren und das Einrichtungs-Token eingeben"
echo "     (Secret '$SETUP_TOKEN_SECRET'). Danach ist das Token wirkungslos; das Secret wird vom Stack noch"
echo "     referenziert und bleibt bestehen."
echo "  3. Reverse Proxy mit TLS auf Port $BACKEND_PORT der Swarm-Knoten zeigen lassen."
BACKUP_BROKEN=0
if [ "$BACKUP_ENABLED" = true ] && STACK="$LABHUB_STACK" backup_service_running; then
  echo "  4. Sicherung läuft von selbst (${LABHUB_STACK}_backup). Schlägt sie fehl oder bleibt sie aus, zeigt die App dem Betreiber einen Hinweis."
elif [ "$BACKUP_ENABLED" = true ]; then
  BACKUP_BROKEN=1
  echo "  4. Sicherung: läuft noch NICHT, siehe unten."
else
  echo "  4. Sicherung: deploy/backup.sh (docs/DEPLOYMENT.md)."
fi
echo "  5. Updates: deploy/swarm/update.sh    Einstellungen: deploy/swarm/settings.sh"
if [ "$KEY_UNSAVED" = 1 ]; then
  echo "  6. Jetzt den Schlüssel im Passwortmanager sichern (ohne ihn ist eine Sicherung unbrauchbar):"
  echo "       $KEY_COMMAND"
fi
[ "$SWARM_CREATED" = 0 ] || echo "  Hinweis: Dieses Skript hat den Swarm initialisiert ('docker swarm leave --force' macht das rückgängig)."
if [ "$HEALTH_OK" = 0 ]; then
  echo "Bereitschaftsprüfung nicht erfolgreich: docker service ps ${LABHUB_STACK}_backend; docker service logs ${LABHUB_STACK}_backend" >&2
  exit 2
fi
if [ "$BACKUP_BROKEN" = 1 ]; then
  echo
  STACK="$LABHUB_STACK" backup_service_warning >&2
  exit 3
fi
say "Fertig nach $(elapsed)."
