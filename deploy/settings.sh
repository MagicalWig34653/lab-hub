#!/usr/bin/env bash
# Einstellungen einer bestehenden LAB-hub-Installation ansehen, prüfen und ändern (nach deploy/setup.sh).
#
# Aufruf: deploy/settings.sh [Optionen]
#   (ohne Option)          am Terminal: häufige Einstellungen abfragen; sonst wie --show
#   --show                 aktuelle Einstellungen aus deploy/.env und den Zustand der Secrets zeigen (nie deren Werte)
#   --check                .env und Secrets prüfen (Pflichtwerte, Format, Schlüssellänge); Exit-Code 1 bei Fehlern
#   --set NAME=WERT        Einstellung setzen (mehrfach möglich); erlaubt sind nur Variablen, die Compose/Stack lesen
#   --unset NAME           Einstellung entfernen (Standardwert aus Compose/Stack gilt wieder)
#   --setup-token new|off  Einrichtungs-Token für den ersten Owner erzeugen (einmal angezeigt) bzw. entfernen
#   --allow-rp-id-change   nötig, um WEBAUTHN_RP_ID zu ändern (entwertet alle Passkeys)
#   --apply                Änderungen anwenden (Compose: up -d; Swarm: stack deploy)
#   --dry-run              nur zeigen, was sich ändern würde; nichts schreiben, keine Docker-Aufrufe
#   --env-file DATEI       Konfiguration (Standard: deploy/.env)
#
# Passwörter und Schlüssel (lh_db_password, lh_secret_key) stehen nie in .env und werden hier nur geprüft, nie ausgegeben.
# Image-Wechsel: deploy/update.sh --image …   Betriebsart und Stackname: nur über eine neue Einrichtung.
set -euo pipefail
umask 077

HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$HERE/.env"; DRY=0; APPLY=0; SHOW=0; CHECK=0; RP_CHANGE=0; TOKEN=""
SETS=(); UNSETS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --show) SHOW=1; shift ;;
    --check) CHECK=1; shift ;;
    --set) SETS+=("${2:?Wert für --set fehlt (NAME=WERT)}"); shift 2 ;;
    --unset) UNSETS+=("${2:?Name für --unset fehlt}"); shift 2 ;;
    --setup-token) TOKEN="${2:?new oder off}"; shift 2 ;;
    --allow-rp-id-change) RP_CHANGE=1; shift ;;
    --apply) APPLY=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --env-file) ENV_FILE="${2:?Wert für --env-file fehlt}"; shift 2 ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
  esac
done
case "$TOKEN" in ""|new|off) ;; *) echo "--setup-token: new oder off" >&2; exit 64 ;; esac

die() { echo "Fehler: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
[ -f "$ENV_FILE" ] || die "Konfiguration nicht gefunden: $ENV_FILE (zuerst deploy/setup.sh ausführen)"

get() { sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1 | tr -d "\"'"; }
MODE="$(get LABHUB_MODE)"; STACK="$(get LABHUB_STACK)"

# Erlaubte Namen: alles, was Compose-Datei und Stack aus der Umgebung lesen (bleibt so automatisch aktuell)
ALLOWED="$(grep -ohE '\$\{[A-Z][A-Z0-9_]*' "$HERE/compose/compose.yaml" "$HERE"/swarm/*.yaml | cut -c3- | sort -u | tr '\n' ' ')"
# Nicht hier änderbar (mit Begründung)
LOCKED=" LABHUB_MODE LABHUB_STACK LABHUB_IMAGE "
SECRETISH='(PASSWORD|SECRET|PRIVATE_KEY)'

validate() { # validate NAME WERT -> Fehlertext oder leer
  local n="$1" v="$2"
  [[ "$v" =~ ^[A-Za-z0-9_.,:/@+=*\ -]*$ ]] && [[ "$v" != *" "* ]] || { echo "nur Buchstaben, Ziffern und _ . , : / @ + = * - erlaubt (keine Leerzeichen, Anführungszeichen oder \$)"; return; }
  [ -n "$v" ] || return 0
  case "$n" in
    PUBLIC_URL) [[ "$v" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || echo "Form http(s)://name[:port] ohne Pfad" ;;
    WEBAUTHN_RP_ID|DB_HOST) [[ "$v" =~ ^[A-Za-z0-9.-]+$ ]] || echo "Host-Name ohne Schema und Port" ;;
    DB_TLS) [[ "$v" =~ ^(require|disable)$ ]] || echo "require oder disable" ;;
    *_ENABLED|*_VERIFY|DMS_ALLOW_INTERNAL_TARGETS) [[ "$v" =~ ^(true|false)$ ]] || echo "true oder false" ;;
    OBJECT_STORE) [[ "$v" =~ ^(db|fs)$ ]] || echo "db oder fs" ;;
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
  if [[ "$n" =~ $SECRETISH ]]; then echo "$n: Passwörter und Schlüssel gehören nicht in .env (Docker-Secrets, siehe docs/DEPLOYMENT.md)" >&2; errors=1; continue; fi
  case "$LOCKED" in *" $n "*) echo "$n: hier nicht änderbar (Image: deploy/update.sh --image; Betriebsart/Stack: neue Einrichtung)" >&2; errors=1; continue ;; esac
  case " $ALLOWED " in *" $n "*) ;; *) echo "$n: unbekannte Einstellung (erlaubt: $ALLOWED)" >&2; errors=1; continue ;; esac
  msg="$(validate "$n" "$v")"; [ -z "$msg" ] || { echo "$n: $msg" >&2; errors=1; continue; }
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

NEW_TOKEN=""
case "$TOKEN" in
  new) NEW_TOKEN="$(openssl rand -hex 24)"; CHANGES+=("SETUP_TOKEN=$NEW_TOKEN") ;;
  off) CHANGES+=("-SETUP_TOKEN") ;;
esac

# ---- Abfrage am Terminal (ohne Optionen) ----
INTERACTIVE=0
if [ "${#CHANGES[@]}" = 0 ] && [ "$SHOW" = 0 ] && [ "$CHECK" = 0 ] && [ "$APPLY" = 0 ] && [ -t 0 ] && [ -t 1 ]; then
  INTERACTIVE=1
  say "LAB hub – Einstellungen ($ENV_FILE)"
  say "Eingabe leer lassen = Wert behalten, '-' = Wert entfernen (Standard gilt)."
  for n in PUBLIC_URL TRUSTED_PROXIES BACKEND_REPLICAS WORKER_REPLICAS DMS_OCR_ENABLED DMS_MAIL_HOST_ALLOWLIST DMS_MAIL_PORT_ALLOWLIST \
           DMS_IMPORT_HOST_ALLOWLIST DMS_FOLDER_SOURCE DMS_IMPORT_SOURCE DMS_TENANT_QUOTA_BYTES PWA_HSTS_MAX_AGE; do
    case " $ALLOWED " in *" $n "*) ;; *) continue ;; esac
    cur="$(get "$n")"
    while :; do
      read -r -p "  $n${cur:+ [$cur]}: " v || v=""
      [ -n "$v" ] || break
      if [ "$v" = "-" ]; then CHANGES+=("-$n"); break; fi
      msg="$(validate "$n" "$v")"; [ -z "$msg" ] || { say "    ungültig: $msg"; continue; }
      [ "$v" = "$cur" ] || CHANGES+=("$n=$v"); break
    done
  done
  read -r -p "  Einrichtungs-Token für den ersten Owner erzeugen? [j/N]: " v || v=""
  case "$v" in j|J|y|Y) NEW_TOKEN="$(openssl rand -hex 24)"; CHANGES+=("SETUP_TOKEN=$NEW_TOKEN") ;; esac
fi

# ---- Anzeigen ----
secret_state() { # secret_state NAME -> Zustand ohne Wert
  local f="$HERE/compose/secrets/$1"
  if [ "$MODE" = 3 ]; then
    [ -f "$f" ] || { echo "fehlt ($f)"; return; }
    echo "vorhanden ($(wc -c < "$f" | tr -d ' ') Byte)"
  elif [ "$DRY" = 1 ] || ! command -v docker >/dev/null 2>&1; then echo "nicht geprüft (Docker-Secret)"
  elif docker secret inspect "$1" >/dev/null 2>&1; then echo "vorhanden (Docker-Secret)"
  else echo "fehlt (Docker-Secret)"; fi
}
show() {
  say "Konfiguration: $ENV_FILE   Betriebsart: ${MODE:-?}   Stack: ${STACK:-?}"
  grep -E '^[A-Z][A-Z0-9_]*=' "$ENV_FILE" | while IFS='=' read -r n v; do
    if [ "$n" = SETUP_TOKEN ] && [ -n "$v" ]; then v="(gesetzt, nach der Einrichtung entfernen: --setup-token off)"; fi
    printf '  %-28s %s\n' "$n" "$v"
  done
  say "Secrets (Werte werden nie angezeigt):"
  for s in lh_db_password lh_secret_key; do printf '  %-28s %s\n' "$s" "$(secret_state "$s")"; done
}

check() {
  local bad=0 n v msg
  case "$MODE" in 1|2|3) ;; *) echo "  LABHUB_MODE fehlt oder ungültig" >&2; bad=1 ;; esac
  local req="LABHUB_STACK LABHUB_IMAGE PUBLIC_URL WEBAUTHN_RP_ID DB_NAME DB_USER"
  [ "$MODE" = 3 ] || req="$req LABHUB_WORKER_IMAGE"   # Swarm kennt keinen verschachtelten Standardwert (<LABHUB_IMAGE>-worker)
  for n in $req; do [ -n "$(get "$n")" ] || { echo "  $n fehlt" >&2; bad=1; }; done
  while IFS='=' read -r n v; do
    v="$(printf '%s' "$v" | tr -d "\"'")"
    if [[ "$n" =~ $SECRETISH ]] && [ -n "$v" ]; then echo "  $n: Geheimnis als Klartext in .env (in ein Docker-Secret verschieben)" >&2; bad=1; fi
    msg="$(validate "$n" "$v")"; [ -z "$msg" ] || { echo "  $n: $msg" >&2; bad=1; }
  done < <(grep -E '^[A-Z][A-Z0-9_]*=' "$ENV_FILE")
  local host; host="$(get PUBLIC_URL | sed -E 's#^https?://##; s#:[0-9]+$##')"
  [ "$host" = "$(get WEBAUTHN_RP_ID)" ] || say "  Hinweis: WEBAUTHN_RP_ID ($(get WEBAUTHN_RP_ID)) ist nicht der Host von PUBLIC_URL ($host)"
  if [ "$MODE" = 3 ]; then
    for s in lh_db_password lh_secret_key; do [ -s "$HERE/compose/secrets/$s" ] || { echo "  Secret-Datei $s fehlt oder ist leer" >&2; bad=1; }; done
    if [ -s "$HERE/compose/secrets/lh_secret_key" ] && [ "$(wc -c < "$HERE/compose/secrets/lh_secret_key" | tr -d ' ')" -lt 32 ]; then
      echo "  lh_secret_key ist kürzer als 32 Byte (Backend startet nicht)" >&2; bad=1
    fi
  elif [ "$DRY" = 0 ] && command -v docker >/dev/null 2>&1; then
    for s in lh_db_password lh_secret_key; do docker secret inspect "$s" >/dev/null 2>&1 || { echo "  Docker-Secret $s fehlt" >&2; bad=1; }; done
  fi
  [ -z "$(get SETUP_TOKEN)" ] || say "  Hinweis: SETUP_TOKEN ist gesetzt; nach der Einrichtung des ersten Owners entfernen (--setup-token off)"
  if [ "$bad" = 0 ]; then say "Prüfung: ok"; else say "Prüfung: Fehler (siehe oben)"; fi
  return "$bad"
}

if [ "${#CHANGES[@]}" = 0 ]; then
  if [ "$CHECK" = 1 ]; then check; exit $?; fi
  [ "$INTERACTIVE" = 1 ] && say "Keine Änderung."
  [ "$APPLY" = 1 ] || { show; exit 0; }
fi

# ---- Schreiben ----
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
case "$MODE" in
  3)
    # Compose erstellt nur Dienste mit geänderter Konfiguration neu; migrate läuft dabei erneut (idempotent, Advisory Lock)
    docker compose --env-file "$ENV_FILE" -f "$HERE/compose/compose.yaml" up -d
    url="http://${BACKEND_BIND:-127.0.0.1}:${BACKEND_PORT:-8080}/ready"
    for _ in $(seq 1 60); do curl -fsS --max-time 3 "$url" >/dev/null 2>&1 && { say "Angewendet, /ready antwortet."; exit 0; }; sleep 2; done
    die "Backend meldet nicht /ready: docker compose -f $HERE/compose/compose.yaml logs backend" ;;
  1|2)
    FILES=(-c "$HERE/swarm/stack.yaml"); [ "$MODE" = 1 ] && FILES+=(-c "$HERE/swarm/stack.db.yaml")
    # Nicht auf Konvergenz warten (neuere Docker-Versionen tun das sonst, ohne Zeitlimit); Swarm rollt im Hintergrund aus
    DETACH=(); docker stack deploy --help 2>/dev/null | grep -q -- '--detach' && DETACH=(--detach=true)
    docker stack deploy ${DETACH[@]+"${DETACH[@]}"} --with-registry-auth "${FILES[@]}" "$STACK"
    say "Angewendet (rollierend). Status: docker service ps ${STACK}_backend" ;;
  *) die "LABHUB_MODE in $ENV_FILE ungültig" ;;
esac
