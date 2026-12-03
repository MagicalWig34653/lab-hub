# LAB hub – Deploy

Dieser Branch enthält nur Stack-Dateien, Skripte und Betriebsdokumentation, keinen Quellcode. Er wird automatisch aus `main`
erzeugt (`scripts/sync-deploy-branch.sh`, Workflow „Deploy branch“); Änderungen bitte dort vornehmen.
Die Images kommen fertig aus der GitHub Container Registry (`ghcr.io/<owner>/lab-hub:<version>` und `…:<version>-worker`).

Hauptweg ist Docker Swarm:

```
git clone --branch deploy --single-branch --depth 1 https://github.com/<owner>/lab-hub.git lab-hub-deploy
cd lab-hub-deploy
deploy/setup.sh --save-generated ~/labhub-secrets   # fragt alles ab, erzeugt Secrets, startet den Stack
deploy/settings.sh                                   # Einstellungen ansehen und ändern, --check prüft, --apply wendet an
deploy/update.sh --image ghcr.io/<owner>/lab-hub:1.2.0
```

- Anleitung: `docs/DEPLOYMENT.md`; neuer Rechner von Grund auf: `docs/ANLEITUNG-ZIELRECHNER.md`; Details: `deploy/README.md`
- Vorlage aller Einstellungen: `deploy/.env.example` (setup.sh schreibt `deploy/.env`; Passwörter und Schlüssel stehen nie darin)
- Neueste Fassung der Skripte: `git pull --ff-only` in diesem Klon
