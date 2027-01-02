#!/usr/bin/env bash
# WP-ST8: Baut den quellcodefreien Branch `deploy` aus main neu: nur, was ein Betreiber auf dem Swarm-Manager (oder dem
# Compose-Host) braucht: Stack-Dateien, Setup-, Settings-, Update-, Backup-Skripte und die Betriebsdoku.
#
#   scripts/sync-deploy-branch.sh [--push]       Branch deploy aus main neu schreiben (und pushen); unverändert = kein Commit
#   scripts/sync-deploy-branch.sh --export DIR    denselben Inhalt nur in ein leeres Verzeichnis legen (Tests, Smoke)
#   LH_DEPLOY_SRC=<rev>                           Quelle statt main (z. B. HEAD für lokale Tests)
#
# Betreiber: git clone --branch deploy --single-branch --depth 1 https://github.com/<owner>/lab-hub.git lab-hub-deploy
set -euo pipefail
cd "$(dirname "$0")/.."

MODE=commit; OUT=""
case "${1:-}" in
  "") ;;
  --push) MODE=push ;;
  --export) MODE="export"; OUT="${2:?Verzeichnis für --export fehlt}" ;;
  *) echo "Aufruf: $0 [--push | --export DIR]" >&2; exit 64 ;;
esac

SRC="$(git rev-parse --verify "${LH_DEPLOY_SRC:-main}^{commit}")"
FILES=(
  deploy/setup.sh deploy/settings.sh deploy/update.sh deploy/backup.sh deploy/backup-common.sh deploy/restore.sh
  .env.example deploy/README.md deploy/compose/compose.yaml deploy/compose/compose.s3.yaml
  deploy/swarm scripts/swarm-deploy.sh
  docs/BETRIEB.md docs/DEPLOYMENT.md docs/ANLEITUNG-SWARM-START.md docs/ANLEITUNG-S3.md docs/ANLEITUNG-RUECKMELDUNGEN.md docs/ENV-INVENTUR.md docs/LIZENZEN.md docs/PAPERLESS-ABLOESUNG.md docs/ANLEITUNG-PA3-PAPERLESS-PROBELAUF.md docs/ANLEITUNG-ZIELRECHNER.md LICENSE
)

TMP="$(mktemp -d)"; IDX="$(mktemp -u)"; trap 'rm -rf "$TMP" "$IDX" "$IDX.lock"' EXIT
git archive "$SRC" "${FILES[@]}" | tar -x -C "$TMP"

cat > "$TMP/.gitignore" <<'EOF'
# Von deploy/setup.sh und deploy/settings.sh erzeugt, enthält Einstellungen und (Compose) Geheimnisse: nie committen
.env
.env.*
!.env.example
# alte Orte (eine Version lang noch gelesen)
deploy/.env
deploy/.env.*
deploy/compose/secrets/
deploy/swarm/stack.env*
EOF
cat > "$TMP/README.md" <<'MD'
# LAB hub – Deploy

Dieser Branch enthält nur Stack-Dateien, Skripte und Betriebsdokumentation, keinen Quellcode. Er wird automatisch aus `main`
erzeugt (`scripts/sync-deploy-branch.sh`, Workflow „Deploy branch“); Änderungen bitte dort vornehmen.
Die Images kommen fertig aus der GitHub Container Registry (`ghcr.io/<owner>/lab-hub:<version>` und `…:<version>-worker`).

Hauptweg ist Docker Swarm (dieselben Befehle und Optionen wie bei Todolino):

```
git clone --branch deploy --single-branch --depth 1 https://github.com/<owner>/lab-hub.git lab-hub-deploy
cd lab-hub-deploy
deploy/swarm/setup.sh --save-generated ~/labhub-secrets   # fragt alles ab, erzeugt Secrets, startet den Stack
deploy/swarm/update.sh                                     # neueste Version; --force rollt auch ohne neue Version neu aus
deploy/swarm/settings.sh                                   # Einstellungen ansehen und ändern, --check prüft
deploy/swarm/restore.sh --list                             # Sicherungen ansehen; mit Namen: zurückspielen
```

Schon mit den früheren Befehlen eingerichtet? `git pull --ff-only`, dann `deploy/swarm/update.sh`: es übernimmt `deploy/.env`
und die vorhandenen Secrets selbst. `deploy/update.sh`, `deploy/settings.sh` und `deploy/setup.sh` laufen mit einem Hinweis weiter.

Ein einzelner Docker-Host ohne Swarm (Compose): `deploy/setup.sh` (Betriebsart 3), `deploy/update.sh`, `deploy/settings.sh`.

- Einstellungen liegen in `.env` im Projektordner; die früheren `deploy/swarm/stack.env` und `deploy/.env` gelten noch eine Version lang (mit Hinweis)
- **Kurzanleitung Swarm** (einrichten, S3, Datenbank-Knoten, Sicherung zurückspielen): `docs/ANLEITUNG-SWARM-START.md`
- Betrieb in Kurzform: `docs/BETRIEB.md`
- Dateien auf einem S3-Server speichern: `docs/ANLEITUNG-S3.md`
- Rückmeldungen der Nutzer als Karten in Todolino: `docs/ANLEITUNG-RUECKMELDUNGEN.md`
- Anleitung: `docs/DEPLOYMENT.md`; neuer Rechner von Grund auf: `docs/ANLEITUNG-ZIELRECHNER.md`; Details: `deploy/README.md`
- Vorlage aller Einstellungen: `.env.example`; Passwörter und Schlüssel stehen nie darin
- Neueste Fassung der Skripte: `git pull --ff-only` in diesem Klon
MD

if [ "$MODE" = export ]; then
  mkdir -p "$OUT"
  [ -z "$(ls -A "$OUT")" ] || { echo "$OUT ist nicht leer" >&2; exit 1; }
  cp -R "$TMP"/. "$OUT"/
  echo "deploy-Inhalt aus ${SRC:0:7} in $OUT"
  exit 0
fi

GIT_INDEX_FILE="$IDX" git --work-tree="$TMP" add -A
TREE="$(GIT_INDEX_FILE="$IDX" git --work-tree="$TMP" write-tree)"
PARENT="$(git rev-parse --verify -q refs/heads/deploy || true)"
if [ -n "$PARENT" ] && [ "$(git rev-parse "$PARENT^{tree}")" = "$TREE" ]; then echo "deploy ist aktuell"; exit 0; fi
COMMIT="$(git commit-tree "$TREE" ${PARENT:+-p "$PARENT"} -m "Deploy files from main ${SRC:0:7}")"
git update-ref refs/heads/deploy "$COMMIT"
echo "deploy -> ${COMMIT:0:7}"
[ "$MODE" != push ] || git push origin deploy
