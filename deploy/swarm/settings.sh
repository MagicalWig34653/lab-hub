#!/usr/bin/env bash
# Einstellungen der Env-Datei (stack.env) per Menü (whiptail/dialog) oder Kommandozeile bearbeiten.
#
# Aufruf: deploy/swarm/settings.sh [Optionen]
#   (ohne Aktion)     Menü starten (braucht whiptail oder dialog)
#   --env PFAD        Env-Datei (Standard: .env in der Wurzel; die alte deploy/swarm/stack.env noch diese Version)
#   --list            alle Variablen mit Wert, Default und Quelle
#   --get KEY         Wert einer Variablen ausgeben (Geheimnisse nie)
#   --set KEY=VALUE   Wert prüfen und speichern (mit Sicherung); mehrfach möglich
#   --unset KEY       Variable aus der Datei nehmen (zurück auf den Default); mehrfach möglich
#   --info KEY        ausführliche Erklärung einer Variablen
#   --secret KEY      Geheimnis eintippen: Wert von stdin (am Terminal verdeckt mit Wiederholung), z. B.
#                     printf '%s' "$PASSWORT" | settings.sh --secret DB_PASSWORD. KEY: DB_PASSWORD, SETUP_TOKEN, SECRET_KEY.
#                     Das Skript legt das Swarm-Secret selbst an. Gibt es das Secret schon, entsteht ein neues mit versioniertem
#                     Namen (name_v2); update.sh entfernt das alte erst nach erfolgreichem Rollout. SECRET_KEY wird nie ersetzt
#                     (nur angelegt, wenn er fehlt, z. B. nach einem Umzug). Es wird nie ein Wert angezeigt.
#   --check           gesamte Datei prüfen (Typ, Grenzen, Konflikte, unbekannte Variablen, Geheimnisse)
#   -h, --help        diese Hilfe
#
# Metadaten: config-extra.tsv (alle Variablen), config-help.tsv (ausführliche Erklärungen) und die Vorlage .env.example
# (aktive Zeilen sind der Default). Geheimnisse werden nie angezeigt und nie in die Datei geschrieben. Gespeichert wird atomar
# (temporäre Datei im selben Verzeichnis, dann mv) mit Modus 0600; vorher entsteht eine Sicherung <Datei>.bak.JJJJMMTT-HHMMSS.
# Ausgerollt wird nur im Menü ("Anwenden") nach Bestätigung (update.sh); --set, --unset und --secret rollen nie aus.
#
# Abweichungen von Todolino (Karte 612327B0): Variablen und Geheimnisse von lab-hub. --generate und --secret-file gibt es nicht,
# weil lab-hub weder einen Konfigurationsschlüssel für die Weboberfläche noch Schlüsseldateien (GitHub-App, APNs) hat.

set -euo pipefail

# Test-Hook SETTINGS_TEST_BASH_VERSION: simuliert eine andere Bash-Version, um die Prüfung testen zu können.
BASH_VER="${SETTINGS_TEST_BASH_VERSION:-$BASH_VERSION}"
BASH_MAJOR="${BASH_VER%%.*}"; BASH_REST="${BASH_VER#*.}"; BASH_MINOR="${BASH_REST%%[!0-9]*}"
if [ "$BASH_MAJOR" -lt 4 ] || { [ "$BASH_MAJOR" -eq 4 ] && [ "${BASH_MINOR:-0}" -lt 4 ]; }; then
  echo "settings.sh braucht Bash 4.4 oder neuer (gefunden: ${BASH_VER}). macOS liefert Bash 3.2 (brew install bash); auf dem Server (Linux) ist Bash 5 üblich." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEMPLATE="$REPO_ROOT/.env.example"
TSV_EXTRA="${SETTINGS_EXTRA:-$SCRIPT_DIR/config-extra.tsv}"
TSV_HELP="${SETTINGS_HELP:-$SCRIPT_DIR/config-help.tsv}"
UPDATE_SCRIPT="$SCRIPT_DIR/update.sh"
# shellcheck source=secrets.sh
. "$SCRIPT_DIR/secrets.sh"
# shellcheck source=takeover.sh
. "$SCRIPT_DIR/takeover.sh"
ENV_FILE=""
BACKTITLE="lab-hub (Swarm): Einstellungen"
# Geheimnisse, die nie in der Datei stehen dürfen (Tabellen-Einträge mit secret=1 kommen dazu).
SECRET_ENV_KEYS=" DB_PASSWORD SECRET_KEY SETUP_TOKEN S3_ACCESS_KEY S3_SECRET_KEY "
# Stack-Standard der Image-Variable (stack.yaml), wenn die Datei keinen Tag nennt.
STACK_DEFAULT_TAG=latest

die() { echo "Fehler: $*" >&2; exit 1; }
url_host() { printf '%s' "$1" | sed -E 's#^https?://##; s#[:/].*$##'; }

# ---------------------------------------------------------------- Tabellen und Vorlage
declare -a KEYS=()
declare -A T_GROUP=() T_TYPE=() T_DEF=() T_UNIT=() T_MIN=() T_MAX=() T_CHOICES=() T_SECRET=() T_SUM=() T_ORIGIN=()
declare -A TPL_VAL=() T_HELP=()

load_help() { # optionale Datei key<TAB>Text; "\n" im Text = Zeilenumbruch
  local k t
  [ -r "$TSV_HELP" ] || return 0
  while IFS=$'\x1f' read -r k t; do
    [ -n "$k" ] || continue
    T_HELP[$k]="${t//\\n/$'\n'}"
  done < <(awk -F'\t' -v OFS='\037' '!/^#/ && NF >= 2 { print $1, $2 }' "$TSV_HELP")
  return 0
}

load_table() { # Datei Herkunft(registry|extra)
  local f="$1" origin="$2" k g ty d u mn mx ch se sm
  [ -r "$f" ] || die "Tabelle fehlt: $f"
  # Unit Separator als Trenner: Tabulatoren würden leere Felder zusammenziehen.
  while IFS=$'\x1f' read -r k g ty d u mn mx ch _ se sm; do
    [ -n "$k" ] || continue
    if [ -n "${T_GROUP[$k]+x}" ]; then continue; fi
    T_GROUP[$k]="$g"; T_TYPE[$k]="$ty"; T_DEF[$k]="$d"; T_UNIT[$k]="$u"; T_MIN[$k]="$mn"; T_MAX[$k]="$mx"
    T_CHOICES[$k]="$ch"; T_SECRET[$k]="$se"; T_SUM[$k]="$sm"; T_ORIGIN[$k]="$origin"
    KEYS+=("$k")
  done < <(awk -F'\t' -v OFS='\037' '!/^#/ && NF >= 11 { $1 = $1; print }' "$f")
  return 0
}

load_template() { # Vorlagenwert = Default der Deploy-Variablen: aktive Zeile, sonst die auskommentierte mit Wert
  local line key val
  [ -r "$TEMPLATE" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    if [[ $line =~ ^(#\ ?)?([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[2]}"; val="${BASH_REMATCH[3]}"
      if [ -z "${BASH_REMATCH[1]}" ] || { [ -n "$val" ] && [ -z "${TPL_VAL[$key]+x}" ]; }; then
        case "$val" in \"*\"|\'*\') val="${val:1:${#val}-2}" ;; esac
        TPL_VAL[$key]="$val"
      fi
    fi
  done < "$TEMPLATE"
  return 0
}

load_tables() {
  load_table "$TSV_EXTRA" extra
  load_help
  load_template
}

# Der Wert der Vorlage, sonst der Tabellenwert.
default_of() {
  if [ "${T_ORIGIN[$1]:-}" = extra ] && [ -n "${TPL_VAL[$1]+x}" ]; then printf '%s' "${TPL_VAL[$1]}"
  else printf '%s' "${T_DEF[$1]-}"; fi
}

is_secretlike() { # Tabelle entscheidet; unbekannte Namen mit PASSWORD/KEY/SECRET/TOKEN gelten vorsichtshalber als Geheimnis
  local k="$1" up
  if [ -n "${T_SECRET[$k]+x}" ]; then [ "${T_SECRET[$k]}" = 1 ]; return; fi
  [[ $SECRET_ENV_KEYS == *" $k "* ]] && return 0
  up="${k^^}"
  [[ $up == *_FILE ]] && return 1
  [[ $up == *PASSWORD* || $up == *PASSWD* || $up == *SECRET* || $up == *KEY* || $up == *TOKEN* || $up == *CREDENTIAL* ]]
}
is_known() { [ -n "${T_GROUP[$1]+x}" ]; }

apply_label() { echo "nur ENV"; }
effect_text() { echo "nur über die Datei, wirkt nach dem nächsten Rollout"; }

# Name des Swarm-Secrets, aus dem ein Geheimnis stammt (für Hinweise).
secret_ref() { # KEY -> Variable, die den Secret-Namen trägt
  case "$1" in
    DB_PASSWORD) echo DB_PASSWORD_SECRET ;; SECRET_KEY) echo SECRET_KEY_SECRET ;; SETUP_TOKEN) echo SETUP_TOKEN_SECRET ;;
    S3_ACCESS_KEY) echo S3_ACCESS_KEY_SECRET ;; S3_SECRET_KEY) echo S3_SECRET_KEY_SECRET ;;
    *) echo "" ;;
  esac
}
secret_hint() {
  local k="$1" ref
  ref="$(secret_ref "$k")"
  printf '%s ist ein Geheimnis und steht nie in der Env-Datei.\n\n' "$k"
  if [ "$k" = SECRET_KEY ]; then
    printf 'Quelle ist das Swarm-Secret "%s", setup.sh erzeugt den Schlüssel. Er wird nie ersetzt, sonst sind gespeicherte Daten unlesbar.' "$(eff_value "$ref")"
  elif [ -n "$ref" ]; then
    printf 'Quelle ist das Swarm-Secret "%s". Eingeben oder ändern: settings.sh --secret %s (Wert über stdin) oder Menü "Geheimnis".\nEine Änderung legt ein neues Secret mit neuem Namen an (%s) und rollt es mit "Anwenden" aus; das alte wird danach entfernt.' "$(eff_value "$ref")" "$k" "$ref"
  else
    printf 'Geheimnisse gehören in ein Swarm-Secret, nicht in diese Datei.'
  fi
}

# ---------------------------------------------------------------- Env-Datei lesen
declare -a ENV_LINES=()
declare -A ENV_VAL=() ENV_COUNT=() ENV_BAD=()
declare -a ENV_BADLINES=()
declare -A PEND_SET=() PEND_UNSET=()
ENV_EXISTS=0

# Wie update.sh und setup.sh: nur ein umschließendes Anführungszeichenpaar wird entfernt, nichts wird expandiert.
env_load() {
  local line key value n=0
  ENV_LINES=(); ENV_VAL=(); ENV_COUNT=(); ENV_BAD=(); ENV_BADLINES=(); ENV_EXISTS=0
  [ -f "$ENV_FILE" ] || return 0
  ENV_EXISTS=1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"; n=$((n + 1))
    ENV_LINES+=("$line")
    case "$line" in ''|'#'*) continue ;; esac
    if [[ $line != *=* ]]; then ENV_BADLINES+=("Zeile $n: KEY=VALUE erwartet"); continue; fi
    key="${line%%=*}"; value="${line#*=}"
    if ! [[ $key =~ ^[A-Z][A-Z0-9_]*$ ]]; then ENV_BADLINES+=("Zeile $n: ungültiger Variablenname"); continue; fi
    case "$value" in \"*\"|\'*\') value="${value:1:${#value}-2}" ;; esac
    ENV_VAL[$key]="$value"
    ENV_COUNT[$key]=$(( ${ENV_COUNT[$key]:-0} + 1 ))
    if [[ $value == *'$'* || $value == *'`'* || $value == *\\* ]]; then ENV_BAD[$key]="enthält \$, Backtick oder Backslash (update.sh liest die Datei mit source)"
    else unset 'ENV_BAD[$key]'; fi
  done < "$ENV_FILE"
  return 0
}

# Wert so schreiben, dass source und setup.sh ihn unverändert lesen: ohne Anführungszeichen, wenn das gefahrlos geht.
quote_value() {
  if [[ $1 =~ ^[A-Za-z0-9_./:@,+%=-]*$ ]]; then printf '%s' "$1"
  elif [[ $1 == *'"'* ]]; then printf "'%s'" "$1"
  else printf '"%s"' "$1"; fi
}

# ---------------------------------------------------------------- wirksamer Zustand (Datei + offene Änderungen)
in_file() { [ -n "${ENV_COUNT[$1]+x}" ]; }
is_set() {
  if [ -n "${PEND_UNSET[$1]+x}" ]; then return 1; fi
  if [ -n "${PEND_SET[$1]+x}" ]; then return 0; fi
  in_file "$1"
}
eff_value() {
  local k="$1"
  if [ -n "${PEND_UNSET[$k]+x}" ]; then default_of "$k"
  elif [ -n "${PEND_SET[$k]+x}" ]; then printf '%s' "${PEND_SET[$k]}"
  elif in_file "$k"; then printf '%s' "${ENV_VAL[$k]}"
  else default_of "$k"; fi
}
file_val() { # Wert nur, wenn die Datei (oder eine offene Änderung) ihn setzt; Defaults zählen nicht (für Konfliktprüfungen)
  local k="$1"
  if [ -n "${PEND_UNSET[$k]+x}" ]; then return 0; fi
  if [ -n "${PEND_SET[$k]+x}" ]; then printf '%s' "${PEND_SET[$k]}"
  elif in_file "$k"; then printf '%s' "${ENV_VAL[$k]}"; fi
  return 0
}
queue_set() { # KEY WERT (bereits geprüft)
  # Ohne Zeile WEBAUTHN_RP_ID ist der Host von PUBLIC_URL die Passkey-Domain: bei einem Wechsel die alte festhalten, die Prüfung lehnt dann ab.
  if [ "$1" = PUBLIC_URL ] && [ -z "$(file_val WEBAUTHN_RP_ID)" ]; then
    local old; old="$(url_host "$(file_val PUBLIC_URL)")"
    [ -z "$old" ] || [ "$old" = "$(url_host "$2")" ] || PEND_SET[WEBAUTHN_RP_ID]="$old"
  fi
  unset 'PEND_UNSET[$1]'
  if [ -z "${PEND_SET[$1]+x}" ] && in_file "$1" && [ "${ENV_VAL[$1]}" = "$2" ] && [ "${ENV_COUNT[$1]}" = 1 ]; then return 0; fi
  PEND_SET[$1]="$2"
  return 0
}
queue_unset() {
  unset 'PEND_SET[$1]'
  if in_file "$1"; then PEND_UNSET[$1]=1; fi
  return 0
}
pending_count() { echo $(( ${#PEND_SET[@]} + ${#PEND_UNSET[@]} )); }

# ---------------------------------------------------------------- Validierung
V_ERR=""

mailbox_ok() {
  local v="$1" local_part domain label
  [ "${#v}" -le 254 ] || return 1
  [[ $v =~ ^[A-Za-z0-9._%+!-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$ ]] || return 1
  local_part="${v%@*}"; domain="${v#*@}"
  [ "${#local_part}" -le 64 ] && [[ $local_part != .* && $local_part != *. && $local_part != *..* ]] || return 1
  local IFS=.
  for label in $domain; do
    [ -n "$label" ] && [ "${#label}" -le 63 ] && [[ $label != -* && $label != *- ]] || return 1
  done
  return 0
}

validate_text() { # KEY WERT REGEL; Rückgabe 0 = gültig, sonst V_ERR
  local val="$2" rule="$3"
  case "$rule" in
    free) ;;
    hostaddr) [[ $val =~ ^[A-Za-z0-9.:_-]+$ && $val != -* ]] || { V_ERR="Hostname oder IP-Adresse (Buchstaben, Ziffern, . : _ -)"; return 1; } ;;
    s3endpoint) s3_valid_endpoint "$val" || { V_ERR="$S3_ENDPOINT_HINT"; return 1; } ;;
    s3bucket) s3_valid_bucket "$val" || { V_ERR="$S3_BUCKET_HINT"; return 1; } ;;
    s3region) s3_valid_region "$val" || { V_ERR="Buchstaben, Ziffern, _ -"; return 1; } ;;
    backuptarget) [[ $val = labhub-backups || $val =~ ^/[A-Za-z0-9_./-]+$ ]] || { V_ERR="labhub-backups (Volume) oder ein absoluter Pfad ohne Leerzeichen"; return 1; } ;;
    dbmemory) [[ $val =~ ^(auto|[1-9][0-9]*[GgMm])$ ]] || { V_ERR="auto oder eine Größe wie 2G"; return 1; } ;;
    managed) ;; # von update.sh und move-db.sh gepflegt; --set lehnt ab
    dbhost) [[ $val =~ ^[A-Za-z0-9][A-Za-z0-9.:_-]*$ ]] || { V_ERR="Hostname oder IP-Adresse des DB-Servers"; return 1; } ;;
    dbuser) [[ $val =~ ^[a-zA-Z][a-zA-Z0-9_.-]{0,63}$ ]] || { V_ERR="Buchstabe am Anfang, dann Buchstaben, Ziffern, _ . - (höchstens 64 Zeichen)"; return 1; } ;;
    dbident) [[ $val =~ ^[a-zA-Z][a-zA-Z0-9_]{0,63}$ ]] || { V_ERR="Buchstabe am Anfang, dann Buchstaben, Ziffern, _ (höchstens 64 Zeichen)"; return 1; } ;;
    mailbox) mailbox_ok "$val" || { V_ERR="gültige E-Mail-Adresse erwartet"; return 1; } ;;
    appleid) [[ $val =~ ^[A-Z0-9]{10}$ ]] || { V_ERR="genau 10 Zeichen A-Z und 0-9"; return 1; } ;;
    list) [[ $val =~ ^[A-Za-z0-9._-]+([[:space:]]*,[[:space:]]*[A-Za-z0-9._-]+)*$ ]] || { V_ERR="kommagetrennte Liste ohne leere Einträge (Buchstaben, Ziffern, . _ -)"; return 1; } ;;
    netlist) [[ $val =~ ^([A-Za-z0-9._-]+|[0-9A-Fa-f.:]+(/[0-9]{1,3})?)([[:space:]]*,[[:space:]]*([A-Za-z0-9._-]+|[0-9A-Fa-f.:]+(/[0-9]{1,3})?))*$ ]] \
               || { V_ERR="kommagetrennte Liste aus Hostnamen, IP-Adressen und Netzen (CIDR), ohne leere Einträge"; return 1; } ;;
    httpurl) [[ $val =~ ^https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[^[:space:]?#@]*)?$ ]] || { V_ERR="http(s)-Adresse ohne Zugangsdaten, Query und Fragment"; return 1; } ;;
    origin) [[ $val =~ ^https://[a-z0-9][a-z0-9.-]*(:[0-9]{1,5})?$ || $val =~ ^http://localhost(:[0-9]{1,5})?$ ]] \
              || { V_ERR="https://host[:port] in Kleinbuchstaben, ohne Pfad (http nur für localhost)"; return 1; } ;;
    host) [[ $val =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { V_ERR="Hostname in Kleinbuchstaben, ohne Schema und Port"; return 1; } ;;
    stackname) [[ $val =~ ^[a-z][a-z0-9-]{0,30}$ ]] || { V_ERR="Kleinbuchstaben, Ziffern, Bindestrich; beginnt mit Buchstabe; höchstens 31 Zeichen"; return 1; } ;;
    imagetag) [[ $val =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || { V_ERR="ungültiges Image-Tag"; return 1; } ;;
    memlimit) [[ $val =~ ^[0-9]+(\.[0-9]+)?[bBkKmMgG]?$ ]] || { V_ERR="Zahl mit optionaler Einheit, z. B. 512M"; return 1; } ;;
    secretname) [[ $val =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$ ]] || { V_ERR="Name eines Swarm-Secrets: Buchstaben, Ziffern, _ . - (höchstens 64 Zeichen)"; return 1; } ;;
    *) V_ERR="unbekannte Regel '$rule' in der Tabelle"; return 1 ;;
  esac
  return 0
}

# Prüft einen Wert gegen die Tabelle; Rückgabe 0 = gültig. Leer ist gültig, wenn der Default leer ist oder die Regel auf ? endet.
validate() { # KEY WERT
  local key="$1" val="$2" type base rule="" lo hi n opt=0 def
  type="${T_TYPE[$key]}"; base="${type%%:*}"; [[ $type == *:* ]] && rule="${type#*:}"
  if [[ $rule == *\? ]]; then rule="${rule%\?}"; opt=1; fi
  lo="${T_MIN[$key]}"; hi="${T_MAX[$key]}"; def="$(default_of "$key")"
  V_ERR=""
  if [[ $val =~ [[:cntrl:]] ]]; then V_ERR="Steuerzeichen und Zeilenumbrüche sind nicht erlaubt"; return 1; fi
  if [[ $val == *'$'* || $val == *'`'* || $val == *\\* ]]; then V_ERR="\$, Backtick und Backslash sind nicht erlaubt (update.sh liest die Datei mit source)"; return 1; fi
  if [[ $val == *'"'* && $val == *"'"* ]]; then V_ERR="gemischte Anführungszeichen (\" und ') werden nicht unterstützt"; return 1; fi
  if [ "$base" = secret ]; then V_ERR="Geheimnisse gehören nicht in die Datei"; return 1; fi
  if [ -z "$val" ]; then
    if [ -z "$def" ] || [ "$opt" = 1 ]; then return 0; fi
    V_ERR="leerer Wert nicht erlaubt (Default: $def); zum Zurücksetzen --unset verwenden"; return 1
  fi
  case "$base" in
    int)
      [[ $val =~ ^(0|[1-9][0-9]{0,11})$ ]] || { V_ERR="muss eine ganze Zahl sein (ohne führende Nullen)"; return 1; }
      n=$((10#$val))
      if [ "$n" -lt "$lo" ] || [ "$n" -gt "$hi" ]; then V_ERR="muss zwischen $lo und $hi liegen"; return 1; fi ;;
    number)
      [[ $val =~ ^[0-9]{1,9}(\.[0-9]{1,6})?$ ]] || { V_ERR="muss eine Zahl sein (Dezimalpunkt)"; return 1; }
      awk -v v="$val" -v lo="$lo" -v hi="$hi" 'BEGIN { exit !(v + 0 >= lo + 0 && v + 0 <= hi + 0) }' \
        || { V_ERR="muss zwischen $lo und $hi liegen"; return 1; } ;;
    bool) [ "$val" = true ] || [ "$val" = false ] || { V_ERR="muss true oder false sein (Kleinbuchstaben)"; return 1; } ;;
    choice) [[ "|${T_CHOICES[$key]}|" == *"|$val|"* ]] || { V_ERR="erlaubt: ${T_CHOICES[$key]//|/, }"; return 1; } ;;
    text)
      [ "${#val}" -le "$hi" ] || { V_ERR="höchstens $hi Zeichen"; return 1; }
      validate_text "$key" "$val" "$rule" || return 1 ;;
    *) V_ERR="unbekannter Typ '$type' in der Tabelle"; return 1 ;;
  esac
  return 0
}

describe_type() {
  local k="$1" t="${T_TYPE[$1]}" base="${T_TYPE[$1]%%:*}" r="" u="${T_UNIT[$1]}"
  [[ $t == *:* ]] && r="${t#*:}"
  local opt=""; [[ $r == *\? ]] && { r="${r%\?}"; opt=", leer erlaubt"; }
  case "$base" in
    int) echo "Ganzzahl ${T_MIN[$k]} bis ${T_MAX[$k]}${u:+ $u}${opt}" ;;
    number) echo "Zahl ${T_MIN[$k]} bis ${T_MAX[$k]}${u:+ $u}" ;;
    bool) echo "true oder false" ;;
    choice) echo "Auswahl: ${T_CHOICES[$k]//|/, }" ;;
    secret) echo "Geheimnis (nie in der Datei)" ;;
    text) echo "Text (${r:-free}), höchstens ${T_MAX[$k]} Zeichen$opt" ;;
    *) echo "$base" ;;
  esac
  return 0
}

# ---------------------------------------------------------------- Prüfung der gesamten Datei
declare -a CHK_ERR=() CHK_WARN=() CHK_NOTE=()
chk_err() { CHK_ERR+=("$*"); }
chk_warn() { CHK_WARN+=("$*"); }
chk_note() { CHK_NOTE+=("$*"); }

# Autoritative Prüfung der Platzierung: dieselbe Funktion wie scripts/swarm-deploy.sh (placement.sh), in sauberer Umgebung und nur mit
# den Werten aus der Datei (die Datei selbst wird nie ausgeführt). Gibt die erste Fehlermeldung aus.
placement_check() {
  local v msg; local -a vars=()
  [ -r "$SCRIPT_DIR/placement.sh" ] || return 0
  for v in PLACEMENT_CONSTRAINTS PLACEMENT_PREFERENCES EXCLUDE_LABEL PINNED_NODE PINNED_REPLICAS BACKEND_PINNED_PORT BACKEND_PORT; do
    [ -z "$(file_val "$v")" ] || vars+=("$v=$(file_val "$v")")
  done
  # shellcheck disable=SC2016  # $1 gehört zum -c Skript, nicht zu dieser Shell
  msg="$(env -i PATH="$PATH" ${vars[@]+"${vars[@]}"} "$BASH" -c '. "$1"; placement_prepare /dev/null' _ "$SCRIPT_DIR/placement.sh" 2>&1 >/dev/null </dev/null)" || true
  msg="${msg#placement: }"
  [ -z "$msg" ] || printf '%s' "${msg%%$'\n'*}"
  return 0
}

check_all() {
  CHK_ERR=(); CHK_WARN=(); CHK_NOTE=()
  local k v mode line host
  if [ "$ENV_EXISTS" = 0 ]; then
    chk_warn "Datei $ENV_FILE existiert noch nicht; zuerst setup.sh ausführen. Es gelten die Vorlagen- und Standardwerte."
  else
    if [ -L "$ENV_FILE" ]; then chk_err "Env-Datei darf kein Symlink sein (Speichern lehnt das ab)."; fi
    mode="$(stat -c '%a' "$ENV_FILE" 2>/dev/null || stat -f '%Lp' "$ENV_FILE" 2>/dev/null || echo '')"
    if [ -n "$mode" ] && [ "$mode" != 600 ]; then chk_warn "Dateimodus ist $mode, erwartet 600 (Speichern setzt 600)."; fi
  fi
  for line in ${ENV_BADLINES[@]+"${ENV_BADLINES[@]}"}; do chk_err "$line"; done
  for k in $(printf '%s\n' ${ENV_VAL[@]+"${!ENV_VAL[@]}"} | sort); do
    [ -n "$k" ] || continue
    v="${ENV_VAL[$k]}"
    if [ -n "${PEND_SET[$k]+x}" ]; then v="${PEND_SET[$k]}"; fi
    if [ -n "${PEND_UNSET[$k]+x}" ]; then continue; fi
    if [ "${ENV_COUNT[$k]}" -gt 1 ]; then chk_warn "$k steht ${ENV_COUNT[$k]}-mal in der Datei; der letzte Wert gilt."; fi
    if [ -n "${ENV_BAD[$k]+x}" ] && [ -z "${PEND_SET[$k]+x}" ]; then chk_err "$k: ${ENV_BAD[$k]}."; fi
    if is_secretlike "$k" && { is_known "$k" || [[ $SECRET_ENV_KEYS == *" $k "* ]]; }; then
      if [ -n "$v" ]; then chk_err "$k: Geheimnis in der Datei. Entfernen (--unset $k); die Quelle ist ein Swarm-Secret."
      else chk_warn "$k: gehört nicht in die Datei (leer, wird ignoriert)."; fi
      continue
    fi
    if ! is_known "$k"; then
      if is_secretlike "$k"; then chk_err "$k: unbekannte Variable, der Name deutet auf ein Geheimnis. Entfernen (--unset $k)."
      else chk_warn "$k: unbekannte Variable (nicht in den Tabellen); die Stack-Dateien verwenden sie nicht."; fi
      continue
    fi
    if ! validate "$k" "$v"; then chk_err "$k: $V_ERR"; fi
  done

  # Konflikte: Basis ist der Zustand der Datei samt offenen Änderungen; Defaults zählen nicht.
  if [ "$ENV_EXISTS" = 1 ]; then
    for k in DB_HOST PUBLIC_URL; do [ -n "$(file_val "$k")" ] || chk_err "$k fehlt (stack.yaml verlangt ihn)."; done
  fi
  if [ "$(file_val DB_IN_STACK)" = false ] && [ "$(file_val DB_HOST)" = db ]; then
    chk_err "DB_IN_STACK=false braucht in DB_HOST den Namen der externen PostgreSQL (db ist der Dienst im Stack)."
  fi
  if [ "$(file_val OBJECT_STORE)" = s3 ]; then
    for k in S3_ENDPOINT S3_BUCKET; do [ -n "$(file_val "$k")" ] || chk_err "$k fehlt (OBJECT_STORE=s3)."; done
  fi
  v="$(file_val PUBLIC_URL)"; k="$(file_val WEBAUTHN_RP_ID)"
  if [[ $v =~ ^https?://([A-Za-z0-9][A-Za-z0-9.-]*)(:[0-9]{1,5})?(/.*)?$ ]]; then
    host="${BASH_REMATCH[1],,}"
    if [ -n "$k" ] && [ "$host" != "$k" ] && [[ $host != *".$k" ]]; then
      chk_err "WEBAUTHN_RP_ID ($k) muss die Domain des Hosts von PUBLIC_URL ($host) sein oder eine übergeordnete Domain."
    fi
  fi
  if [ -n "$(file_val PINNED_REPLICAS)$(file_val BACKEND_PINNED_PORT)" ] && [ -z "$(file_val PINNED_NODE)" ]; then
    chk_note "PINNED_REPLICAS und BACKEND_PINNED_PORT wirken nur mit PINNED_NODE (ohne gibt es backend-pinned nicht)."
  fi
  v="$(placement_check)"
  [ -z "$v" ] || chk_err "Platzierung: $v"
  return 0
}

print_check() { # gibt Meldungen aus; Rückgabe 1 bei Fehlern
  local m
  for m in ${CHK_ERR[@]+"${CHK_ERR[@]}"}; do echo "FEHLER   $m"; done
  for m in ${CHK_WARN[@]+"${CHK_WARN[@]}"}; do echo "WARNUNG  $m"; done
  for m in ${CHK_NOTE[@]+"${CHK_NOTE[@]}"}; do echo "HINWEIS  $m"; done
  echo "Ergebnis: ${#CHK_ERR[@]} Fehler, ${#CHK_WARN[@]} Warnungen."
  [ "${#CHK_ERR[@]}" -eq 0 ]
}

# ---------------------------------------------------------------- Schreiben
declare -a NEW_LINES=()
TMPFILES=()
cleanup() { local f; for f in ${TMPFILES[@]+"${TMPFILES[@]}"}; do rm -f "$f"; done; return 0; }

build_new_lines() {
  local k i line last first
  NEW_LINES=(${ENV_LINES[@]+"${ENV_LINES[@]}"})
  for k in $(printf '%s\n' ${PEND_SET[@]+"${!PEND_SET[@]}"} | sort); do
    [ -n "$k" ] || continue
    if is_secretlike "$k"; then die "Interner Schutz: $k ist ein Geheimnis und wird nie in die Datei geschrieben."; fi
    last=-1; first=-1
    for i in "${!NEW_LINES[@]}"; do
      line="${NEW_LINES[$i]}"
      if [[ $line == "$k="* ]]; then last=$i
      elif [[ $line =~ ^#[[:space:]]*"$k"= ]] && [ "$first" = -1 ]; then first=$i; fi
    done
    if [ "$last" != -1 ]; then NEW_LINES[last]="$k=$(quote_value "${PEND_SET[$k]}")"
    elif [ "$first" != -1 ]; then NEW_LINES[first]="$k=$(quote_value "${PEND_SET[$k]}")"
    else NEW_LINES+=("$k=$(quote_value "${PEND_SET[$k]}")"); fi
  done
  for k in $(printf '%s\n' ${PEND_UNSET[@]+"${!PEND_UNSET[@]}"} | sort); do
    [ -n "$k" ] || continue
    for i in "${!NEW_LINES[@]}"; do
      line="${NEW_LINES[$i]}"
      if [[ $line == "$k="* ]]; then
        # Ein Geheimnis wird gelöscht, nicht auskommentiert (es soll nicht als Kommentar lesbar bleiben).
        if is_secretlike "$k"; then NEW_LINES[i]=$'\x01DELETE'; else NEW_LINES[i]="#$line"; fi
      fi
    done
  done
  local -a kept=()
  for i in "${!NEW_LINES[@]}"; do [ "${NEW_LINES[$i]}" = $'\x01DELETE' ] || kept+=("${NEW_LINES[$i]}"); done
  NEW_LINES=(${kept[@]+"${kept[@]}"})
  return 0
}

BACKUP_PATH=""
# Atomar: neue Fassung in eine temporäre Datei im selben Verzeichnis (Modus 0600), Sicherung der alten, dann mv (Rename).
write_env() {
  local fk  # Fest eingestellte Zeilen alter Installationen fallen beim ersten Speichern weg (die Sicherung .bak.* behält sie).
  for fk in "${!ENV_VAL[@]}"; do
    if fixed_value "$fk" >/dev/null; then warn_fixed "$fk" "${ENV_VAL[$fk]}"; PEND_UNSET[$fk]=1; fi
  done
  [ "$ENV_EXISTS" = 1 ] || die "Env-Datei $ENV_FILE fehlt; zuerst setup.sh ausführen (Speichern würde das Setup überspringen)."
  [ ! -L "$ENV_FILE" ] || die "Env-Datei darf kein Symlink sein"
  build_new_lines
  local dir ts bak n tmp same=0
  if [ "${#NEW_LINES[@]}" -eq "${#ENV_LINES[@]}" ]; then
    same=1
    for n in "${!NEW_LINES[@]}"; do [ "${NEW_LINES[$n]}" = "${ENV_LINES[$n]}" ] || { same=0; break; }; done
  fi
  BACKUP_PATH=""
  if [ "$same" = 1 ]; then PEND_SET=(); PEND_UNSET=(); return 0; fi
  dir="$(dirname "$ENV_FILE")"
  tmp="$(umask 077; mktemp "$dir/.settings.XXXXXX")" || die "temporäre Datei in $dir nicht anlegbar"
  TMPFILES+=("$tmp")
  if [ "${#NEW_LINES[@]}" -gt 0 ]; then printf '%s\n' "${NEW_LINES[@]}" > "$tmp"; else : > "$tmp"; fi
  chmod 600 "$tmp"
  chown --reference="$ENV_FILE" "$tmp" 2>/dev/null || true
  ts="$(date +%Y%m%d-%H%M%S)"; bak="$ENV_FILE.bak.$ts"; n=1
  while [ -e "$bak" ]; do bak="$ENV_FILE.bak.$ts-$n"; n=$((n + 1)); done
  ( umask 077; cp -p "$ENV_FILE" "$bak" ); chmod 600 "$bak"
  BACKUP_PATH="$bak"
  mv -f "$tmp" "$ENV_FILE" || die "Schreiben fehlgeschlagen; die Env-Datei ist unverändert (Sicherung: $bak)"
  PEND_SET=(); PEND_UNSET=()
  env_load
  return 0
}

show_val() { # Wert für die Anzeige (Geheimnisse nie)
  local k="$1" v="$2"
  if is_secretlike "$k"; then if [ -n "$v" ]; then printf '***'; else printf '(leer)'; fi; elif [ -z "$v" ]; then printf '(leer)'; else printf '%s' "$v"; fi
  return 0
}
redact_line() { # eine Datei-Zeile ohne Geheimnisse ausgeben
  local line="$1"
  if [[ $line =~ ^[[:space:]]*#?[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] && is_secretlike "${BASH_REMATCH[1]}"; then
    printf '%s=***' "${BASH_REMATCH[1]}"
  else printf '%s' "$line"; fi
  return 0
}

# ---------------------------------------------------------------- Konfigurationsschlüssel (Swarm-Secret)
GEN_MSG=""
GEN_ERR=""
secret_state() { # Name -> SS_STATE=exists|missing|error (SS_ERR bei error); ändert nichts
  local name="$1" err ctl rc=0
  SS_STATE=""; SS_ERR=""
  err="$(docker secret inspect "$name" 2>&1 >/dev/null)" || rc=$?
  if [ "$rc" = 0 ]; then SS_STATE=exists; return 0; fi
  # Ein Fehler kann "nicht vorhanden" oder "Docker nicht nutzbar" heißen: nur ein Swarm-Manager darf "fehlt" sagen.
  ctl="$(docker info --format '{{.Swarm.ControlAvailable}}' 2>/dev/null)" || ctl=""
  if [ "$ctl" = true ]; then SS_STATE=missing
  elif [ -z "$ctl" ]; then SS_STATE=error; SS_ERR="Docker ist nicht erreichbar (${err%%$'\n'*}). Auf einem Swarm-Manager ausführen."
  else SS_STATE=error; SS_ERR="Dieser Knoten ist kein Swarm-Manager; Secrets lassen sich nur auf einem Manager anlegen."; fi
  return 0
}
# Geheimnisse, die per --secret (stdin) oder im Menü eingegeben werden können.
SECRET_INPUT_KEYS="DB_PASSWORD SETUP_TOKEN SECRET_KEY S3_ACCESS_KEY S3_SECRET_KEY"
SEC_VALUE=""
# Prüft SEC_VALUE für KEY; setzt GEN_ERR bei Fehler.
secret_value_ok() { # KEY
  GEN_ERR=""
  [ -n "$SEC_VALUE" ] || { GEN_ERR="Der Wert ist leer."; return 1; }
  if [ "${#SEC_VALUE}" -gt 4096 ] || [[ $SEC_VALUE == *$'\n'* ]]; then GEN_ERR="Der Wert muss eine Zeile mit höchstens 4096 Zeichen sein."; return 1; fi
  return 0
}
# Legt das Swarm-Secret für KEY an oder rotiert es. Der Wert steht in SEC_VALUE und geht per stdin an docker, nie in
# Argumente, die Env-Datei oder Ausgaben. Gibt es das Secret schon, entsteht ein neues unter versioniertem Namen (name_v2, ...); die Env-Datei
# nennt dann den neuen Namen (vorgemerkt, geschrieben wird vom Aufrufer) und der alte Name steht in <Env-Datei>.retire: update.sh entfernt ihn
# erst, wenn das Rollout geklappt hat.
secret_apply() { # KEY
  local k="$1" ref name new err rc=0 msg
  GEN_MSG=""; GEN_ERR=""
  ref="$(secret_ref "$k")"
  if [ -z "$ref" ] || [[ " $SECRET_INPUT_KEYS " != *" $k "* ]]; then
    GEN_ERR="$k lässt sich so nicht eingeben. Möglich: ${SECRET_INPUT_KEYS// /, }. Es wurde nichts angelegt."; return 2
  fi
  if [ "$ENV_EXISTS" = 0 ]; then GEN_ERR="Env-Datei $ENV_FILE fehlt; zuerst setup.sh ausführen. Es wurde nichts angelegt."; return 2; fi
  if [ -L "$ENV_FILE" ]; then GEN_ERR="Env-Datei darf kein Symlink sein. Es wurde nichts angelegt."; return 2; fi
  msg="$(env_incomplete_report "$ENV_FILE" 2>&1)" || { GEN_ERR="$msg Es wurde nichts angelegt."; return 2; }
  secret_value_ok "$k" || { GEN_ERR="$GEN_ERR Es wurde nichts angelegt."; return 2; }
  name="$(eff_value "$ref")"
  local unnamed=0 stack
  if [[ $k == S3_* ]] && [ -z "$(file_val "$ref")" ]; then
    unnamed=1; stack="$(eff_value LABHUB_STACK)"
    name="$(s3_secret_default "$stack" "$(file_val OBJECT_STORE)" "$(printf '%s' "${k#S3_}" | tr '[:upper:]' '[:lower:]')")"
  fi
  if ! validate "$ref" "$name"; then GEN_ERR="$ref ($name): $V_ERR"; return 2; fi
  command -v docker >/dev/null 2>&1 || { GEN_ERR="docker fehlt; auf einem Swarm-Manager ausführen. Es wurde nichts angelegt."; return 2; }
  secret_state "$name"
  case "$SS_STATE" in
    error) GEN_ERR="$SS_ERR Es wurde nichts angelegt."; return 2 ;;
    exists)
      [ "$k" != SECRET_KEY ] || { GEN_ERR="Secret '$name' existiert schon. Der Schlüssel wird nie ersetzt, sonst wären gespeicherte Daten unlesbar. Es wurde nichts geändert."; return 2; }
      new="$(sec_next_name "$name")" ;;
    *) new="$name" ;;
  esac
  err="$(printf '%s' "$SEC_VALUE" | docker secret create "$new" - 2>&1 >/dev/null)" || rc=$?
  SEC_VALUE=""
  if [ "$rc" != 0 ]; then GEN_ERR="docker secret create '$new' schlug fehl (${err%%$'\n'*}). Es wurde nichts geändert."; return 2; fi
  [ "$unnamed" = 0 ] || queue_set "$ref" "$new"
  if [ "$new" = "$name" ]; then
    GEN_MSG="Secret '$name' angelegt. Der Wert wird nicht angezeigt. Wirksam wird es beim nächsten Rollout (Menü \"Anwenden\" oder update.sh)."
  else
    queue_set "$ref" "$new"
    sec_retire_add "$ENV_FILE" "$name"
    GEN_MSG="Neuer Wert gespeichert als Secret '$new' (Env-Datei nennt jetzt dieses). Wirksam wird er beim nächsten Rollout (Menü \"Anwenden\" oder update.sh); das alte Secret '$name' wird danach automatisch entfernt. Es wurde nichts angezeigt."
  fi
  if [ "$k" = DB_PASSWORD ]; then GEN_MSG+=" Wichtig: das Passwort des Datenbankbenutzers in PostgreSQL selbst gehört auf denselben Wert, bevor ausgerollt wird (ALTER USER ... PASSWORD ...)."; fi
  return 0
}
# ---------------------------------------------------------------- Menü (whiptail)
UI=""; ROWS=24; COLS=80; H=22; W=76; LH=12
WT_OUT=""

ui_init() {
  if command -v whiptail >/dev/null 2>&1; then UI=whiptail
  elif command -v dialog >/dev/null 2>&1; then UI=dialog
  else
    cat >&2 <<'EOF'
whiptail (oder dialog) fehlt; das Menü ist nicht verfügbar. Installieren mit: apt install whiptail
Ohne Menü funktionieren: --list, --get KEY, --set KEY=VALUE, --unset KEY, --info KEY, --generate SETTINGS_ENCRYPTION_KEY,
--secret-file KEY=PFAD, --check, --help
EOF
    exit 1
  fi
  return 0
}
ui_size() {
  local sz
  if [ -n "${SETTINGS_ROWS:-}" ] && [ -n "${SETTINGS_COLS:-}" ]; then ROWS="$SETTINGS_ROWS"; COLS="$SETTINGS_COLS"
  elif sz="$(stty size 2>/dev/null </dev/tty)" && [ -n "$sz" ]; then ROWS="${sz% *}"; COLS="${sz#* }"
  else ROWS="${LINES:-$(tput lines 2>/dev/null || echo 24)}"; COLS="${COLUMNS:-$(tput cols 2>/dev/null || echo 80)}"; fi
  [[ $ROWS =~ ^[0-9]+$ ]] || ROWS=24; [[ $COLS =~ ^[0-9]+$ ]] || COLS=80
  H=$((ROWS - 2)); [ "$H" -gt 30 ] && H=30; [ "$H" -lt 14 ] && H=14
  W=$((COLS - 4)); [ "$W" -gt 100 ] && W=100; [ "$W" -lt 50 ] && W=50
  LH=$((H - 8)); [ "$LH" -lt 4 ] && LH=4
  return 0
}
# whiptail aufrufen; Auswahl landet in WT_OUT, Rückgabe = Exit-Code. @H, @W, @LH werden durch die aktuelle Fenstergröße ersetzt.
wt() {
  local rc=0 a bt="$BACKTITLE | ${ENV_FILE##*/}"
  local -a args=()
  ui_size
  [ "$(pending_count)" -eq 0 ] || bt+=" | $(pending_count) ungespeichert"
  for a in "$@"; do
    case "$a" in @H) a="$H" ;; @W) a="$W" ;; @LH) a="$LH" ;; *) ;; esac
    args+=("$a")
  done
  WT_OUT="$("$UI" --backtitle "$bt" --ok-button OK --cancel-button Zurück --yes-button Ja --no-button Nein "${args[@]}" 3>&1 1>&2 2>&3)" || rc=$?
  return "$rc"
}
FIT_H=20; FIT_LH=10
fit_menu() { # Einträge Textzeilen
  ui_size
  FIT_LH="$1"; [ "$FIT_LH" -le "$LH" ] || FIT_LH="$LH"
  FIT_H=$((FIT_LH + $2 + 6)); [ "$FIT_H" -le "$H" ] || FIT_H="$H"
  return 0
}
text_height() { # Zeilen eines Textes (mit Umbruch) + Rahmen
  local text="$1" lines=0 line
  ui_size
  while IFS= read -r line; do lines=$((lines + 1 + ${#line} / (W - 6))); done <<< "$text"
  echo $((lines + 6))
}
fit_menu_text() { local th; th="$(text_height "$2")"; fit_menu "$1" $((th - 5)); }
ui_msg() { # Titel Text
  local h st="" t="$1"; ui_size; h="$(text_height "$2")"
  if [ "$h" -gt "$H" ]; then h=$H; st=--scrolltext; t+=" (Tab, dann Enter schließt)"; fi
  wt --title "$t" ${st:+"$st"} --msgbox "$2" "$h" "$W" || true
  return 0
}
ui_yesno() { # Titel Text [--defaultno]
  local h; ui_size; h="$(text_height "$2")"; [ "$h" -gt "$H" ] && h=$H
  wt --title "$1" ${3:+"$3"} --yesno "$2" "$h" "$W"
}
ui_input() { # Titel Text Startwert
  local h; ui_size; h="$(text_height "$2")"; h=$((h + 2)); [ "$h" -gt "$H" ] && h=$H
  wt --title "$1" --inputbox "$2" "$h" "$W" "$3"
}
ui_textfile() { # Titel Datei
  local text h; text="$(cat "$2")"; ui_size; h="$(text_height "$text")"
  if [ "$h" -le "$H" ]; then wt --title "$1" --msgbox "$text" "$h" "$W" || true
  else wt --title "$1 (Esc schließt)" --scrolltext --textbox "$2" @H @W || true; fi
  return 0
}

case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) CRUMB_SEP=" › " ;; *) CRUMB_SEP=" > " ;; esac
crumb() { local out="Einstellungen" p; for p in "$@"; do out+="$CRUMB_SEP$p"; done; printf '%s' "$out"; }

# Pflichtangaben: Mindestsatz für eine lauffähige Installation (Domain/Passkeys, Datenbank, Image, Port). Geheimnisse erzeugt setup.sh.
REQUIRED_KEYS="PUBLIC_URL WEBAUTHN_RP_ID DB_IN_STACK DB_HOST DB_PORT DB_NAME DB_USER LABHUB_IMAGE_TAG BACKEND_PORT"
declare -a MENU_TITLES=() GROUP_KEYS=()
# Die Gruppen des Menüs sind die Gruppen der Tabellen (in der Reihenfolge ihres ersten Auftretens): neue Einstellungen erscheinen ohne Codeänderung.
build_groups() {
  local k g i found
  MENU_TITLES=("Pflichtangaben"); GROUP_KEYS=("")
  for k in $REQUIRED_KEYS; do is_known "$k" && GROUP_KEYS[0]+="${GROUP_KEYS[0]:+ }$k"; done
  for k in "${KEYS[@]}"; do
    g="${T_GROUP[$k]}"; found=-1
    for i in "${!MENU_TITLES[@]}"; do [ "${MENU_TITLES[$i]}" = "$g" ] && { found=$i; break; }; done
    if [ "$found" = -1 ]; then MENU_TITLES+=("$g"); GROUP_KEYS+=(""); found=$(( ${#MENU_TITLES[@]} - 1 )); fi
    GROUP_KEYS[found]+="${GROUP_KEYS[found]:+ }$k"
  done
  return 0
}
group_summary() { # Index -> "n Einträge, m gesetzt[, c geändert]"
  local n=0 m=0 c=0 k
  for k in ${GROUP_KEYS[$1]}; do
    n=$((n + 1)); is_set "$k" && m=$((m + 1))
    if [ -n "${PEND_SET[$k]+x}" ] || [ -n "${PEND_UNSET[$k]+x}" ]; then c=$((c + 1)); fi
  done
  if [ "$c" -gt 0 ]; then echo "$n Einträge, $m gesetzt, $c geändert"; else echo "$n Einträge, $m gesetzt"; fi
  return 0
}
state_label() {
  local k="$1"
  if [ -n "${PEND_UNSET[$k]+x}" ]; then echo RESET
  elif [ -n "${PEND_SET[$k]+x}" ]; then echo NEU
  elif in_file "$k"; then echo gesetzt
  else echo Default; fi
  return 0
}
item_desc() { # KEY Breite -> "Wert  Zustand  Wirkung" (Wert wird auf die Breite gekürzt)
  local k="$1" dw="${2:-34}" v u vb
  if [ "${T_SECRET[$k]}" = 1 ]; then printf 'Geheimnis (nicht in der Datei)'; return 0; fi
  v="$(eff_value "$k")"; u="${T_UNIT[$k]}"
  if is_secretlike "$k" && [ -n "$v" ]; then v="***"; fi
  if [ "$dw" -ge 32 ]; then vb=$((dw - 19)); elif [ "$dw" -ge 20 ]; then vb=$((dw - 9)); else vb=$dw; fi
  [ "$vb" -ge 6 ] || vb=6; [ "$vb" -le 26 ] || vb=26
  if [ -z "$v" ]; then v="(leer)"; elif [ -n "$u" ] && [ $((${#v} + ${#u} + 1)) -le "$vb" ]; then v="$v $u"; fi
  if [ "${#v}" -gt "$vb" ]; then v="${v:0:$((vb - 1))}~"; fi
  if [ "$dw" -ge 32 ]; then printf '%-*s %-8s %s' "$vb" "$v" "$(state_label "$k")" "$(apply_label "$k")"
  elif [ "$dw" -ge 20 ]; then printf '%-*s %s' "$vb" "$v" "$(state_label "$k")"
  else printf '%s' "$v"; fi
  return 0
}
info_text() { # KEY -> Erklärung (lang, falls vorhanden) plus Typ, Default, aktueller Wert
  local k="$1" h="${T_HELP[$1]:-}"
  [ -n "$h" ] || h="${T_SUM[$k]}"
  printf '%s\n\nTyp:      %s\nDefault:  %s\nAktuell:  %s (%s)\nWirkung:  %s' \
    "$h" "$(describe_type "$k")" "$(show_val "$k" "$(default_of "$k")")" "$(show_val "$k" "$(eff_value "$k")")" "$(state_label "$k")" "$(effect_text "$k")"
}
PARENT_CRUMB=""
reset_key() {
  local k="$1"
  if ! in_file "$k" && [ -z "${PEND_SET[$k]+x}" ]; then
    ui_msg "$k" "Nicht gesetzt: es gilt bereits der Default ($(default_of "$k"))."
    return 0
  fi
  queue_unset "$k"
  if [ -n "${PEND_SET[$k]+x}" ]; then unset 'PEND_SET[$k]'; fi
  return 0
}
edit_key() { # KEY
  local k="$1" base="${T_TYPE[$1]%%:*}" init prompt tok n lo hi ct i choice def
  local -a opts=() ch
  ct="$(crumb ${PARENT_CRUMB:+"$PARENT_CRUMB"} "$k")"
  if [ "${T_SECRET[$k]}" = 1 ]; then ui_msg "$ct" "$(secret_hint "$k")"; return 0; fi
  if [[ ${T_TYPE[$k]} == text:managed* ]]; then ui_msg "$ct" "$(info_text "$k")"; return 0; fi
  init="$(eff_value "$k")"; lo="${T_MIN[$k]}"; hi="${T_MAX[$k]}"; def="$(default_of "$k")"
  case "$base" in
    bool) opts=(true "an" false "aus") ;;
    choice) IFS='|' read -ra ch <<< "${T_CHOICES[$k]}"; for tok in "${ch[@]}"; do opts+=("$tok" ""); done ;;
    int) if [[ $lo =~ ^[0-9]+$ && $hi =~ ^[0-9]+$ ]] && [ $((hi - lo)) -le 5 ]; then for ((i = lo; i <= hi; i++)); do opts+=("$i" ""); done; fi ;;
  esac
  if [ "${#opts[@]}" -gt 0 ]; then
    n=$(( ${#opts[@]} / 2 ))
    if in_file "$k" || [ -n "${PEND_SET[$k]+x}" ]; then opts+=("-" "Auf Default zurücksetzen (${def:-leer})"); n=$((n + 1)); fi
    for ((i = 0; i < ${#opts[@]}; i += 2)); do [ "${opts[i]}" = "$init" ] && opts[i + 1]="${opts[i + 1]:+${opts[i + 1]}  }<- aktuell"; done
    prompt="$(info_text "$k")"
    fit_menu_text "$n" "$prompt"
    if wt --title "$ct" --default-item "$init" --menu "$prompt" "$FIT_H" @W "$FIT_LH" "${opts[@]}"; then
      choice="$WT_OUT"
      if [ "$choice" = "$init" ] && ! { [ -z "$init" ] && ! in_file "$k" && [ -z "${PEND_SET[$k]+x}" ]; }; then :
      elif [ "$choice" = - ]; then reset_key "$k"
      else queue_set "$k" "$choice"; fi
    fi
    return 0
  fi
  prompt="$(info_text "$k")"$'\n\n'"Neuer Wert (leer lassen = Default${def:+ $def}"
  if [ -z "$def" ] || [[ ${T_TYPE[$k]} == *\? ]]; then prompt+="; \"\" setzt den Wert explizit auf leer"; fi
  prompt+="):"
  while :; do
    ui_input "$ct" "$prompt" "$init" || return 0
    tok="${WT_OUT#"${WT_OUT%%[![:space:]]*}"}"; tok="${tok%"${tok##*[![:space:]]}"}"
    if [ -z "$tok" ]; then
      if in_file "$k" || [ -n "${PEND_SET[$k]+x}" ]; then
        if ui_yesno "$ct" "Leer: $k auf den Default zurücksetzen (${def:-leer})?
Die Zeile in der Datei wird beim Speichern auskommentiert."; then reset_key "$k"; return 0; fi
        init="$(eff_value "$k")"; continue
      fi
      ui_msg "$ct" "Nicht gesetzt: es gilt bereits der Default (${def:-leer})."; return 0
    fi
    if [ "$tok" = '""' ]; then tok=""; fi
    if validate "$k" "$tok"; then
      if [ "$tok" != "$(eff_value "$k")" ] || in_file "$k" || [ -n "${PEND_SET[$k]+x}" ] || [ -z "$tok" ]; then queue_set "$k" "$tok"; fi
      return 0
    fi
    init="$WT_OUT"
    ui_msg "Ungültiger Wert" "$k: $V_ERR

Erlaubt: $(describe_type "$k")
Die Eingabe bleibt im Feld stehen und kann korrigiert werden."
  done
}

declare -A GSEL=()
longest_key() { local k m=0; for k in "$@"; do [ "${#k}" -le "$m" ] || m=${#k}; done; echo "$m"; }
group_menu() { # Index
  local idx="$1" k kw dw intro title
  local -a items keys
  title="${MENU_TITLES[$idx]}"
  read -ra keys <<< "${GROUP_KEYS[$idx]}"
  [ "${#keys[@]}" -gt 0 ] || return 0
  kw="$(longest_key "${keys[@]}")"
  PARENT_CRUMB="$title"
  while :; do
    ui_size; dw=$((W - kw - 9))
    items=()
    for k in "${keys[@]}"; do items+=("$k" "$(item_desc "$k" "$dw")"); done
    intro="Enter: bearbeiten, Esc: zurück. Spalten: Wert | Zustand | Wirkung"
    if [ "$idx" -eq 0 ]; then intro="Mindestangaben für eine lauffähige Installation (Passwörter und Schlüssel fragt setup.sh). $intro"; fi
    fit_menu "${#keys[@]}" 1
    if wt --title "$(crumb "$title")" ${GSEL[$idx]:+--default-item "${GSEL[$idx]}"} --menu "$intro" "$FIT_H" @W "$FIT_LH" "${items[@]}"; then
      GSEL[$idx]="$WT_OUT"; edit_key "$WT_OUT"
    else return 0; fi
  done
}
search_menu() {
  local term="" k hay lt sel="" kw dw
  local -a items keys
  while :; do
    ui_input "$(crumb Suche)" "Suchbegriff (Name, Beschreibung, Gruppe oder Zustand wie gesetzt/neu):" "$term" || return 0
    term="${WT_OUT,,}"; term="${term#"${term%%[![:space:]]*}"}"; term="${term%"${term##*[![:space:]]}"}"
    [ -n "$term" ] || { ui_msg "$(crumb Suche)" "Bitte einen Suchbegriff eingeben."; continue; }
    sel=""
    while :; do
      items=(); keys=()
      for k in "${KEYS[@]}"; do
        hay="${k,,} ${T_SUM[$k],,} ${T_GROUP[$k],,} $(state_label "$k" | tr '[:upper:]' '[:lower:]')"
        if [[ $hay == *"$term"* ]]; then keys+=("$k"); fi
      done
      if [ "${#keys[@]}" -eq 0 ]; then ui_msg "$(crumb Suche)" "Keine Treffer für '$term'."; break; fi
      kw="$(longest_key "${keys[@]}")"; ui_size; dw=$((W - kw - 9))
      for k in "${keys[@]}"; do items+=("$k" "$(item_desc "$k" "$dw")"); done
      lt=${#keys[@]}
      fit_menu "$lt" 1
      PARENT_CRUMB="Suche"
      if wt --title "$(crumb Suche "'$term'")" ${sel:+--default-item "$sel"} --menu "$lt Treffer. Enter: bearbeiten, Esc: neue Suche" "$FIT_H" @W "$FIT_LH" "${items[@]}"; then
        sel="$WT_OUT"; edit_key "$sel"
      else break; fi
    done
  done
}
show_notes() {
  ui_msg "$(crumb Hinweise)" "Wirkung der Einstellungen
Alle Werte stehen nur in dieser Datei und wirken nach einem Rollout (Anwenden).

Speichern und Anwenden
- Änderungen sammelt das Menü im Speicher. Beim Speichern erscheint eine Übersicht mit Prüfung; vorher entsteht eine Sicherung <Datei>.bak.JJJJMMTT-HHMMSS.
- Zurücksetzen kommentiert die Zeile aus (# KEY=alt): reversibel, danach gilt der Default.
- Geheimnisse erscheinen hier nie und werden nie geschrieben (Swarm-Secrets).
- Ausgerollt wird nur mit \"Anwenden\" und Bestätigung (ruft update.sh mit dem aktuellen Image-Tag)."
  return 0
}

build_review() { # Datei
  local f="$1" k old new line m lbl before after
  {
    echo "ÄNDERUNGEN"
    for k in $(printf '%s\n' ${PEND_SET[@]+"${!PEND_SET[@]}"} ${PEND_UNSET[@]+"${!PEND_UNSET[@]}"} | sort -u); do
      [ -n "$k" ] || continue
      if in_file "$k"; then old="$(show_val "$k" "${ENV_VAL[$k]}")"; else old="(Default: $(show_val "$k" "$(default_of "$k")"))"; fi
      if [ -n "${PEND_SET[$k]+x}" ]; then new="$(show_val "$k" "${PEND_SET[$k]}")"; else new="(Default: $(show_val "$k" "$(default_of "$k")"), Zeile wird auskommentiert)"; fi
      lbl="$(apply_label "$k")"
      echo "  $k: $old  ->  $new   [$lbl]"
    done
    echo
    echo "WIRKUNG: erst nach \"Jetzt anwenden\" (Menü Anwenden: update.sh, Migration, dann Rolling Update)."
    echo
    echo "DIFF der Datei $ENV_FILE (ohne Kontext)"
    before="$(mktemp)"; after="$(mktemp)"; TMPFILES+=("$before" "$after")
    if [ "${#ENV_LINES[@]}" -gt 0 ]; then printf '%s\n' "${ENV_LINES[@]}" > "$before"; fi
    build_new_lines
    if [ "${#NEW_LINES[@]}" -gt 0 ]; then printf '%s\n' "${NEW_LINES[@]}" > "$after"; fi
    diff -U0 "$before" "$after" | tail -n +3 | while IFS= read -r line; do
      case "$line" in
        '@@'*) ;;
        [+-]*) printf '%s%s\n' "${line:0:1}" "$(redact_line "${line:1}")" ;;
      esac
    done || true
    rm -f "$before" "$after"
    check_all
    if [ "${#CHK_ERR[@]}" -gt 0 ] || [ "${#CHK_WARN[@]}" -gt 0 ] || [ "${#CHK_NOTE[@]}" -gt 0 ]; then
      echo; echo "PRÜFUNG"
      for m in ${CHK_ERR[@]+"${CHK_ERR[@]}"}; do echo "  FEHLER   $m"; done
      for m in ${CHK_WARN[@]+"${CHK_WARN[@]}"}; do echo "  WARNUNG  $m"; done
      for m in ${CHK_NOTE[@]+"${CHK_NOTE[@]}"}; do echo "  HINWEIS  $m"; done
    fi
  } > "$f"
  return 0
}
save_flow() { # Rückgabe 0 = gespeichert
  local f
  if [ "$(pending_count)" -eq 0 ]; then ui_msg "Speichern" "Keine Änderungen."; return 1; fi
  if [ "$ENV_EXISTS" = 0 ]; then ui_msg "Speichern" "Die Datei $ENV_FILE existiert nicht. Zuerst setup.sh ausführen."; return 1; fi
  f="$(mktemp)"; TMPFILES+=("$f")
  build_review "$f"
  ui_textfile "$(crumb "Änderungen prüfen")" "$f"
  if [ "${#CHK_ERR[@]}" -gt 0 ]; then
    ui_yesno "Fehler in der Prüfung" "Die Prüfung meldet ${#CHK_ERR[@]} Fehler (siehe Übersicht); das Ausrollen würde scheitern. Trotzdem speichern?" --defaultno || return 1
  elif ! ui_yesno "Speichern" "Änderungen in $ENV_FILE speichern?
Vorher wird eine Sicherung angelegt."; then
    return 1
  fi
  write_env
  ui_msg "$(crumb Gespeichert)" "${BACKUP_PATH:+Sicherung: $BACKUP_PATH
}Datei: $ENV_FILE

Die Dienste laufen noch mit den alten Werten. Wirksam wird die Änderung erst nach 'Anwenden' (oder update.sh)."
  return 0
}
# Menü "Geheimnis": Wert verdeckt eingeben (zweimal); das Skript legt das Swarm-Secret selbst an.
secret_flow() {
  local k ref a b ctitle rc=0
  local -a items=()
  ctitle="$(crumb Geheimnis)"
  if [ "$ENV_EXISTS" = 0 ]; then ui_msg "$ctitle" "Die Datei $ENV_FILE existiert nicht. Zuerst setup.sh ausführen."; return 0; fi
  if [ "$(pending_count)" -gt 0 ]; then ui_msg "$ctitle" "Es gibt ungespeicherte Änderungen. Erst speichern oder verwerfen (der Name des neuen Secrets wird sofort in die Datei geschrieben)."; return 0; fi
  for k in $SECRET_INPUT_KEYS; do ref="$(secret_ref "$k")"; items+=("$k" "Secret: $(eff_value "$ref")"); done
  wt --title "$ctitle" --menu "Welches Geheimnis eingeben oder ändern? Die Eingabe wird nie angezeigt." @H @W 10 "${items[@]}" || return 0
  k="$WT_OUT"; SEC_VALUE=""
  wt --title "$ctitle" --passwordbox "$k eingeben (wird nicht angezeigt):" 10 @W || return 0
  a="$WT_OUT"
  wt --title "$ctitle" --passwordbox "$k noch einmal eingeben:" 10 @W || return 0
  b="$WT_OUT"
  if [ "$a" != "$b" ]; then a=""; b=""; ui_msg "$ctitle" "Die beiden Eingaben stimmen nicht überein. Es wurde nichts geändert."; return 0; fi
  SEC_VALUE="$a"; a=""; b=""
  secret_apply "$k" || rc=$?
  SEC_VALUE=""
  if [ "$rc" = 0 ]; then
    write_env
    ui_msg "$ctitle" "$GEN_MSG${BACKUP_PATH:+
Sicherung: $BACKUP_PATH}"
  else
    ui_msg "$ctitle" "$GEN_ERR"
  fi
  return 0
}
apply_now() {
  local choice tag msg
  if [ "$(pending_count)" -gt 0 ]; then
    ui_yesno "Anwenden" "Es gibt ungespeicherte Änderungen. Zuerst speichern?" || return 0
    save_flow || return 0
  fi
  if [ ! -f "$ENV_FILE" ]; then ui_msg "Anwenden" "Es gibt noch keine Env-Datei; zuerst setup.sh ausführen."; return 0; fi
  if ! msg="$(env_incomplete_report "$ENV_FILE" 2>&1)"; then ui_msg "Anwenden" "$msg"; return 0; fi
  check_all
  if [ "${#CHK_ERR[@]}" -gt 0 ]; then
    ui_msg "Anwenden" "Die Prüfung meldet Fehler; zuerst beheben (Menü oder --check):
$(printf '%s\n' "${CHK_ERR[@]}")"
    return 0
  fi
  [ -x "$UPDATE_SCRIPT" ] || { ui_msg "Anwenden" "$UPDATE_SCRIPT nicht gefunden oder nicht ausführbar."; return 0; }
  # update.sh ohne --tag fragt die Registry nach dem neuesten Image. Hier soll nur die Konfiguration ausgerollt werden: der Tag bleibt.
  tag="$(file_val LABHUB_IMAGE_TAG)"; tag="${tag:-$STACK_DEFAULT_TAG}"
  wt --title "$(crumb Anwenden)" --cancel-button Zurück --menu "Nichts wird ohne Bestätigung ausgerollt. Image-Tag bleibt: $tag" @H @W 3 \
    A "Einstellungen ausrollen (update.sh --tag $tag --force)" \
    D "Trockenlauf anzeigen (update.sh --dry-run, ändert nichts)" || return 0
  choice="$WT_OUT"
  case "$choice" in
    A)
      ui_yesno "Ausrollen bestätigen" "update.sh führt aus: Migration der Datenbank, danach Rolling Update mit den Werten aus $ENV_FILE (Image-Tag bleibt $tag). Ist die Datenbank gesichert (deploy/backup.sh)? Jetzt ausrollen?" --defaultno || return 0
      clear 2>/dev/null || true
      "$UPDATE_SCRIPT" --env-file "$ENV_FILE" --tag "$tag" --force --yes || echo "update.sh endete mit einem Fehler."
      read -r -p "Enter zum Zurückkehren ... " _ || true
      env_load ;;
    D)
      clear 2>/dev/null || true
      "$UPDATE_SCRIPT" --env-file "$ENV_FILE" --tag "$tag" --force --dry-run || echo "update.sh --dry-run endete mit einem Fehler."
      read -r -p "Enter zum Zurückkehren ... " _ || true ;;
  esac
  return 0
}
leave_menu() { # Rückgabe 0 = beenden
  local choice
  if [ "$(pending_count)" -eq 0 ]; then return 0; fi
  if wt --title "$(crumb Beenden)" --cancel-button "Zurück zum Menü" --menu "$(pending_count) Änderung(en) sind nicht gespeichert." @H @W 3 \
      S "Speichern und beenden" V "Verwerfen und beenden" Z "Zurück zum Menü"; then choice="$WT_OUT"; else return 1; fi
  case "$choice" in
    S) save_flow && return 0 || return 1 ;;
    V) return 0 ;;
    *) return 1 ;;
  esac
}
main_menu() {
  local sel="" i t d dw
  local -a items
  ui_size
  if [ "$ENV_EXISTS" = 0 ]; then ui_msg "Hinweis" "Die Datei $ENV_FILE existiert noch nicht. Sie können Werte ansehen; Speichern und Anwenden gehen erst nach setup.sh."; fi
  while :; do
    ui_size; dw=$((W - 36 - 9))
    items=()
    for i in "${!MENU_TITLES[@]}"; do
      [ -n "${GROUP_KEYS[$i]}" ] || continue
      d="($(group_summary "$i"))"
      if [ "${#d}" -gt "$dw" ]; then d="${d/ Einträge/}"; d="${d/ gesetzt/ ges.}"; fi
      items+=("${MENU_TITLES[$i]}" "${d:0:dw}")
    done
    d="Prüfen, speichern ($(pending_count) offen)"
    items+=("Suchen" "Filtern nach Text" "Hinweise" "Wirkung, Speichern, Anwenden" "Geheimnis" "Geheimnis eingeben oder ändern" \
            "Speichern" "${d:0:dw}" "Anwenden" "Ausrollen (mit Bestätigung)")
    t="Gruppe wählen (Enter), Esc beendet."
    if [ "$ROWS" -lt 24 ] || [ "$COLS" -lt 80 ]; then t+=$'\n'"Terminal ${COLS}x${ROWS}: empfohlen 80x24 oder größer."; fi
    fit_menu $(( ${#items[@]} / 2 )) "$(grep -c '' <<< "$t")"
    if wt --title "$(crumb)" --cancel-button Beenden ${sel:+--default-item "$sel"} --menu "$t" "$FIT_H" @W "$FIT_LH" "${items[@]}"; then
      sel="$WT_OUT"
      case "$sel" in
        Suchen) search_menu ;;
        Hinweise) show_notes ;;
        Geheimnis) secret_flow ;;
        Speichern) save_flow || true ;;
        Anwenden) apply_now ;;
        *) for i in "${!MENU_TITLES[@]}"; do if [ "${MENU_TITLES[$i]}" = "$sel" ]; then group_menu "$i"; break; fi; done ;;
      esac
    else
      if leave_menu; then return 0; fi
    fi
  done
}

# ---------------------------------------------------------------- Kommandozeile
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }

cli_list() {
  local k v src extra
  printf '%-38s %-26s %-18s %s\n' VARIABLE WERT DEFAULT QUELLE
  for k in "${KEYS[@]}"; do
    if [ "${T_SECRET[$k]}" = 1 ]; then
      printf '%-38s %-26s %-18s %s\n' "$k" "(Geheimnis)" "-" "Swarm-Secret"
      continue
    fi
    v="$(eff_value "$k")"
    if in_file "$k"; then src="Datei"; else src="Default"; fi
    printf '%-38s %-26s %-18s %s\n' "$k" "${v:-(leer)}" "$(default_of "$k")" "$src"
  done
  for k in $(printf '%s\n' ${ENV_VAL[@]+"${!ENV_VAL[@]}"} | sort); do
    [ -n "$k" ] || continue
    if is_known "$k"; then continue; fi
    if is_secretlike "$k"; then extra="***"; else extra="${ENV_VAL[$k]:-(leer)}"; fi
    printf '%-38s %-26s %-18s %s\n' "$k" "$extra" "-" "Datei (unbekannt)"
  done
  return 0
}
cli_secret() { # KEY; Wert von stdin (Terminal: verdeckt mit Wiederholung)
  local k="$1" a b rc=0
  if [ -t 0 ]; then
    printf '%s (Eingabe wird nicht angezeigt): ' "$(sec_prompt_label "$k")" >&2; IFS= read -rs a || a=""; echo >&2
    printf 'Wiederholung: ' >&2; IFS= read -rs b || b=""; echo >&2
    [ "$a" = "$b" ] || { echo "Die Eingaben stimmen nicht überein. Es wurde nichts angelegt." >&2; return 2; }
    SEC_VALUE="$a"; a=""; b=""
  else
    IFS= read -r SEC_VALUE || true
    SEC_VALUE="${SEC_VALUE%$'\r'}"
  fi
  secret_apply "$k" || rc=$?
  SEC_VALUE=""
  if [ "$rc" != 0 ]; then echo "$GEN_ERR" >&2; return "$rc"; fi
  echo "$GEN_MSG"
  return 0
}
cli_info() {
  local k="$1"
  if ! is_known "$k"; then echo "Unbekannte Variable: $k" >&2; return 2; fi
  printf '%s\n' "$k"; info_text "$k"; echo
  return 0
}
cli_get() {
  local k="$1"
  if is_secretlike "$k"; then echo "$k ist ein Geheimnis und wird nie ausgegeben." >&2; return 2; fi
  if ! is_known "$k"; then
    if [ -n "${ENV_VAL[$k]+x}" ]; then printf '%s\n' "${ENV_VAL[$k]}"; return 0; fi
    echo "Unbekannte Variable: $k" >&2; return 2
  fi
  eff_value "$k"; echo
  return 0
}
cli_set() { # KEY=VALUE
  local pair="$1" k v
  if ! [[ $pair == ?*=* ]]; then echo "Format: --set KEY=VALUE" >&2; return 64; fi
  k="${pair%%=*}"; v="${pair#*=}"
  v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  if is_secretlike "$k"; then
    echo "$k ist ein Geheimnis und wird nie in die Datei geschrieben." >&2; secret_hint "$k" >&2; echo >&2; return 2
  fi
  if ! is_known "$k"; then echo "Unbekannte Variable: $k (siehe --list)" >&2; return 2; fi
  if [[ ${T_TYPE[$k]} == text:managed* ]]; then echo "$k pflegen update.sh (--pg-major) und move-db.sh; von Hand geändert fände die Datenbank ihre Daten nicht." >&2; return 2; fi
  if ! validate "$k" "$v"; then echo "Ungültiger Wert für $k: $V_ERR" >&2; return 3; fi
  queue_set "$k" "$v"
  echo "$k gesetzt auf: $(show_val "$k" "$v")"
  return 0
}
cli_unset() {
  local k="$1"
  if ! is_known "$k" && [ -z "${ENV_COUNT[$k]+x}" ]; then echo "Unbekannte Variable: $k" >&2; return 2; fi
  if ! in_file "$k"; then echo "$k ist nicht gesetzt (Default)."; return 0; fi
  if [[ ${T_TYPE[$k]:-} == text:managed* ]]; then echo "$k pflegen update.sh (--pg-major) und move-db.sh; die Zeile bleibt." >&2; return 2; fi
  queue_unset "$k"
  if is_secretlike "$k"; then echo "$k wird aus der Datei gelöscht (Zeile wird entfernt, nicht auskommentiert)."
  else echo "$k wird auf den Default zurückgesetzt (Zeile auskommentiert)."; fi
  return 0
}

main() {
  local -a actions=()
  local want_menu=1 rc=0 act before="" after="" line mutate=0 new_err=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --env) need_value "$@"; ENV_FILE="$2"; shift 2 ;;
      --list) actions+=("list"); want_menu=0; shift ;;
      --get) need_value "$@"; actions+=("get:$2"); want_menu=0; shift 2 ;;
      --set) need_value "$@"; actions+=("set:$2"); want_menu=0; shift 2 ;;
      --unset) need_value "$@"; actions+=("unset:$2"); want_menu=0; shift 2 ;;
      --info) need_value "$@"; actions+=("info:$2"); want_menu=0; shift 2 ;;
      --secret) need_value "$@"; actions+=("secret:$2"); want_menu=0; shift 2 ;;
      --check) actions+=("check"); want_menu=0; shift ;;
      -h|--help) usage; exit 0 ;;
      *) echo "Unbekannte Option: $1 (siehe --help)" >&2; exit 64 ;;
    esac
  done
  [ -n "$ENV_FILE" ] || { ENV_FILE="$(env_default_file "$REPO_ROOT")"; env_default_note "$REPO_ROOT" "$ENV_FILE"; }
  [[ $ENV_FILE == /* ]] || ENV_FILE="$PWD/$ENV_FILE"
  [ -d "$(dirname "$ENV_FILE")" ] || die "Verzeichnis der Env-Datei fehlt: $(dirname "$ENV_FILE")"
  load_tables
  env_load
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ "$want_menu" = 1 ]; then
    ui_init
    build_groups
    main_menu
    return 0
  fi

  for act in "${actions[@]}"; do case "$act" in set:*|unset:*|secret:*) mutate=1 ;; esac; done
  if [ "$mutate" = 1 ]; then check_all; before="$(print_check || true)"; fi
  for act in "${actions[@]}"; do
    case "$act" in
      list) cli_list ;;
      get:*) cli_get "${act#get:}" || rc=$? ;;
      secret:*) cli_secret "${act#secret:}" || { rc=$?; break; } ;;
      info:*) cli_info "${act#info:}" || rc=$? ;;
      set:*) cli_set "${act#set:}" || { rc=$?; break; } ;;
      unset:*) cli_unset "${act#unset:}" || { rc=$?; break; } ;;
      check) check_all; print_check || rc=1 ;;
    esac
  done
  if [ "$rc" != 0 ]; then PEND_SET=(); PEND_UNSET=(); return "$rc"; fi
  if [ "$(pending_count)" -gt 0 ]; then
    if [ "$ENV_EXISTS" = 0 ]; then echo "Env-Datei $ENV_FILE fehlt; zuerst setup.sh ausführen. Es wurde nichts geschrieben." >&2; return 2; fi
    check_all; after="$(print_check || true)"
    # Neue Fehler (gegenüber dem Zustand vorher) verhindern das Speichern: das Ausrollen würde scheitern.
    while IFS= read -r line; do
      case "$line" in FEHLER*) [[ $before == *"$line"* ]] || new_err+="$line"$'\n' ;; esac
    done <<< "$after"
    if [ -n "$new_err" ]; then
      printf '%s' "$new_err" >&2
      echo "Nicht gespeichert: die Änderung würde einen Fehler erzeugen. Zusammengehörige Werte in einem Aufruf setzen (mehrere --set)." >&2
      return 3
    fi
    write_env
    if [ -n "$BACKUP_PATH" ]; then
      echo "Sicherung: $BACKUP_PATH"
      echo "Gespeichert: $ENV_FILE. Die Änderung ist nicht ausgerollt; sie wirkt erst nach dem nächsten Rollout (Menü \"Anwenden\" oder update.sh)."
    else
      echo "Unverändert: $ENV_FILE"
    fi
    while IFS= read -r line; do
      case "$line" in Ergebnis:*|'') continue ;; esac
      [[ $before == *"$line"* ]] || echo "$line"
    done <<< "$after"
  fi
  return 0
}

# Beim Einbinden per `source` (Tests) wird nicht gestartet.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
