#!/usr/bin/env bash
# Einstellungen einer Compose-Installation ansehen, prüfen und ändern (nach deploy/setup.sh).
# Docker Swarm: das macht jetzt deploy/swarm/settings.sh; dieser Befehl reicht mit einem Hinweis dorthin weiter.
#
# Aufruf: deploy/settings.sh [Optionen]
#   (ohne Option)          am Terminal: häufige Einstellungen abfragen; sonst wie --show
#   --show                 aktuelle Einstellungen aus der .env und den Zustand der Secrets zeigen (nie deren Werte)
#   --check                .env und Secrets prüfen (Pflichtwerte, Format, Schlüssellänge); Exit-Code 1 bei Fehlern
#   --set NAME=WERT        Einstellung setzen (mehrfach möglich); erlaubt sind nur Variablen, die Compose/Stack lesen
#   --unset NAME           Einstellung entfernen (Standardwert aus Compose/Stack gilt wieder)
#   --secret NAME          S3_ACCESS_KEY oder S3_SECRET_KEY ersetzen (Wert über stdin, am Terminal verdeckt)
#   --setup-token new|off  Einrichtungs-Token für den ersten Owner erzeugen (einmal angezeigt) bzw. entfernen
#   --allow-rp-id-change   nötig, um WEBAUTHN_RP_ID zu ändern (entwertet alle Passkeys)
#   --apply                Änderungen anwenden (docker compose up -d)
#   --dry-run              nur zeigen, was sich ändern würde; nichts schreiben, keine Docker-Aufrufe
#   --env-file DATEI       Konfiguration (Standard: .env in der Wurzel; die alte deploy/.env noch diese Version)
#
# Passwörter und Schlüssel (lh_db_password, lh_secret_key) stehen nie in .env und werden hier nur geprüft, nie ausgegeben.
# Image-Wechsel: deploy/update.sh --image …   Betriebsart und Stackname: nur über eine neue Einrichtung.
set -euo pipefail
umask 077

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=swarm/forward.sh
. "$HERE/swarm/forward.sh"
# shellcheck source=swarm/takeover.sh
. "$HERE/swarm/takeover.sh"
# shellcheck source=swarm/secrets.sh
. "$HERE/swarm/secrets.sh"
if is_swarm_install "$HERE" "$@"; then forward_settings "$HERE" "$@"; exit $?; fi
ROOT="$(cd "$HERE/.." && pwd)"
ENV_FILE=""; DRY=0; APPLY=0; SHOW=0; CHECK=0; RP_CHANGE=0; TOKEN=""
SETS=(); UNSETS=(); SECRETS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --show) SHOW=1; shift ;;
    --check) CHECK=1; shift ;;
    --set) SETS+=("${2:?Wert für --set fehlt (NAME=WERT)}"); shift 2 ;;
    --unset) UNSETS+=("${2:?Name für --unset fehlt}"); shift 2 ;;
    --secret) SECRETS+=("${2:?Name für --secret fehlt}"); shift 2 ;;
    --setup-token) TOKEN="${2:?new oder off}"; shift 2 ;;
    --allow-rp-id-change) RP_CHANGE=1; shift ;;
    --apply) APPLY=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --env-file) ENV_FILE="${2:?Wert für --env-file fehlt}"; shift 2 ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
  esac
done
[ -n "$ENV_FILE" ] || { ENV_FILE="$(env_compose_file "$ROOT")"; env_default_note "$ROOT" "$ENV_FILE"; }
case "$TOKEN" in ""|new|off) ;; *) echo "--setup-token: new oder off" >&2; exit 64 ;; esac

die() { echo "Fehler: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
[ -f "$ENV_FILE" ] || die "Konfiguration nicht gefunden: $ENV_FILE (zuerst deploy/setup.sh ausführen)"

get() { sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1 | tr -d "\"'"; }
url_host() { printf '%s' "$1" | sed -E 's#^https?://##; s#[:/].*$##'; }
MODE="$(get LABHUB_MODE)"; STACK="$(get LABHUB_STACK)"

# Erlaubte Namen: alles, was Compose-Datei und Stack aus der Umgebung lesen (bleibt so automatisch aktuell)
ALLOWED="$(grep -ohE '\$\{[A-Z][A-Z0-9_]*' "$HERE/compose/compose.yaml" | cut -c3- | sort -u | tr '\n' ' ')"
# Nicht hier änderbar (mit Begründung)
LOCKED=" LABHUB_STACK LABHUB_IMAGE "
SECRETISH='(PASSWORD|SECRET|PRIVATE_KEY)'

validate() { # validate NAME WERT -> Fehlertext oder leer
  local n="$1" v="$2"
  [[ "$v" =~ ^[A-Za-z0-9_.,:/@+=*\ -]*$ ]] && [[ "$v" != *" "* ]] || { echo "nur Buchstaben, Ziffern und _ . , : / @ + = * - erlaubt (keine Leerzeichen, Anführungszeichen oder \$)"; return; }
  [ -n "$v" ] || return 0
  case "$n" in
    PUBLIC_URL) [[ "$v" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || echo "Form http(s)://name[:port] ohne Pfad" ;;
    WEBAUTHN_RP_ID|DB_HOST) [[ "$v" =~ ^[A-Za-z0-9.-]+$ ]] || echo "Host-Name ohne Schema und Port" ;;
    *_ENABLED|*_VERIFY|*_ALLOW_INTERNAL_TARGETS) [[ "$v" =~ ^(true|false)$ ]] || echo "true oder false" ;;
    OBJECT_STORE) [[ "$v" =~ ^(db|fs|s3)$ ]] || echo "db, fs oder s3" ;;
    S3_ENDPOINT) s3_valid_endpoint "$v" || echo "$S3_ENDPOINT_HINT" ;;
    S3_BUCKET) s3_valid_bucket "$v" || echo "$S3_BUCKET_HINT" ;;
    S3_REGION) s3_valid_region "$v" || echo "Buchstaben, Ziffern, _ -" ;;
    *_PORT|*_REPLICAS|*_BYTES|*_HOURS|*_DAYS|*_SECONDS|*_YEARS|*_MB|*_PAGES|PWA_HSTS_MAX_AGE) [[ "$v" =~ ^[0-9]+$ ]] || echo "ganze Zahl" ;;
    OCR_WORKER_CPUS) [[ "$v" =~ ^[0-9]+(\.[0-9]+)?$ ]] || echo "Zahl, z. B. 2.0" ;;
    OCR_WORKER_MEMORY) [[ "$v" =~ ^[0-9]+[kmgKMG]?$ ]] || echo "Größe, z. B. 6g" ;;
  esac
}

# ---- Änderungen sammeln ----
declare -a CHANGES=()  # "NAME=WERT" oder "-NAME"
errors=0
for kv in ${SETS[@]+"${SETS[@]}"}; do
  [[ "$kv" == *=* ]] || { echo "--set $kv: Form NAME=WERT" >&2; errors=1; continue; }
  n="${kv%%=*}"; v="${kv#*=}"
  case "$n" in S3_ACCESS_KEY|S3_SECRET_KEY) echo "$n ist ein Geheimnis und steht nie in .env: deploy/settings.sh --secret $n" >&2; errors=1; continue ;; esac
  if [[ "$n" =~ $SECRETISH ]]; then echo "$n: Passwörter und Schlüssel gehören nicht in .env (Docker-Secrets, siehe docs/DEPLOYMENT.md)" >&2; errors=1; continue; fi
  case "$LOCKED" in *" $n "*) echo "$n: hier nicht änderbar (Image: deploy/update.sh --image; Betriebsart/Stack: neue Einrichtung)" >&2; errors=1; continue ;; esac
  case " $ALLOWED " in *" $n "*) ;; *) echo "$n: unbekannte Einstellung (erlaubt: $ALLOWED)" >&2; errors=1; continue ;; esac
  msg="$(validate "$n" "$v")"; [ -z "$msg" ] || { echo "$n: $msg" >&2; errors=1; continue; }
  if [ "$n" = PUBLIC_URL ] && [ -z "$(get WEBAUTHN_RP_ID)" ] && [ "$(url_host "$v")" != "$(url_host "$(get PUBLIC_URL)")" ] && [ "$RP_CHANGE" = 0 ]; then
    echo "PUBLIC_URL: ohne WEBAUTHN_RP_ID ist der Host die Passkey-Domain; ein anderer Host nur mit --allow-rp-id-change" >&2; errors=1; continue
  fi
  if [ "$n" = WEBAUTHN_RP_ID ] && [ "$v" != "$(get WEBAUTHN_RP_ID)" ] && [ "$RP_CHANGE" = 0 ]; then
    echo "WEBAUTHN_RP_ID: Änderung entwertet alle Passkeys; nur mit --allow-rp-id-change" >&2; errors=1; continue
  fi
  CHANGES+=("$n=$v")
done
for n in ${UNSETS[@]+"${UNSETS[@]}"}; do
  case "$LOCKED PUBLIC_URL WEBAUTHN_RP_ID " in *" $n "*) echo "$n: Pflichtwert, nicht entfernbar" >&2; errors=1; continue ;; esac
  CHANGES+=("-$n")
done
[ "$errors" = 0 ] || exit 1

# ---- S3 keys: files next to compose.s3.yaml (directory 0700; 0644 so that the container user 10001 can read them) ----
NEW_ACCESS_KEY=""; NEW_SECRET_KEY=""
for n in ${SECRETS[@]+"${SECRETS[@]}"}; do
  case "$n" in S3_ACCESS_KEY|S3_SECRET_KEY) ;; *) echo "--secret $n: nur S3_ACCESS_KEY oder S3_SECRET_KEY" >&2; exit 64 ;; esac
  if [ -t 0 ]; then sec_read_hidden "$(sec_prompt_label "$n")" || die "Eingabe abgebrochen"; v="$SECRET_VALUE"
  else v=""; IFS= read -r v || true; v="${v%$'\r'}"; fi
  [ -n "$v" ] || die "$n: der Wert ist leer"
  if [ "$n" = S3_ACCESS_KEY ]; then NEW_ACCESS_KEY="$v"; else NEW_SECRET_KEY="$v"; fi
done

NEW_TOKEN=""
case "$TOKEN" in
  new) NEW_TOKEN="$(openssl rand -hex 24)"; CHANGES+=("SETUP_TOKEN=$NEW_TOKEN") ;;
  off) CHANGES+=("-SETUP_TOKEN") ;;
esac

# Value after the collected changes.
effective() {
  local v c; v="$(get "$1")"
  for c in ${CHANGES[@]+"${CHANGES[@]}"}; do
    case "$c" in "$1="*) v="${c#*=}" ;; "-$1") v="" ;; esac
  done
  printf '%s' "$v"
}
s3_file() { printf '%s/compose/secrets/lh_%s' "$HERE" "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; }

# ---- Abfrage am Terminal (ohne Optionen) ----
INTERACTIVE=0
if [ "${#CHANGES[@]}" = 0 ] && [ "${#SECRETS[@]}" = 0 ] && [ "$SHOW" = 0 ] && [ "$CHECK" = 0 ] && [ "$APPLY" = 0 ] && [ -t 0 ] && [ -t 1 ]; then
  INTERACTIVE=1
  say "LAB hub – Einstellungen ($ENV_FILE)"
  say "Eingabe leer lassen = Wert behalten, '-' = Wert entfernen (Standard gilt)."
  for n in OBJECT_STORE S3_ENDPOINT S3_BUCKET S3_REGION PUBLIC_URL TRUSTED_PROXIES DMS_OCR_ENABLED DMS_MAIL_HOST_ALLOWLIST DMS_MAIL_PORT_ALLOWLIST \
           DMS_IMPORT_HOST_ALLOWLIST DMS_FOLDER_SOURCE DMS_IMPORT_SOURCE DMS_TENANT_QUOTA_BYTES PWA_HSTS_MAX_AGE WEBHOOK_ALLOW_INTERNAL_TARGETS; do
    case " $ALLOWED " in *" $n "*) ;; *) continue ;; esac
    case "$n" in S3_*) [ "$(effective OBJECT_STORE)" = s3 ] || continue ;; esac
    cur="$(get "$n")"
    while :; do
      read -r -p "  $n${cur:+ [$cur]}: " v || v=""
      [ -n "$v" ] || break
      if [ "$v" = "-" ]; then CHANGES+=("-$n"); break; fi
      msg="$(validate "$n" "$v")"; [ -z "$msg" ] || { say "    ungültig: $msg"; continue; }
      [ "$v" = "$cur" ] || CHANGES+=("$n=$v"); break
    done
  done
  if [ "$(effective OBJECT_STORE)" = s3 ]; then
    sec_read_hidden "  S3-Zugangsschlüssel" keep || die "Eingabe abgebrochen"; NEW_ACCESS_KEY="$SECRET_VALUE"
    sec_read_hidden "  S3-Geheimschlüssel" keep || die "Eingabe abgebrochen"; NEW_SECRET_KEY="$SECRET_VALUE"
  fi
  read -r -p "  Einrichtungs-Token für den ersten Owner erzeugen? [j/N]: " v || v=""
  case "$v" in j|J|y|Y) NEW_TOKEN="$(openssl rand -hex 24)"; CHANGES+=("SETUP_TOKEN=$NEW_TOKEN") ;; esac
fi

# ---- Anzeigen ----
secret_state() { # secret_state NAME -> Zustand ohne Wert
  local f="$HERE/compose/secrets/$1"
  [ -f "$f" ] || { echo "fehlt ($f)"; return; }
  echo "vorhanden ($(wc -c < "$f" | tr -d ' ') Byte)"
}
show() {
  say "Konfiguration: $ENV_FILE   Stack: ${STACK:-?}"
  grep -E '^[A-Z][A-Z0-9_]*=' "$ENV_FILE" | while IFS='=' read -r n v; do
    if [ "$n" = SETUP_TOKEN ] && [ -n "$v" ]; then v="(gesetzt, nach der Einrichtung entfernen: --setup-token off)"; fi
    printf '  %-28s %s\n' "$n" "$v"
  done
  say "Secrets (Werte werden nie angezeigt):"
  local names="lh_db_password lh_secret_key"
  [ "$(get OBJECT_STORE)" != s3 ] || names="$names lh_s3_access_key lh_s3_secret_key"
  for s in $names; do printf '  %-28s %s\n' "$s" "$(secret_state "$s")"; done
}

check() {
  local bad=0 n v msg
  case "$MODE" in ""|3) ;; *) echo "  LABHUB_MODE ungültig" >&2; bad=1 ;; esac
  local req="LABHUB_STACK LABHUB_IMAGE PUBLIC_URL DB_NAME DB_USER"
  for n in $req; do [ -n "$(get "$n")" ] || { echo "  $n fehlt" >&2; bad=1; }; done
  while IFS='=' read -r n v; do
    v="$(printf '%s' "$v" | tr -d "\"'")"
    if [[ "$n" =~ $SECRETISH ]] && [ -n "$v" ]; then echo "  $n: Geheimnis als Klartext in .env (in ein Docker-Secret verschieben)" >&2; bad=1; fi
    msg="$(validate "$n" "$v")"; [ -z "$msg" ] || { echo "  $n: $msg" >&2; bad=1; }
  done < <(grep -E '^[A-Z][A-Z0-9_]*=' "$ENV_FILE")
  local host; host="$(get PUBLIC_URL | sed -E 's#^https?://##; s#:[0-9]+$##')"
  [ -z "$(get WEBAUTHN_RP_ID)" ] || [ "$host" = "$(get WEBAUTHN_RP_ID)" ] || say "  Hinweis: WEBAUTHN_RP_ID ($(get WEBAUTHN_RP_ID)) ist nicht der Host von PUBLIC_URL ($host)"
  for s in lh_db_password lh_secret_key; do [ -s "$HERE/compose/secrets/$s" ] || { echo "  Secret-Datei $s fehlt oder ist leer" >&2; bad=1; }; done
  if [ -s "$HERE/compose/secrets/lh_secret_key" ] && [ "$(wc -c < "$HERE/compose/secrets/lh_secret_key" | tr -d ' ')" -lt 32 ]; then
    echo "  lh_secret_key ist kürzer als 32 Byte (Backend startet nicht)" >&2; bad=1
  fi
  if [ "$(get OBJECT_STORE)" = s3 ]; then
    for n in S3_ENDPOINT S3_BUCKET; do [ -n "$(get "$n")" ] || { echo "  $n fehlt (OBJECT_STORE=s3)" >&2; bad=1; }; done
    for s in lh_s3_access_key lh_s3_secret_key; do [ -s "$HERE/compose/secrets/$s" ] || { echo "  Secret-Datei $s fehlt oder ist leer" >&2; bad=1; }; done
    # Format alone says nothing about a wrong key or address: ask the server, with the saved settings, if the stack is running.
    local compose=(docker compose --env-file "$ENV_FILE" -f "$HERE/compose/compose.yaml" -f "$HERE/compose/compose.s3.yaml")
    if [ "$bad" = 0 ] && command -v docker >/dev/null 2>&1 && [ -n "$("${compose[@]}" ps -q backend 2>/dev/null)" ]; then
      storage_check "${compose[@]}" run --rm --no-deps -T backend || bad=1
    fi
  fi
  [ -z "$(get SETUP_TOKEN)" ] || say "  Hinweis: SETUP_TOKEN ist gesetzt; nach der Einrichtung des ersten Owners entfernen (--setup-token off)"
  if [ "$bad" = 0 ]; then say "Prüfung: ok"; else say "Prüfung: Fehler (siehe oben)"; fi
  return "$bad"
}

KEYS_CHANGED=0
[ -z "$NEW_ACCESS_KEY$NEW_SECRET_KEY" ] || KEYS_CHANGED=1
# A switch to (or a change on) S3 must leave a complete configuration, otherwise the services would not start.
if [ "$(effective OBJECT_STORE)" = s3 ] && { [ "$KEYS_CHANGED" = 1 ] || [[ " ${CHANGES[*]-} " == *" OBJECT_STORE="* || " ${CHANGES[*]-} " == *"S3_"* ]]; }; then
  for n in S3_ENDPOINT S3_BUCKET; do [ -n "$(effective "$n")" ] || die "$n fehlt (OBJECT_STORE=s3); zusammen setzen: --set $n=…"; done
  for n in S3_ACCESS_KEY S3_SECRET_KEY; do
    new="$NEW_ACCESS_KEY"; [ "$n" = S3_ACCESS_KEY ] || new="$NEW_SECRET_KEY"
    [ -n "$new" ] || [ -s "$(s3_file "$n")" ] || die "$n fehlt (OBJECT_STORE=s3); mit --secret $n eingeben"
  done
fi
if [ "$KEYS_CHANGED" = 1 ] && [ "$DRY" = 0 ]; then
  mkdir -p "$HERE/compose/secrets"; chmod 700 "$HERE/compose/secrets"
  for n in S3_ACCESS_KEY S3_SECRET_KEY; do
    new="$NEW_ACCESS_KEY"; [ "$n" = S3_ACCESS_KEY ] || new="$NEW_SECRET_KEY"
    [ -n "$new" ] || continue
    f="$(s3_file "$n")"; printf '%s' "$new" > "$f.new"; chmod 644 "$f.new"; mv "$f.new" "$f"
    say "$n gespeichert (wird nicht angezeigt)."
  done
  NEW_ACCESS_KEY=""; NEW_SECRET_KEY=""
fi

if [ "${#CHANGES[@]}" = 0 ]; then
  if [ "$CHECK" = 1 ]; then check; exit $?; fi
  [ "$INTERACTIVE" = 1 ] && [ "$KEYS_CHANGED" = 0 ] && say "Keine Änderung."
  if [ "$APPLY" = 0 ]; then
    if [ "$KEYS_CHANGED" = 0 ]; then show; else say "Anwenden: deploy/settings.sh --apply"; fi
    exit 0
  fi
fi

# ---- Schreiben ----
[ "$DRY" = 1 ] || drop_fixed_env "$ENV_FILE"
if [ "${#CHANGES[@]}" -gt 0 ]; then
  say "Änderungen:"
  for c in "${CHANGES[@]}"; do
    case "$c" in
      -*) say "  ${c#-}: '$(get "${c#-}")' -> (entfernt)" ;;
      SETUP_TOKEN=*) say "  SETUP_TOKEN: neu erzeugt" ;;
      *) say "  ${c%%=*}: '$(get "${c%%=*}")' -> '${c#*=}'" ;;
    esac
  done
  if [ "$DRY" = 1 ]; then say "Trockenlauf: nichts geschrieben."; exit 0; fi
  TMP="$(mktemp "$ENV_FILE.XXXXXX")"; trap 'rm -f "$TMP"' EXIT
  cp "$ENV_FILE" "$TMP"
  for c in "${CHANGES[@]}"; do
    n="${c#-}"; n="${n%%=*}"
    grep -v -E "^$n=" "$TMP" > "$TMP.n" || true; mv "$TMP.n" "$TMP"
    [[ "$c" == -* ]] || printf '%s\n' "$c" >> "$TMP"
  done
  cp -p "$ENV_FILE" "$ENV_FILE.bak"; chmod 600 "$TMP"; mv "$TMP" "$ENV_FILE"; trap - EXIT
  say "Gespeichert: $ENV_FILE (vorher: $ENV_FILE.bak)"
  if [ -n "$NEW_TOKEN" ]; then
    say ""
    say "Einrichtungs-Token (nur jetzt sichtbar, steht in $ENV_FILE): $NEW_TOKEN"
    say "Nach der Einrichtung des ersten Owners entfernen: deploy/settings.sh --setup-token off --apply"
  fi
fi

if [ "$APPLY" = 0 ]; then
  [ "$DRY" = 1 ] || say "Anwenden: deploy/settings.sh --apply"
  exit 0
fi
[ "$DRY" = 0 ] || { say "Trockenlauf: nichts angewendet."; exit 0; }
command -v docker >/dev/null 2>&1 || die "docker wird benötigt"
set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a
case "$MODE" in ""|3) ;; *) false ;; esac || die "LABHUB_MODE in $ENV_FILE ungültig"
# Compose erstellt nur Dienste mit geänderter Konfiguration neu; migrate läuft dabei erneut (idempotent, Advisory Lock)
COMPOSE=(docker compose --env-file "$ENV_FILE" -f "$HERE/compose/compose.yaml")
[ "${OBJECT_STORE:-}" != s3 ] || COMPOSE+=(-f "$HERE/compose/compose.s3.yaml")
"${COMPOSE[@]}" up -d
# Changed key files alone do not make Compose recreate a container: do it for the services that read them.
[ "${OBJECT_STORE:-}" != s3 ] || "${COMPOSE[@]}" up -d --force-recreate --no-deps backend worker
url="http://${BACKEND_BIND:-127.0.0.1}:${BACKEND_PORT:-8080}/ready"
ready=0
for _ in $(seq 1 60); do curl -fsS --max-time 3 "$url" >/dev/null 2>&1 && { ready=1; break; }; sleep 2; done
[ "$ready" = 1 ] || die "Backend meldet nicht /ready: docker compose -f $HERE/compose/compose.yaml logs backend"
if [ "${OBJECT_STORE:-}" = s3 ] && ! storage_check "${COMPOSE[@]}" exec -T backend docker-entrypoint.sh; then
  die "Angewendet, aber der S3-Speicher funktioniert nicht: Hochladen schlägt fehl. Angaben korrigieren und erneut anwenden (docs/ANLEITUNG-S3.md)."
fi
say "Angewendet, /ready antwortet."
