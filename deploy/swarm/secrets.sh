#!/usr/bin/env bash
# Gemeinsame Helfer für Geheimnisse und die Vollständigkeitsprüfung (setup.sh, settings.sh, update.sh). Mit `.` einbinden.
# Vorlage für alle Projekte mit Deploy-Branch (Karte 7F49288E): Geheimnisse werden direkt eingegeben (verdeckt oder per stdin),
# das Skript legt das Swarm-Secret selbst an; eine Änderung legt ein neues Secret mit versioniertem Namen an (name_v2, name_v3 ...),
# das alte wird erst nach erfolgreichem Rollout entfernt (sec_retire_run). Werte stehen nie in Argumenten, Dateien oder Ausgaben.
# Abweichung von Todolino: nur die geprüften Pflichtwerte und Secret-Namen (DB-Passwort, Schlüssel, Einrichtungs-Token).

# Die Env-Datei liegt als .env in der Wurzel (Karte 71E3020A). Eine Version lang gelten noch die alten Orte: eine
# vorhandene deploy/swarm/stack.env immer (nie still auf eine daneben liegende .env wechseln), eine deploy/.env, solange die
# .env keine Installation beschreibt. Keine Installation: nur Entwicklungswerte oder die unveränderte Vorlage.
env_is_install() { [ -f "$1" ] && grep -q '^LABHUB_' "$1" && ! cmp -s "$1" "$(dirname "$1")/.env.example"; }
env_is_old_layout() { [ -f "$1" ] && grep -Eq '^LABHUB_(MODE|IMAGE)=' "$1"; }   # Compose oder die früheren Skripte
env_default_file() { # WURZEL -> Env-Datei des Swarm-Stacks
  if [ -f "$1/deploy/swarm/stack.env" ]; then printf '%s' "$1/deploy/swarm/stack.env"; else printf '%s' "$1/.env"; fi
}
env_compose_file() { # WURZEL -> Env-Datei für Compose und die früheren Befehle
  if [ -f "$1/deploy/.env" ] && ! env_is_install "$1/.env"; then printf '%s' "$1/deploy/.env"; else printf '%s' "$1/.env"; fi
}
env_default_note() { # WURZEL DATEI -> Hinweis auf stderr, wenn DATEI an einem alten Ort liegt
  case "$2" in "$1/deploy/swarm/stack.env"|"$1/deploy/.env") ;; *) return 0 ;; esac
  [ -f "$2" ] || return 0
  if [ -f "$1/.env" ]; then   # nie zum Überschreiben raten
    printf '%s\n' "Hinweis: Gelesen wird die alte Env-Datei $2, nur noch in dieser Version. $1/.env gibt es auch: beide vergleichen, die .env sichern und erst dann die alte dorthin umziehen." >&2
    return 0
  fi
  printf '%s\n' "Hinweis: Alte Env-Datei $2 wird gelesen, nur noch in dieser Version. Bitte umziehen: mv $2 $1/.env (Vorlage: $1/.env.example)." >&2
}

_sec_say() { if declare -F say >/dev/null 2>&1; then say "$*"; else printf '%s\n' "$*"; fi; }

# Nächster freier versionierter Name: labhub_db_password -> labhub_db_password_v2 -> labhub_db_password_v3.
sec_next_name() {
  local n="$1" base ver
  if [[ $n =~ ^(.*)_v([0-9]+)$ ]]; then base="${BASH_REMATCH[1]}"; ver=$((BASH_REMATCH[2] + 1)); else base="$n"; ver=2; fi
  while docker secret inspect "${base}_v${ver}" >/dev/null 2>&1; do ver=$((ver + 1)); done
  printf '%s_v%s' "$base" "$ver"
}

# Zufallswerte für Schlüssel, nach denen niemand gefragt wird.
sec_random_hex() { openssl rand -hex 32; }
sec_random_b64() { openssl rand -base64 32 | tr -d '\n'; }

# storage_check CMD...: asks the running image whether its object store works (`App storage-check`). CMD ends in the image's entrypoint.
# 1 only if the image says so (the cause is printed); an image without the command or an unreachable container is a note, not a failure.
storage_check() {
  local out rc=0
  out="$("$@" storage-check 2>&1 </dev/null)" || rc=$?
  case "$out" in
    *"storage-check: OBJECT_STORE"*) return 0 ;;
    *"storage-check: "*) printf '%s\n' "$out" | grep 'storage-check: '; [ "$rc" = 0 ] ;;
    *) echo "Hinweis: Der Speicher ließ sich nicht prüfen (älteres Image oder Dienst nicht erreichbar)."; return 0 ;;
  esac
}

# S3 settings (OBJECT_STORE=s3): the same rules as the backend (S3Config) for both setup scripts and both settings scripts.
s3_valid_endpoint() { [[ "$1" =~ ^https?://([A-Za-z0-9._-]+|\[[0-9A-Fa-f:]+\])(:[0-9]{1,5})?/?$ ]]; }
s3_valid_bucket() { [[ "$1" =~ ^[A-Za-z0-9.-]+$ ]]; }
s3_valid_region() { [[ "$1" =~ ^[A-Za-z0-9_-]*$ ]]; }
# shellcheck disable=SC2034 # read by the scripts that source this file
S3_ENDPOINT_HINT="Adresse wie https://s3.example.org oder http://nas:9000 (ohne Pfad)"
# shellcheck disable=SC2034
S3_BUCKET_HINT="Bucket-Name: Buchstaben, Ziffern, . -"
# Secret name for a key whose *_SECRET line is missing: <stack>_s3_…; a stack already on S3 whose keys were created by hand
# under the default of stack.s3.yaml (labhub_s3_…) keeps that name.
s3_secret_default() { # STACK OBJECT_STORE_IN_FILE access_key|secret_key
  if [ "$2" = s3 ] && ! docker secret inspect "${1}_s3_$3" >/dev/null 2>&1 && docker secret inspect "labhub_s3_$3" >/dev/null 2>&1; then
    printf 'labhub_s3_%s' "$3"
  else printf '%s_s3_%s' "$1" "$3"; fi
}
# What a person is asked for; other names stay as they are.
sec_prompt_label() {
  case "$1" in S3_ACCESS_KEY) printf 'S3-Zugangsschlüssel (%s)' "$1" ;; S3_SECRET_KEY) printf 'S3-Geheimschlüssel (%s)' "$1" ;; *) printf '%s' "$1" ;; esac
}
# Hidden input, typed twice -> SECRET_VALUE. With a second argument "keep", an empty first entry means "leave unchanged".
# shellcheck disable=SC2034 # SECRET_VALUE is the result
sec_read_hidden() { # LABEL [keep]
  local a b
  SECRET_VALUE=""
  while :; do
    printf '%s (Eingabe wird nicht angezeigt%s): ' "$1" "${2:+, leer = unverändert}"; IFS= read -rs a || return 1; echo
    if [ -z "$a" ]; then [ -n "${2:-}" ] && return 0; echo "  darf nicht leer sein" >&2; continue; fi
    printf '%s (Wiederholung): ' "$1"; IFS= read -rs b || return 1; echo
    [ "$a" = "$b" ] && { SECRET_VALUE="$a"; return 0; }
    echo "  Eingaben stimmen nicht überein" >&2
  done
}

# Liste der Secrets, die nach einem erfolgreichen Rollout entfernt werden (nur Namen, nie Werte), neben der Env-Datei.
sec_retire_add() { # ENV_FILE NAME
  local list="$1.retire"
  if [ -f "$list" ] && grep -qxF -- "$2" "$list"; then return 0; fi
  ( umask 077; printf '%s\n' "$2" >> "$list" )
}
# True, solange ein laufender Task eines Dienstes des Stacks das Secret noch eingebunden hat (alte Replikate während des
# Rolling Updates, Rollback-Ziel): dann darf es nicht entfernt werden.
sec_in_use_by_tasks() { # STACK NAME
  local svc t
  for svc in $(docker service ls --filter "name=${1}_" --format '{{.Name}}' 2>/dev/null); do
    for t in $(docker service ps "$svc" --filter desired-state=running -q 2>/dev/null); do
      if docker inspect --format '{{range .Spec.ContainerSpec.Secrets}}{{.SecretName}} {{end}}' "$t" 2>/dev/null | grep -qw -- "$2"; then return 0; fi
    done
  done
  return 1
}
# Entfernt die vorgemerkten Secrets, die keine Variable der Env-Datei mehr nennt und die kein laufender Task mehr trägt (mit STACK:
# wartet bis SEC_RETIRE_WAIT Sekunden, Standard 180, auf das Ende des Rolling Updates). Ein Secret, das noch benutzt wird, bleibt
# vorgemerkt; ein Fehler ist kein Abbruch.
sec_retire_run() { # ENV_FILE [STACK]
  local env="$1" stack="${2:-}" list="$1.retire" name keep="" kept=0 waited limit="${SEC_RETIRE_WAIT:-180}"
  [ -s "$list" ] || return 0
  while IFS= read -r name || [ -n "$name" ]; do
    [ -n "$name" ] || continue
    if grep -qE "^[A-Z0-9_]*_SECRET=[\"']?${name}[\"']?\$" "$env" 2>/dev/null; then
      continue # wird noch genutzt (z. B. nach einem zurückgespielten Update): nicht entfernen, nicht mehr vormerken
    fi
    if ! docker secret inspect "$name" >/dev/null 2>&1; then continue; fi
    waited=0
    while [ -n "$stack" ] && sec_in_use_by_tasks "$stack" "$name" && [ "$waited" -lt "$limit" ]; do sleep 3; waited=$((waited + 3)); done
    if { [ -z "$stack" ] || ! sec_in_use_by_tasks "$stack" "$name"; } && docker secret rm "$name" >/dev/null 2>&1; then
      _sec_say "Altes Secret '$name' entfernt."
    else
      _sec_say "Altes Secret '$name' ist noch in Benutzung und bleibt vorerst bestehen (wird beim nächsten Update erneut versucht)."
      keep+="$name"$'\n'; kept=1
    fi
  done < "$list"
  if [ "$kept" = 1 ]; then printf '%s' "$keep" > "$list"; else : > "$list"; fi
  return 0
}

# Wert einer Variable aus der Env-Datei (ohne Anführungszeichen; leer, wenn fehlt oder auskommentiert).
env_file_value() { # DATEI KEY
  sed -n "s/^$2=//p" "$1" | tail -n 1 | tr -d "\"'\r"
}

# Vollständigkeit der Env-Datei: meldet auf Deutsch, was fehlt und was zu tun ist. Rückgabe 1 bei Lücken, sonst 0 ohne Ausgabe.
env_incomplete_report() { # DATEI
  local f="$1" missing="" k verb
  [ -f "$f" ] || { printf 'Einrichtung unvollständig (Env-Datei %s fehlt): zuerst deploy/swarm/setup.sh ausführen.\n' "$f" >&2; return 1; }
  for k in DB_HOST DB_NAME DB_USER PUBLIC_URL; do [ -n "$(env_file_value "$f" "$k")" ] || missing+="${missing:+, }$k"; done
  [ -z "$missing" ] && return 0
  verb=fehlt; case "$missing" in *,*) verb=fehlen ;; esac
  printf 'Einrichtung unvollständig (%s %s in %s): zuerst deploy/swarm/setup.sh ausführen, es übernimmt die vorhandenen Werte und ergänzt die fehlenden.\n' "$missing" "$verb" "$f" >&2
  return 1
}

# Fehlende Swarm-Secrets, die die Env-Datei benennt (oder die Standardnamen). Braucht docker auf einem Manager.
env_missing_secrets_report() { # DATEI
  local f="$1" pair var def name missing="" stack
  stack="$(env_file_value "$f" LABHUB_STACK)"; stack="${stack:-labhub}"
  for pair in DB_PASSWORD_SECRET:db_password SECRET_KEY_SECRET:secret_key SETUP_TOKEN_SECRET:setup_token; do
    var="${pair%%:*}"; def="${stack}_${pair#*:}"; name="$(env_file_value "$f" "$var")"; name="${name:-$def}"
    docker secret inspect "$name" >/dev/null 2>&1 || missing+="${missing:+, }$name"
  done
  if [ "$(env_file_value "$f" OBJECT_STORE)" = s3 ]; then
    for pair in S3_ACCESS_KEY_SECRET:labhub_s3_access_key S3_SECRET_KEY_SECRET:labhub_s3_secret_key; do
      name="$(env_file_value "$f" "${pair%%:*}")"; name="${name:-${pair#*:}}" # default as in stack.s3.yaml
      docker secret inspect "$name" >/dev/null 2>&1 || missing+="${missing:+, }$name"
    done
  fi
  [ -z "$missing" ] && return 0
  printf 'Einrichtung unvollständig (Swarm-Secret %s fehlt): zuerst deploy/swarm/setup.sh ausführen, es legt fehlende Secrets an (Werte werden verdeckt abgefragt, Zufallsschlüssel entstehen selbst).\n' "$missing" >&2
  return 1
}

# Wert nach "--option" prüfen: ohne Wert eine deutsche Meldung statt "parameter null or not set".
need_value() { # OPTION [WERT...]  (Aufruf: need_value "$@" im case-Zweig)
  if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
    printf 'Fehler: %s braucht einen Wert (siehe --help).\n' "$1" >&2
    exit 64
  fi
}
