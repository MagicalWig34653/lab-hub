#!/usr/bin/env bash
# Alte Befehle (deploy/update.sh, deploy/settings.sh) für Swarm-Installationen weiterreichen, bis alle umgestellt sind.
# Wird nur eingebunden (source). Nicht in Todolino: dort gab es keine früheren Befehle.

# is_swarm_install DEPLOYDIR ARGUMENTE...: True, wenn die gemeinte Konfiguration zu einem Swarm gehört.
is_swarm_install() {
  local here="$1" env_file="" prev=""
  shift
  for a in "$@"; do [ "$prev" != --env-file ] || env_file="$a"; prev="$a"; done
  if [ -z "$env_file" ]; then
    env_file="$here/.env"
    [ -f "$env_file" ] || { [ -f "$here/swarm/stack.env" ]; return; }
  fi
  grep -q '^LABHUB_MODE=[12]\|^LABHUB_IMAGE_TAG=' "$env_file" 2>/dev/null
}

# drop_fixed_env DATEI: Compose kennt nur noch eine Betriebsart. Ein vorhandenes LABHUB_MODE=3 wird einmal entfernt und gemeldet.
drop_fixed_env() {
  local rest
  grep -q '^LABHUB_MODE=' "$1" || return 0
  rest="$(grep -v '^LABHUB_MODE=' "$1")" || true
  printf '%s\n' "$rest" > "$1"
  echo "Warnung: LABHUB_MODE ist nicht mehr nötig (Compose ist fest) und wurde aus $1 entfernt."
}

# forward_settings DEPLOYDIR ARGUMENTE...: die alten Optionen von deploy/settings.sh auf deploy/swarm/settings.sh abbilden.
forward_settings() {
  local here="$1" env_file="" apply=0 dry=0 rp=0 token="" mutate=0 tmp="" rc=0 value
  local -a args=()
  shift
  # shellcheck source=takeover.sh
  . "$here/swarm/takeover.sh"
  echo "Hinweis: deploy/settings.sh heißt jetzt deploy/swarm/settings.sh (Docker Swarm). Ich rufe es jetzt auf."
  while [ $# -gt 0 ]; do
    case "$1" in
      --show) args+=(--list); shift ;;
      --check) args+=(--check); shift ;;
      --set) args+=(--set "${2:?Wert für --set fehlt (NAME=WERT)}"); mutate=1; shift 2 ;;
      --unset) args+=(--unset "${2:?Name für --unset fehlt}"); mutate=1; shift 2 ;;
      --setup-token) token="${2:?new oder off}"; mutate=1; shift 2 ;;
      --allow-rp-id-change) rp=1; shift ;;
      --apply) apply=1; mutate=1; shift ;;
      --dry-run) dry=1; shift ;;
      --env-file) env_file="${2:?Wert für --env-file fehlt}"; shift 2 ;;
      *) echo "Unbekannte Option: $1 (siehe deploy/swarm/settings.sh --help)" >&2; return 64 ;;
    esac
  done
  case "$token" in ""|new|off) ;; *) echo "--setup-token: new oder off" >&2; return 64 ;; esac
  for value in ${args[@]+"${args[@]}"}; do
    if [[ "$value" == WEBAUTHN_RP_ID=* ]] && [ "$rp" = 0 ]; then
      echo "WEBAUTHN_RP_ID: Änderung entwertet alle Passkeys; nur mit --allow-rp-id-change" >&2; return 1
    fi
  done
  [ -n "$env_file" ] || env_file="$here/swarm/stack.env"
  if is_legacy_env "$env_file"; then env_file="$here/swarm/stack.env"; fi
  if [ ! -f "$env_file" ]; then
    if [ "$mutate" = 1 ]; then
      echo "Diese Installation ist noch nicht übernommen. Zuerst deploy/swarm/update.sh ausführen, dann ändern." >&2; return 1
    fi
    # Nur ansehen: auf einer Wegwerf-Kopie der Übernahme.
    tmp="$(mktemp -d)"; env_file="$tmp/stack.env"
    TAKEOVER_DRY=1 takeover_env "$here/.env" "$env_file" || { rm -rf "$tmp"; return 1; }
  fi
  if [ "$dry" = 1 ] && [ "$mutate" = 1 ]; then echo "Trockenlauf: nichts geschrieben (würde aufrufen: deploy/swarm/settings.sh ${args[*]-})."; return 0; fi
  if [ -n "$token" ]; then
    value="$(openssl rand -hex 24)"
    printf '%s' "$value" | "$here/swarm/settings.sh" --env "$env_file" --secret SETUP_TOKEN || return $?
    if [ "$token" = new ]; then echo "Einrichtungs-Token (nur jetzt sichtbar): $value"
    else echo "Einrichtungs-Token durch einen unbekannten Zufallswert ersetzt (abgeschaltet)."; fi
    value=""
  fi
  if [ "${#args[@]}" -gt 0 ]; then
    "$here/swarm/settings.sh" --env "$env_file" "${args[@]}" || rc=$?
  elif [ -z "$token" ] && [ "$apply" = 0 ]; then
    if [ -t 0 ] && [ -t 1 ]; then "$here/swarm/settings.sh" --env "$env_file" || rc=$?
    else "$here/swarm/settings.sh" --env "$env_file" --list || rc=$?; fi
  fi
  [ -z "$tmp" ] || rm -rf "$tmp"
  [ "$rc" = 0 ] || return "$rc"
  if [ "$apply" = 1 ]; then
    "$here/swarm/update.sh" --env-file "$env_file" --tag "$(env_file_value "$env_file" LABHUB_IMAGE_TAG)" --force --yes || return $?
  fi
  return 0
}
