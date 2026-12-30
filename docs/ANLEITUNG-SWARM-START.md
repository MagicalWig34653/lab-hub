# Kurzanleitung: LAB hub im Swarm einrichten (S3, Datenbank auf festem Knoten)

Alles hier kommt aus dem Branch `deploy`; Quellcode oder ein Build sind nicht nötig. Genau dieser Ablauf läuft vor jeder
Veröffentlichung in einem Wegwerf-Swarm aus zwei Knoten durch. Hintergrund und Sonderfälle: [DEPLOYMENT.md](DEPLOYMENT.md).

## Vorher bereitlegen

- Ein Swarm-Manager mit `git`, `curl`, `openssl` und Bash ab Version 4.4. Gibt es noch keinen Swarm, legt das Skript ihn an.
- Ein S3-Bucket und ein Zugangsschlüssel nur für diesen Bucket (Adresse, Bucket-Name, Region, zwei Schlüssel), siehe
  [ANLEITUNG-S3.md](ANLEITUNG-S3.md).
- Der Name des Knotens für die Datenbank: `docker node ls`, Spalte HOSTNAME.
- Auf diesem Knoten ein Verzeichnis für die Sicherungen, am besten auf einer anderen Platte oder einem Netzlaufwerk.
- Die Domain und ein Reverse Proxy mit TLS, der auf Port 8080 der Swarm-Knoten zeigt.

## 1. Einrichten

```
git clone -b deploy --depth 1 https://github.com/MagicalWig34653/lab-hub.git lab-hub-deploy
cd lab-hub-deploy
deploy/swarm/setup.sh --save-generated ~/labhub-secrets
```

Das Skript fragt der Reihe nach. Wichtig sind:

| Frage | Antwort |
| --- | --- |
| Öffentliche Domain | z. B. `hub.example.org`; später nicht mehr änderbar, die Passkeys hängen daran |
| Dateien speichern in | `s3`, danach Adresse, Bucket, Region und beide Schlüssel |
| PostgreSQL im Stack betreiben | `true` |
| Knoten für die Datenbank | einer aus der angezeigten Liste; dort bleiben die Daten |
| Ziel der Sicherungen | der Pfad auf dem Datenbank-Knoten, z. B. `/srv/labhub-backups` |

Am Ende zeigt es das **Einrichtungs-Token** (einmalig). Danach:

1. `~/labhub-secrets/labhub_secret_key` in den Passwortmanager übernehmen, dann den Ordner löschen. Ohne diesen Schlüssel
   sind gespeicherte Zugangsdaten nach einer Rücksicherung unlesbar.
2. Im Browser `https://<deine Domain>/setup` öffnen (bei `localhost`: `http://localhost:8080/setup`) und mit dem Token das erste
   Konto anlegen. Es ist der Betreiber. Die Seite wirkt nur, solange es kein Konto gibt. Token verloren? Neues erzeugen
   (es wird dabei angezeigt):

```
openssl rand -hex 24 | tee /dev/stderr | deploy/swarm/settings.sh --secret SETUP_TOKEN
deploy/swarm/update.sh --force
```

Nur ein Rechner, ohne Swarm (Compose)? Dann gilt [DEPLOYMENT.md](DEPLOYMENT.md), Abschnitt 6; das Token erzeugt man dort selbst.

### Zweite Firma und Kunden

1. **Einstellungen → Firmen:** Namen eintragen, anlegen, „Inhaber einladen“ und den Link weitergeben. Der Link gilt für ein neues
   Konto. Danach kann der Betreiber die Firma verlassen und sieht nichts mehr von ihr.
2. Der Inhaber schaltet unter **Einstellungen → Module** das Modul **invoice** (Rechnungen) ein. Seine Seiten stehen danach
   im Menü unter „Rechnungen“.
3. **Kunden → Aus Totals übernehmen:** Totals beenden, die Totals-Datenbank im Finder mit der rechten Maustaste komprimieren und die
   ZIP-Datei wählen. Vorschau ansehen, übernehmen. Beim Wiederholen kommt nur Neues dazu. Alte Belege bleiben in Totals.
   Artikel werden mit gespeichert, eine eigene Seite dafür gibt es noch nicht.

### Vom Angebot zur Rechnung

1. Einmal vorab: **Absenderdaten** ausfüllen und speichern, dann unter **Belegtypen und Serien** „Standardsatz anlegen“.
2. **Belege → Neues Angebot:** Kunden und Positionen eintragen, speichern, „Abschließen und Nummer vergeben“. Danach ist der Beleg
   unveränderlich; nach kurzer Zeit stehen „PDF ansehen“ und „PDF herunterladen“ da.
3. Im Angebot **Auftrag erzeugen**, im Auftrag **Lieferschein erzeugen**, im Lieferschein **Rechnung erzeugen**. Jeder neue Beleg ist
   zuerst ein Entwurf und wird ebenso abgeschlossen.
4. Der Auftrag zeigt seinen Stand: „Offen“, nach abgeschlossenem Lieferschein „Geliefert“, nach abgeschlossener Rechnung „Abgerechnet“.

Ohne Angebot beginnt man mit **Neuer Auftrag**. Ohne Lieferschein erzeugt man die Rechnung direkt im Auftrag. Die Knöpfe unter
„Daraus erzeugen“ bleiben auch bei „Abgerechnet“ stehen: ein zweiter Klick legt einen weiteren Entwurf über den vollen Betrag an.

## 2. Prüfen

```
deploy/swarm/settings.sh --check          # Einstellungen vollständig?
docker service ps labhub_db               # läuft auf dem gewählten Knoten?
deploy/swarm/restore.sh --list            # Sicherungen; die erste kommt nach wenigen Minuten
```

## 3. Ändern und aktualisieren

```
git pull --ff-only                              # neue Skripte holen, immer zuerst
deploy/swarm/update.sh                          # neueste Version
deploy/swarm/update.sh --rollback               # zurück auf die Version davor
deploy/swarm/settings.sh --set BACKUP_KEEP=30   # Einstellung ändern …
deploy/swarm/update.sh --force                  # … und ausrollen
deploy/swarm/move-db.sh KNOTEN --files-shared   # Datenbank auf anderen Knoten umziehen
```

`move-db.sh` lehnt den Umzug ohne `--files-shared` ab, weil ältere Dateien im Volume liegen könnten. Wer von Anfang an S3
benutzt, hat dort keine und kann den Schalter angeben.

## 4. Sicherung zurückspielen

Gesichert wird die Datenbank, jeden Tag, jedes Mal mit Probe-Wiederherstellung. **Der S3-Bucket gehört nicht dazu:** ihn am
S3-Server sichern (Versionierung oder Spiegelung).

**Im laufenden Betrieb** (Daten versehentlich geändert):

```
deploy/swarm/restore.sh --list
deploy/swarm/restore.sh 2026-12-31_020000
```

Das Skript sichert zuerst den jetzigen Stand, prüft die Sicherung, spielt sie in eine frische Datenbank und schaltet erst dann
um. Geht vorher etwas schief, läuft der alte Stand weiter. Alles, was nach der Sicherung eingegeben wurde, fehlt danach.

**Auf einem neuen Server** (der alte ist verloren):

1. Den Ordner der Sicherung auf den neuen Datenbank-Knoten kopieren, z. B. nach `/srv/labhub-backups/2026-12-31_020000`.
2. Einrichten wie in Schritt 1, mit demselben Bucket und derselben Domain, aber mit dem alten Schlüssel:
   `SETUP_SECRET_KEY_FILE=/pfad/zum/labhub_secret_key deploy/swarm/setup.sh`
3. `deploy/swarm/restore.sh 2026-12-31_020000`. Danach mit den bisherigen Passkeys anmelden.

## 5. Kopie außer Haus (SFTP) und „Jetzt sichern“

Die Sicherungen aus Schritt 4 liegen zuerst nur auf dem Datenbank-Knoten. Geht er verloren, sind auch sie weg. Die Kopie an
ein zweites Ziel stellt der Betreiber im Browser ein, unter **Einstellungen → Sicherung**:

1. Am SFTP-Server einen eigenen Benutzer nur für diese Sicherungen anlegen.
2. Unter „Zusätzlich kopieren nach“ **SFTP-Server** wählen, Server, Port, Benutzer und auf Wunsch den Ordner eintragen.
3. Bei „Anmeldung“ das Passwort oder einen privaten Schlüssel ohne Kennwort eingeben und speichern.
4. **Jetzt sichern** drücken. Die Sicherung beginnt nach wenigen Sekunden. Unter „Stand“ stehen danach „Letzte geprüfte
   Sicherung“ und „Kopie auf dem SFTP-Server angekommen“.

Am Ziel wird nichts gelöscht: dort selbst aufräumen. Schlägt die Kopie fehl, erscheint ein roter Hinweis mit dem Grund.
Zum Zurückspielen den Ordner vom SFTP-Server herunterladen und wie unter „Auf einem neuen Server“ verwenden.

## 6. Der Schlüssel `SECRET_KEY`

`SECRET_KEY` verschlüsselt gespeicherte Zugangsdaten, auch die des SFTP-Ziels. Er ist **in keiner Sicherung enthalten**.
Er gehört in den Passwortmanager (Datei `labhub_secret_key` aus Schritt 1). Er wird nie ersetzt. Nicht mehr zur Hand?
Auf einem Knoten, auf dem das Backend läuft, zeigt ihn:

```
docker exec $(docker ps -qf label=com.docker.swarm.service.name=labhub_backend | head -n 1) sh -c 'cat "$SECRET_KEY_FILE"'; echo
```
