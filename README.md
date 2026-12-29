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
- Anleitung: `docs/DEPLOYMENT.md`; neuer Rechner von Grund auf: `docs/ANLEITUNG-ZIELRECHNER.md`; Details: `deploy/README.md`
- Vorlage aller Einstellungen: `.env.example`; Passwörter und Schlüssel stehen nie darin
- Neueste Fassung der Skripte: `git pull --ff-only` in diesem Klon
