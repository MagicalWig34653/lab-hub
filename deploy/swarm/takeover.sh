#!/usr/bin/env bash
# Bestand übernehmen (Karte 612327B0): aus der deploy/.env der alten Skripte wird die .env in der Wurzel. Mit `.` einbinden;
# update.sh ruft das selbst auf. Nicht in Todolino: dort gab es keinen Bestand in anderem Format.
#  - Passwort und Schlüssel bleiben in den vorhandenen Secrets lh_db_password und lh_secret_key (nur die Namen stehen in der .env).
#  - Das Einrichtungs-Token stand im Klartext in .env und wird zum Secret <stack>_setup_token (ohne Token: Zufallswert).
#  - Stackname, Volumes, Netz und Knoten-Label bleiben, damit die Daten weiter benutzt werden.
#  - Die alte deploy/.env bleibt unverändert liegen.
# Braucht secrets.sh (env_file_value) oder bindet es selbst ein.
declare -F env_file_value >/dev/null 2>&1 || . "$(dirname "${BASH_SOURCE[0]}")/secrets.sh"

TAKEOVER_DEFAULT_REPO=ghcr.io/magicalwig34653/lab-hub

# Fest eingestellt, nicht mehr aus der Env-Datei gelesen (docs/ENV-INVENTUR.md). Gibt den festen Wert aus, sonst Rückgabe 1.
fixed_value() {
  case "$1" in
    LABHUB_MODE) echo "Compose" ;;
    DB_TLS) echo "disable: die Datenbank muss Verbindungen ohne TLS annehmen" ;;
    BACKEND_REPLICAS) echo "2 (Swarm) bzw. 1 (Compose)" ;;
    WORKER_REPLICAS) echo 1 ;;
    BACKEND_CPU_LIMIT) echo 1.0 ;;
    BACKEND_MEMORY_LIMIT) echo 512M ;;
    DMS_VERIFY_INTERVAL_HOURS) echo 168 ;;
    DMS_EXPORT_RETENTION_DAYS) echo 30 ;;
    OCR_TIMEOUT_SECONDS) echo 600 ;;
    OCR_MEMORY_MB) echo 4096 ;;
    OCR_MAX_PAGES) echo 300 ;;
    RENDER_TIMEOUT_SECONDS) echo 60 ;;
    *) return 1 ;;
  esac
}
warn_fixed() { # NAME WERT
  [ -n "$2" ] && [ "$1" != LABHUB_MODE ] && [ "$1=$2" != DB_TLS=disable ] || return 0
  echo "Warnung: $1=$2 wird nicht mehr gelesen, fest eingestellt ist $(fixed_value "$1")." >&2
}

# drop_fixed_env DATEI: alte Zeilen einmal melden und entfernen; die Datei vorher liegt als DATEI.vor-fest daneben.
drop_fixed_env() {
  local file="$1" line key keep="" found=0
  while IFS= read -r line || [ -n "$line" ]; do
    key="${line%%=*}"
    if [[ "$line" =~ ^[A-Z][A-Z0-9_]*= ]] && fixed_value "$key" >/dev/null; then
      found=1
      if [ "$key" = LABHUB_MODE ]; then
        echo "Warnung: LABHUB_MODE ist nicht mehr nötig (Compose ist fest) und wurde aus $file entfernt." >&2
      else
        warn_fixed "$key" "${line#*=}"
      fi
    else
      keep+="$line"$'\n'
    fi
  done < "$file"
  [ "$found" = 1 ] || return 0
  cp -p "$file" "$file.vor-fest"
  printf '%s' "$keep" > "$file"
}

# True, wenn die Datei im Format von deploy/.env ist (alte Skripte mit LABHUB_MODE, Compose ohne).
is_legacy_env() { [ -f "$1" ] && grep -Eq '^LABHUB_(MODE|IMAGE)=' "$1"; }

# takeover_env ALT NEU: schreibt NEU (Modus 0600). TAKEOVER_DRY=1: legt kein Secret an. Rückgabe 1 mit Meldung, ohne etwas zu schreiben.
takeover_env() {
  local old="$1" new="$2" mode stack image repo tag worker token_secret token line key tmp s in_stack
  _to_err() { printf 'Bestand nicht übernommen: %s\n' "$*" >&2; return 1; }
  is_legacy_env "$old" || { _to_err "$old ist keine deploy/.env der alten Skripte."; return 1; }
  mode="$(env_file_value "$old" LABHUB_MODE)"
  case "$mode" in
    1) in_stack=true ;;
    2) in_stack=false ;;
    3|"") _to_err "Betriebsart 3 (Compose) bleibt bei deploy/update.sh."; return 1 ;;
    *) _to_err "LABHUB_MODE=$mode in $old ist unbekannt."; return 1 ;;
  esac
  [ ! -e "$new" ] || { _to_err "$new gibt es schon; nichts wird überschrieben."; return 1; }
  stack="$(env_file_value "$old" LABHUB_STACK)"
  [[ "$stack" =~ ^[a-z][a-z0-9-]*$ ]] || { _to_err "Stackname '$stack' (LABHUB_STACK): nur Kleinbuchstaben, Ziffern und '-'."; return 1; }
  image="$(env_file_value "$old" LABHUB_IMAGE)"
  [ -n "$image" ] || { _to_err "LABHUB_IMAGE fehlt in $old."; return 1; }
  case "$image" in *@*) _to_err "LABHUB_IMAGE mit Digest (@sha256) wird nicht übernommen; einen Tag eintragen."; return 1 ;; esac
  if [[ "${image##*/}" == *:* ]]; then repo="${image%:*}"; tag="${image##*:}"; else repo="$image"; tag=latest; fi
  worker="$(env_file_value "$old" LABHUB_WORKER_IMAGE)"
  if [ -n "$worker" ] && [ "$worker" != "${image}-worker" ] && [ "$worker" != "${repo}:${tag}-worker" ]; then
    _to_err "eigenes Worker-Image '$worker': es muss ${repo}:${tag}-worker heißen."; return 1
  fi
  for s in lh_db_password lh_secret_key; do
    docker secret inspect "$s" >/dev/null 2>&1 || { [ "${TAKEOVER_DRY:-0}" = 1 ] || { _to_err "Docker-Secret $s fehlt (auf dem Swarm-Manager ausführen)."; return 1; }; }
  done
  token_secret="${stack}_setup_token"
  if [ "${TAKEOVER_DRY:-0}" != 1 ] && ! docker secret inspect "$token_secret" >/dev/null 2>&1; then
    token="$(env_file_value "$old" SETUP_TOKEN)"; [ -n "$token" ] || token="$(sec_random_hex)"
    printf '%s' "$token" | docker secret create "$token_secret" - >/dev/null || { _to_err "Secret $token_secret konnte nicht angelegt werden."; return 1; }
    token=""
  fi
  tmp="$(umask 077; mktemp "${new}.XXXXXX")"
  {
    echo "# Übernommen aus der alten deploy/.env. Keine Geheimnisse in dieser Datei."
    echo "LABHUB_STACK=$stack"
    [ "$repo" = "$TAKEOVER_DEFAULT_REPO" ] || echo "LABHUB_IMAGE_REPO=$repo"
    echo "LABHUB_IMAGE_TAG=$tag"
    echo "DB_IN_STACK=$in_stack"
    echo "DB_PASSWORD_SECRET=lh_db_password"
    echo "SECRET_KEY_SECRET=lh_secret_key"
    echo "SETUP_TOKEN_SECRET=$token_secret"
    [ -n "$(env_file_value "$old" BACKEND_PORT)" ] || echo "BACKEND_PORT=8080"
    if [ "$in_stack" = true ] && [ -z "$(env_file_value "$old" DB_HOST)" ]; then echo "DB_HOST=db"; fi
    # Was die alten Skripte als Standard ließen, ausdrücklich festhalten (die Vorlage hat andere Vorschläge).
    [ -n "$(env_file_value "$old" OBJECT_STORE)" ] || echo "OBJECT_STORE=db"
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      [[ "$line" =~ ^([A-Z][A-Z0-9_]*)=(.+)$ ]] || continue
      key="${BASH_REMATCH[1]}"
      if fixed_value "$key" >/dev/null; then warn_fixed "$key" "${BASH_REMATCH[2]}"; continue; fi
      case "$key" in
        LABHUB_STACK|LABHUB_IMAGE|LABHUB_WORKER_IMAGE|SETUP_TOKEN) continue ;;
        BACKEND_BIND|OCR_WORKER_CPUS|OCR_WORKER_MEMORY) continue ;; # nur Compose
        DB_PASSWORD|SECRET_KEY) echo "Warnung: $key stand im Klartext in $old und wird nicht übernommen." >&2; continue ;;
      esac
      printf '%s\n' "$line"
    done < "$old"
  } > "$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$new"
}
