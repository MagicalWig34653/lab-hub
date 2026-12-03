#!/usr/bin/env bash
# Interaktive Ersteinrichtung von LAB hub: stellt Fragen, erzeugt Passwörter und Schlüssel, schreibt deploy/.env,
# legt Docker-Secrets an und startet auf Wunsch den Betrieb.
#
# Betriebsarten (Hauptweg: Swarm, docs/DEPLOYMENT.md):
#   1  Docker Swarm, PostgreSQL im Stack (ein Knoten mit Label labhub-db=true; setup.sh setzt es auf Wunsch am aktuellen Knoten)
#   2  Docker Swarm, externe PostgreSQL-Datenbank
#   3  Einzelner Docker-Host (Compose), PostgreSQL im Compose-Projekt
#
# Aufruf: deploy/setup.sh [--dry-run] [--non-interactive] [--save-generated DIR]   Später ändern: deploy/settings.sh
#   --dry-run          nichts schreiben, keine Docker-Aufrufe; zeigt nur den Plan (Passwörter werden nie ausgegeben)
#   --non-interactive  keine Fragen; Werte aus Umgebungsvariablen LH_* (siehe unten), fehlende Pflichtwerte sind ein Fehler
#   --save-generated   erzeugte Geheimnisse zusätzlich in dieses Verzeichnis schreiben (Modus 0600), z. B. für den Passwortmanager
#
# Umgebungsvariablen für --non-interactive: LH_MODE (1|2|3), LH_STACK, LH_IMAGE, LH_DOMAIN, LH_HTTPS (yes|no),
#   LH_REPLICAS, LH_DB_HOST, LH_DB_PORT, LH_DB_NAME, LH_DB_USER, LH_DB_TLS (require|disable), LH_DB_PASSWORD_FILE (externe DB),
#   LH_BACKEND_PORT (Port des Backends; Swarm: veröffentlichter Port im Routing-Mesh), LH_BACKEND_BIND (nur Betriebsart 3),
#   LH_WORKER_REPLICAS, LH_OBJECT_STORE (fs|db, Standard fs auf dem Volume labhub-objects), LH_LABEL_DB_NODE (yes|no), LH_START (yes|no).
# Geheimnisse werden nie ausgegeben und nie als Kommandozeilenargument übergeben; Docker-Secrets laufen über stdin.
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
ENV_FILE="$HERE/.env"
die() { echo "Fehler: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 wird benötigt"; }
[ "$DRY" = 1 ] || need docker
need openssl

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

REPLICAS=1; WORKER_REPLICAS=1
if [ "$MODE" != 3 ]; then
  ask REPLICAS "Anzahl Backend-Repliken" "2" LH_REPLICAS; [[ "$REPLICAS" =~ ^[1-9][0-9]*$ ]] || die "Repliken: Zahl ab 1"
  ask WORKER_REPLICAS "Anzahl Worker-Repliken (OCR, Mail-Abruf, Belege)" "1" LH_WORKER_REPLICAS; [[ "$WORKER_REPLICAS" =~ ^[0-9]+$ ]] || die "Worker-Repliken: Zahl"
fi
ask OBJECT_STORE "Objektspeicher (fs = Volume labhub-objects, db = in PostgreSQL)" "fs" LH_OBJECT_STORE
case "$OBJECT_STORE" in fs|db) ;; *) die "Objektspeicher: fs oder db (s3 ist noch nicht umgesetzt)" ;; esac
if [ "$OBJECT_STORE" = fs ] && [ "$MODE" != 3 ]; then
  say "  Hinweis: fs im Swarm mit mehreren Knoten braucht ein geteiltes Volume (NFS o. ä.), siehe docs/DEPLOYMENT.md."
fi

DB_NAME=labhub; DB_USER=labhub; DB_PORT=5432; DB_TLS=disable; DB_HOST=db; EXT_DB_PASSWORD_FILE=""
ask DB_NAME "Datenbankname" "$DB_NAME" LH_DB_NAME; validate_name "Datenbankname" "$DB_NAME"
ask DB_USER "Datenbankbenutzer" "$DB_USER" LH_DB_USER; validate_name "Datenbankbenutzer" "$DB_USER"
if [ "$MODE" = 2 ]; then
  ask DB_HOST "Host der externen Datenbank" "" LH_DB_HOST; [ -n "$DB_HOST" ] || die "Datenbank-Host fehlt"
  ask DB_PORT "Port" "5432" LH_DB_PORT; [[ "$DB_PORT" =~ ^[0-9]+$ ]] || die "Port: Zahl"
  ask DB_TLS "TLS zur Datenbank (require|disable)" "require" LH_DB_TLS
  case "$DB_TLS" in require|disable) ;; *) die "TLS: require oder disable" ;; esac
  ask EXT_DB_PASSWORD_FILE "Datei mit dem vorhandenen DB-Passwort (leer = neues Passwort erzeugen)" "" LH_DB_PASSWORD_FILE
fi

BACKEND_PORT=8080; BACKEND_BIND=127.0.0.1
ask BACKEND_PORT "Port des Backends (Swarm: auf jedem Knoten, für den Reverse Proxy)" "$BACKEND_PORT" LH_BACKEND_PORT; [[ "$BACKEND_PORT" =~ ^[0-9]+$ ]] || die "Port: Zahl"
if [ "$MODE" = 3 ]; then
  ask BACKEND_BIND "Lokale Adresse des Backends" "$BACKEND_BIND" LH_BACKEND_BIND; [[ "$BACKEND_BIND" =~ ^[0-9A-Za-z.:-]+$ ]] || die "Adresse ungültig"
  # WP-PA7: Probelauf auf localhost ohne Proxy (z. B. per SSH-Tunnel): der Browser ruft das Backend selbst auf, die Herkunft des Passkeys
  # enthält den Port. Hinter einem TLS-Proxy mit echter Domain bleibt PUBLIC_URL ohne Backend-Port.
  if [ "$DOMAIN" = "localhost" ] && [ "$SCHEME" = http ] && [ "$BACKEND_PORT" != 80 ]; then PUBLIC_URL="$PUBLIC_URL:$BACKEND_PORT"; fi
fi

DB_PASSWORD_SOURCE="erzeugt"
if [ -n "$EXT_DB_PASSWORD_FILE" ]; then [ -f "$EXT_DB_PASSWORD_FILE" ] || die "Passwortdatei nicht gefunden"; DB_PASSWORD_SOURCE="aus Datei"; fi

say ""
say "Zusammenfassung"
say "  Betriebsart:      $MODE   Stack: $STACK   Image: $IMAGE"
say "  Adresse:          $PUBLIC_URL   (Passkey-Domain: $WEBAUTHN_RP_ID)"
say "  Repliken:         Backend $REPLICAS, Worker $WORKER_REPLICAS   Port: $BACKEND_PORT   Objektspeicher: $OBJECT_STORE"
say "  Datenbank:        $DB_USER@$DB_HOST:$DB_PORT/$DB_NAME   TLS: $DB_TLS   Passwort: $DB_PASSWORD_SOURCE"
say "  Dateien:          $ENV_FILE$( [ "$MODE" = 3 ] && echo ", $HERE/compose/secrets/" || echo ", Docker-Secrets lh_db_password und lh_secret_key" )"
[ "$DRY" = 1 ] && { say ""; say "Trockenlauf: nichts geschrieben, nichts gestartet."; exit 0; }
[ ! -e "$ENV_FILE" ] || die "$ENV_FILE existiert bereits; bitte prüfen oder verschieben (setup.sh überschreibt nichts)"
confirm "Fortfahren?" y LH_PROCEED || die "Abgebrochen"

# Geheimnisse erzeugen (nie ausgeben)
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
if [ -n "$EXT_DB_PASSWORD_FILE" ]; then tr -d '\n' < "$EXT_DB_PASSWORD_FILE" > "$TMP/lh_db_password"; else random_password | tr -d '\n' > "$TMP/lh_db_password"; fi
openssl rand -base64 32 | tr -d '\n' > "$TMP/lh_secret_key"

if [ -n "$SAVE_DIR" ]; then
  mkdir -p "$SAVE_DIR"; chmod 700 "$SAVE_DIR"
  for f in lh_db_password lh_secret_key; do [ ! -e "$SAVE_DIR/$f" ] || die "$SAVE_DIR/$f existiert bereits"; cp "$TMP/$f" "$SAVE_DIR/$f"; chmod 600 "$SAVE_DIR/$f"; done
  say "Geheimnisse gespeichert in $SAVE_DIR (Modus 0600). Docker zeigt Secrets später nicht mehr an."
else
  say "Hinweis: Ohne --save-generated sind erzeugte Geheimnisse später nicht mehr lesbar. Für Datenbank-Backups und Wiederherstellung unbedingt sichern."
fi

if [ "$MODE" = 3 ]; then
  mkdir -p "$HERE/compose/secrets"; chmod 700 "$HERE/compose/secrets"
  # WP-PA7: Auf Linux bleiben Besitzer und Modus der Host-Datei im Container erhalten; die Container laufen als UID 10001 und könnten 0600-Dateien
  # des Host-Nutzers nicht lesen ("Secret-Datei … nicht lesbar"). Deshalb 0644 in einem Verzeichnis, das nur der Besitzer betreten darf (0700).
  for f in lh_db_password lh_secret_key; do [ ! -e "$HERE/compose/secrets/$f" ] || die "compose/secrets/$f existiert bereits"; cp "$TMP/$f" "$HERE/compose/secrets/$f"; chmod 644 "$HERE/compose/secrets/$f"; done
else
  [ "$(docker info --format '{{.Swarm.LocalNodeState}}' 2>/dev/null)" = active ] || die "Docker Swarm ist nicht aktiv (docker swarm init)"
  [ "$(docker info --format '{{.Swarm.ControlAvailable}}' 2>/dev/null)" = true ] || die "setup.sh auf einem Manager-Knoten ausführen"
  for f in lh_db_password lh_secret_key; do
    docker secret inspect "$f" >/dev/null 2>&1 && die "Docker-Secret $f existiert bereits"
    docker secret create "$f" - < "$TMP/$f" >/dev/null
  done
  say "Docker-Secrets angelegt."
fi

cat > "$ENV_FILE" <<EOF
# Von deploy/setup.sh erzeugt. Enthält keine Passwörter (die liegen in Docker-Secrets bzw. compose/secrets/).
LABHUB_MODE=$MODE
LABHUB_STACK=$STACK
LABHUB_IMAGE=$IMAGE
LABHUB_WORKER_IMAGE=${IMAGE}-worker
PUBLIC_URL=$PUBLIC_URL
WEBAUTHN_RP_ID=$WEBAUTHN_RP_ID
BACKEND_REPLICAS=$REPLICAS
WORKER_REPLICAS=$WORKER_REPLICAS
BACKEND_PORT=$BACKEND_PORT
OBJECT_STORE=$OBJECT_STORE
DB_HOST=$DB_HOST
DB_PORT=$DB_PORT
DB_NAME=$DB_NAME
DB_USER=$DB_USER
DB_TLS=$DB_TLS
$( [ "$MODE" = 3 ] && printf 'BACKEND_BIND=%s' "$BACKEND_BIND" )
EOF
chmod 600 "$ENV_FILE"
say "Konfiguration geschrieben: $ENV_FILE"

if [ "$MODE" = 2 ] && [ -z "$EXT_DB_PASSWORD_FILE" ]; then
  say ""
  say "Externe Datenbank: Benutzer und Datenbank müssen existieren. Beispiel (Passwort aus der gesicherten Datei einsetzen):"
  say "  CREATE ROLE $DB_USER LOGIN PASSWORD '<aus lh_db_password>';"
  say "  CREATE DATABASE $DB_NAME OWNER $DB_USER;"
fi

confirm "Jetzt starten?" y LH_START || { say "Später starten: siehe deploy/README.md"; exit 0; }
set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a
case "$MODE" in
  3)
    docker compose --env-file "$ENV_FILE" -f "$HERE/compose/compose.yaml" up -d
    say "Gestartet: $PUBLIC_URL (lokal ${BACKEND_BIND:-127.0.0.1}:${BACKEND_PORT:-8080}); Reverse Proxy mit TLS davorschalten." ;;
  1|2)
    FILES=(-c "$HERE/swarm/stack.yaml"); [ "$MODE" = 1 ] && FILES+=(-c "$HERE/swarm/stack.db.yaml")
    if [ "$MODE" = 1 ] && [ -z "$(docker node ls --filter node.label=labhub-db=true -q 2>/dev/null)" ]; then
      if confirm "Kein Knoten hat das Label labhub-db=true. Diesen Knoten für die Datenbank markieren?" y LH_LABEL_DB_NODE; then
        docker node update --label-add labhub-db=true "$(docker info --format '{{.Swarm.NodeID}}')" >/dev/null
        say "Label labhub-db=true gesetzt (das Datenbank-Volume liegt auf diesem Knoten)."
      else
        die "Der Datenbankdienst braucht einen Knoten mit Label: docker node update --label-add labhub-db=true <knoten>"
      fi
    fi
    # Erst-Deploy: Backend und Worker mit 0 Repliken, Migration abwarten, dann hochskalieren.
    # Nicht auf Konvergenz warten (neuere Docker-Versionen tun das sonst, ohne Zeitlimit); Migration und /ready prüft das Skript selbst.
    DETACH=(); docker stack deploy --help 2>/dev/null | grep -q -- '--detach' && DETACH=(--detach=true)
    BACKEND_REPLICAS=0 WORKER_REPLICAS=0 docker stack deploy ${DETACH[@]+"${DETACH[@]}"} --with-registry-auth "${FILES[@]}" "$STACK"
    say "Warte auf den Migrationsjob …"
    # Der Job wiederholt sich bei Fehlern (z. B. Datenbank startet noch); Erfolg = eine Aufgabe ist Complete
    ok=0
    for _ in $(seq 1 120); do
      states="$(docker service ps "${STACK}_migrate" --format '{{.CurrentState}}' 2>/dev/null || true)"
      if grep -q '^Complete' <<< "$states"; then ok=1; break; fi
      [ "$(grep -cE '^(Failed|Rejected)' <<< "$states" || true)" -lt 11 ] || break
      sleep 5
    done
    [ "$ok" = 1 ] || die "Migration nicht abgeschlossen: docker service logs ${STACK}_migrate"
    say "Migration abgeschlossen."
    # Volle Konfiguration aus .env ausrollen statt nur zu skalieren: sonst bliebe HUB_REPLICAS=0 aus dem Erst-Deploy in der
    # Dienst-Umgebung (Backend startet dann nicht). Läuft der Migrationsjob dabei erneut, ist das harmlos (idempotent, Advisory Lock).
    docker stack deploy ${DETACH[@]+"${DETACH[@]}"} --with-registry-auth "${FILES[@]}" "$STACK" >/dev/null
    for _ in $(seq 1 60); do curl -fsS --max-time 3 "http://127.0.0.1:$BACKEND_PORT/ready" >/dev/null 2>&1 && break; sleep 5; done
    curl -fsS --max-time 3 "http://127.0.0.1:$BACKEND_PORT/ready" >/dev/null 2>&1 || die "Backend meldet nicht /ready: docker service logs ${STACK}_backend"
    say "Gestartet: $PUBLIC_URL (Reverse Proxy auf Port $BACKEND_PORT eines Knotens richten). Einstellungen: deploy/settings.sh" ;;
esac
