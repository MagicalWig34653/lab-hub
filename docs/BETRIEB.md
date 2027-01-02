# Betrieb (Kurzfassung)

Für Server mit Docker Swarm, aus dem Branch `deploy`. Schritt für Schritt (S3, fester Datenbank-Knoten, Rücksicherung): `docs/ANLEITUNG-SWARM-START.md`. Ausführlich: `docs/DEPLOYMENT.md`, neuer Rechner: `docs/ANLEITUNG-ZIELRECHNER.md`.

## Einrichten und aktualisieren

```
git clone --branch deploy --single-branch --depth 1 https://github.com/<owner>/lab-hub.git lab-hub-deploy
cd lab-hub-deploy
deploy/swarm/setup.sh        # fragt alles ab, legt Secrets und .env an, startet den Stack
git pull --ff-only           # neueste Skripte holen
deploy/swarm/update.sh       # neueste Version; zeigt vorher „Was ist neu“
deploy/swarm/update.sh --dry-run    # nur ansehen (zieht dafür das neue Image, ändert nichts am Stack)
deploy/swarm/update.sh --rollback   # zurück auf den Tag von vor dem letzten Update
```

Immer zuerst `git pull --ff-only`, dann `update.sh`. Nur so gibt es die Hinweise, „Was ist neu“ und `--rollback` der
neuen Version. Wer es beim Umstieg auf `sha-`-Tags vergisst: Die alten Skripte laufen weiter, weil die CI eine Version
lang auch den blanken Commit-Tag veröffentlicht.

`--rollback` nimmt `LABHUB_IMAGE_TAG_PREVIOUS` aus der `.env`. Datenbank-Migrationen bleiben bestehen; der alte Stand läuft
damit weiter (Expand/Contract, ADR 0003).

## Einstellungen

- `.env` im Projektordner: nur, was vor dem Start feststehen muss. Vorlage `.env.example`, ändern mit `deploy/swarm/settings.sh`.
- Passwörter und Schlüssel stehen nie darin, sondern in Docker-Secrets (`settings.sh --secret …`).
- Alles Weitere (OCR, Speicherplatz, Upload-Größe, Aufbewahrung) stellt man in der Oberfläche ein: Einstellungen > Module.
- Alte Installationen: `deploy/swarm/stack.env` bzw. `deploy/.env` werden **noch eine Version lang** gelesen; die Skripte
  nennen dann den Befehl `mv <alte Datei> .env`.

Rückmeldungen der Nutzer als Karten in Todolino: `docs/ANLEITUNG-RUECKMELDUNGEN.md` (braucht `SECRET_KEY`; `WEBHOOK_ALLOW_INTERNAL_TARGETS` gilt auch für die Adresse von Todolino).

## Images

`ghcr.io/magicalwig34653/lab-hub` (Worker: Endung `-worker`), für amd64 und arm64. Jeder Stand auf `main`: `:sha-<kurz>`
und `:latest`; Releases zusätzlich `:1.2.3` und `:1.2`.

## Sicherung und Prüfen

Mit der Datenbank im Stack sichert der Dienst `labhub_backup` täglich von selbst, mit Test-Restore. Ziel, Abstand und Aufbewahrung
fragt `setup.sh` ab. Speicher der Datenbank, neue PostgreSQL-Version und Umzug auf einen anderen Knoten: `docs/DEPLOYMENT.md`, Abschnitt 4.

```
docker service logs labhub_backup --tail 20                  # letzte Sicherung geprüft?
deploy/swarm/restore.sh --list                               # Sicherungen des Dienstes; mit Namen: zurückspielen
deploy/backup.sh                                             # Datenbank und Dateien nach ~/labhub-backups/
deploy/restore.sh ~/labhub-backups/<Ordner> --verify-only    # Test-Wiederherstellung, ändert nichts
docker service ps labhub_backend                             # läuft es?
docker service logs labhub_backend --tail 50                 # warum nicht?
curl -i https://<adresse>/ready                              # 200 = bereit
```

Der Schlüssel `SECRET_KEY` steckt nicht in der Sicherung; `backup.sh` nennt den Befehl, der ihn anzeigt.

## Abweichungen von der Vorlage (Todolino)

Geprüft mit `regelwerk_pruefen.py`; jede Zeile nennt den Grund.

- Abweichung VORLAGE-DATEI[deploy/swarm/config-registry.tsv]: lab-hub erzeugt keine Einstellungs-Tabelle aus dem Server; Laufzeit-Einstellungen liegen in der Oberfläche, Deploy-Variablen in config-extra.tsv.
- Abweichung VORLAGE-DATEI[scripts/backup-db.sh]: dieselbe Aufgabe erledigt deploy/backup.sh (Datenbank und Dateien als Paar).
- Abweichung VORLAGE-DATEI[scripts/db-common.sh]: die gemeinsamen Funktionen stehen in deploy/backup-common.sh.
- Abweichung VORLAGE-DATEI[scripts/restore-db.sh]: dieselbe Aufgabe erledigen deploy/swarm/restore.sh (in den laufenden Stack) und deploy/restore.sh (Probe, eigenes Ziel).
- Abweichung VORLAGE-SECRET[bootstrap_token]: heißt in lab-hub setup_token (<stack>_setup_token), gleiche Aufgabe.
- Abweichung MARIADB: lab-hub bleibt bei PostgreSQL (ADR 0001, Entscheidung F2).
- Abweichung VORLAGE-DATEI[deploy/swarm/stack.anthropic.yaml]: lab-hub ruft keinen KI-Dienst auf.
- Abweichung VORLAGE-DATEI[deploy/swarm/stack.openai.yaml]: lab-hub ruft keinen KI-Dienst auf.
- Abweichung VORLAGE-SECRET[anthropic_key]: lab-hub ruft keinen KI-Dienst auf.
- Abweichung VORLAGE-SECRET[openai_key]: lab-hub ruft keinen KI-Dienst auf.
- Abweichung VORLAGE-DATEI[deploy/swarm/stack.github.yaml]: lab-hub hat keine GitHub-App-Anbindung.
- Abweichung VORLAGE-DATEI[docs/GITHUB-APP-EINRICHTUNG.md]: lab-hub hat keine GitHub-App-Anbindung.
- Abweichung VORLAGE-SECRET[github_app_key]: lab-hub hat keine GitHub-App-Anbindung.
- Abweichung VORLAGE-SECRET[github_app_client_secret]: lab-hub hat keine GitHub-App-Anbindung.
- Abweichung VORLAGE-DATEI[deploy/swarm/stack.mail.yaml]: lab-hub versendet keine Mail; das Passwort für den Mail-Abruf (IMAP) wird in der Oberfläche eingegeben.
- Abweichung VORLAGE-SECRET[smtp_password]: lab-hub versendet keine Mail; das Passwort für den Mail-Abruf (IMAP) wird in der Oberfläche eingegeben.
- Abweichung VORLAGE-DATEI[deploy/swarm/stack.push.yaml]: lab-hub versendet keine Push-Nachrichten.
- Abweichung VORLAGE-SECRET[apns_key]: lab-hub versendet keine Push-Nachrichten.
- Abweichung VORLAGE-DATEI[deploy/swarm/stack.settings.yaml]: heißt in lab-hub secret_key (<stack>_secret_key) und steht fest in stack.yaml, gleiche Aufgabe.
- Abweichung VORLAGE-SECRET[settings_key]: heißt in lab-hub secret_key (<stack>_secret_key) und steht fest in stack.yaml, gleiche Aufgabe.
- Abweichung VORLAGE-DATEI[deploy/swarm/stack.settings-previous.yaml]: lab-hub kann den Schlüssel noch nicht wechseln; SECRET_KEY wird nie ersetzt.
- Abweichung VORLAGE-SECRET[settings_key_previous]: lab-hub kann den Schlüssel noch nicht wechseln; SECRET_KEY wird nie ersetzt.
