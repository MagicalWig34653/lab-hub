# Kurzanleitung: LAB hub im Swarm einrichten (Datenbank auf festem Knoten)

Alles hier kommt aus dem Branch `deploy`; Quellcode oder ein Build sind nicht nötig. Die Dateien liegen in der Datenbank
(`db`), ein S3-Speicher ist nicht nötig. Dieser Weg wurde am 30.12.2026 in einem Wegwerf-Swarm aus zwei Knoten durchgespielt.
Hintergrund und Sonderfälle: [DEPLOYMENT.md](DEPLOYMENT.md).

## Vorher bereitlegen

- Ein Swarm-Manager mit `git`, `curl`, `openssl` und Bash ab Version 4.4. Gibt es noch keinen Swarm, legt das Skript ihn an.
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
| Dateien speichern in | **`db` eintippen.** Nicht nur Enter drücken: vorgeschlagen ist `fs` |
| PostgreSQL im Stack betreiben | `true` |
| Knoten für die Datenbank | einer aus der angezeigten Liste; dort bleiben die Daten |
| Ziel der Sicherungen | der Pfad auf dem Datenbank-Knoten, z. B. `/srv/labhub-backups` |

Bei allen anderen Fragen genügt Enter. Die letzte, „Mit diesen Einstellungen fortfahren?“, mit `j` beantworten.

Wer einen S3-Speicher nutzen will, antwortet bei „Dateien speichern in“ mit `s3` und gibt danach Adresse, Bucket, Region und
beide Schlüssel an. Vorbereitung: [ANLEITUNG-S3.md](ANLEITUNG-S3.md).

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

### Den Reverse Proxy eintragen (`TRUSTED_PROXIES`)

Ohne diesen Eintrag hält LAB hub alle Besucher für denselben: Die Begrenzung der Anmeldeversuche trifft dann alle gemeinsam.
Hinter Port 8080 sieht die Anwendung nicht die Adresse des Proxys, sondern eine aus dem Netz `ingress` des Swarms. Dieses Netz
wird eingetragen:

```
docker network inspect ingress --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}'
deploy/swarm/settings.sh --set TRUSTED_PROXIES=10.0.0.0/24    # die Ausgabe von oben einsetzen
deploy/swarm/update.sh --force
```

- Erlaubt sind nur IP-Adressen und Netze, mehrere durch Komma getrennt. **Keine Rechnernamen:** `settings.sh` nimmt sie an,
  die Anwendung startet damit aber nicht.
- Port 8080 darf nur der Proxy erreichen (Firewall vor den Servern). Sonst kann jeder eine falsche Besucheradresse mitschicken.
- Der Proxy muss die Adresse des Besuchers in `X-Forwarded-For` setzen oder anhängen.

Nur ein Rechner, ohne Swarm (Compose)? Dann gilt [DEPLOYMENT.md](DEPLOYMENT.md), Abschnitt 6; das Token erzeugt man dort selbst.

### Weitere Personen

1. **Einstellungen → Nutzer → Nutzer hinzufügen:** Name eintragen, Link erzeugen und weitergeben. Der Link gilt 7 Tage und nur
   einmal. Die Person wählt damit ihre Kennung und legt ihren Passkey an.
2. Ohne Firma bietet ihr die Startseite an, eine eigene anzulegen. Sie ist dann ihr einziger Inhaber; der Betreiber sieht davon
   nur die Anzahl ihrer Firmen. Das lässt sich je Person abschalten.
3. In eine vorhandene Firma lädt deren Inhaber unter **Einstellungen → Mitglieder** ein: mit der Kennung, wenn es das Konto schon
   gibt, sonst mit dem Link.
4. Gerät verloren? **Nutzer → ••• → Neuen Anmelde-Link erzeugen**. Alle Sitzungen und Apps der Person enden, die Person sieht den
   Vorgang unter **Passkeys und Recovery**. Sperren, Überall abmelden, Betreiberrecht und Löschen stehen im selben Menü.

### Zweite Firma und Kunden

1. **Einstellungen → Firmen:** Namen eintragen, anlegen, „Inhaber einladen“ und den Link weitergeben. Hat die Person schon ein
   Konto, trägst du dort ihre Kennung ein. Danach kann der Betreiber die Firma verlassen und sieht nichts mehr von ihr.
2. Der Inhaber schaltet unter **Einstellungen → Module** das Modul **invoice** (Rechnungen) ein. Seine Seiten stehen danach
   im Menü unter „Rechnungen“.
3. **Kunden → Aus Totals übernehmen:** Totals beenden, die Totals-Datenbank im Finder mit der rechten Maustaste komprimieren und die
   ZIP-Datei wählen. Vorschau ansehen, übernehmen. Beim Wiederholen kommt nur Neues dazu. Alte Belege bleiben in Totals.
   Die Artikel stehen danach unter **Artikel**; dort lassen sie sich suchen, ändern und löschen, und beim Schreiben eines Belegs
   mit „Artikel einfügen“ übernehmen. Was du hier löschst, kommt beim Wiederholen nicht zurück.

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
deploy/swarm/move-db.sh KNOTEN                  # Datenbank auf anderen Knoten umziehen
```

Mit `db` ziehen die Dateien mit der Datenbank um. Ein Verzeichnis für die Sicherungen (wie oben) muss vorher auch auf dem neuen
Knoten angelegt sein.

Nur mit `s3` verlangt `move-db.sh` zusätzlich `--files-shared`, weil ältere Dateien im Volume liegen könnten. Wer von Anfang an
S3 benutzt, hat dort keine und kann den Schalter angeben.

## 4. Sicherung zurückspielen

Gesichert wird die Datenbank, jeden Tag, jedes Mal mit Probe-Wiederherstellung. **Mit `db` stecken alle Dateien darin**
(hochgeladene Dokumente und erzeugte PDFs); getrennt ist nur der [`SECRET_KEY`](#6-der-schlüssel-secret_key) aufzuheben. Unter
**Einstellungen → Sicherung** muss dafür bei „Was wird gesichert?“ der Haken bei **Dateien** bleiben (so ist es voreingestellt).

Nur mit `s3`: **Der S3-Bucket gehört nicht zur Sicherung.** Ihn am S3-Server sichern (Versionierung oder Spiegelung).

**Im laufenden Betrieb** (Daten versehentlich geändert):

```
deploy/swarm/restore.sh --list
deploy/swarm/restore.sh 2026-12-31_020000
```

Das Skript sichert zuerst den jetzigen Stand, prüft die Sicherung, spielt sie in eine frische Datenbank und schaltet erst dann
um. Geht vorher etwas schief, läuft der alte Stand weiter. Alles, was nach der Sicherung eingegeben wurde, fehlt danach.

**Auf einem neuen Server** (der alte ist verloren):

1. Den Ordner der Sicherung auf den neuen Datenbank-Knoten kopieren, z. B. nach `/srv/labhub-backups/2026-12-31_020000`.
2. Einrichten wie in Schritt 1 (wieder `db`; bei `s3` mit demselben Bucket), mit derselben Domain, aber mit dem alten Schlüssel:
   `SETUP_SECRET_KEY_FILE=/pfad/zum/labhub_secret_key deploy/swarm/setup.sh`
3. `deploy/swarm/restore.sh 2026-12-31_020000`. Danach mit den bisherigen Passkeys anmelden.
4. `TRUSTED_PROXIES` wie in Schritt 1 neu eintragen.

**Nach dem Zurückspielen** (beide Wege) kann unter **Einstellungen → Sicherung** noch „Sicherung läuft…“ stehen, und
„Jetzt sichern“ ist grau. Die Anzeige stammt aus dem alten Stand. Dieser Befehl behebt sie (sonst verschwindet sie nach
spätestens 6 Stunden):

```
docker service update --force labhub_backup
```

## 5. Kopie außer Haus (SFTP) und „Jetzt sichern“

Die Sicherungen aus Schritt 4 liegen zuerst nur auf dem Datenbank-Knoten. Geht er verloren, sind auch sie weg. Die Kopie an
ein zweites Ziel stellt der Betreiber im Browser ein, unter **Einstellungen → Sicherung**:

1. Am SFTP-Server einen eigenen Benutzer nur für diese Sicherungen anlegen.
2. Unter „Zusätzlich kopieren nach“ **SFTP-Server** wählen, Server, Port, Benutzer und auf Wunsch den Ordner eintragen.
3. Bei „Anmeldung“ das Passwort oder einen privaten Schlüssel ohne Kennwort eingeben und speichern.
4. **Jetzt sichern** drücken. Die Sicherung beginnt nach wenigen Sekunden. Unter „Stand“ stehen danach „Letzte geprüfte
   Sicherung“ und „Kopie auf dem SFTP-Server angekommen“.

Solange kein Repository eingerichtet ist (siehe `DEPLOYMENT.md`, „Repository am Ziel“), wird am Ziel nichts gelöscht: dort selbst
aufräumen. Schlägt die Kopie fehl, erscheint ein roter Hinweis mit dem Grund.
Zum Zurückspielen den Ordner vom SFTP-Server herunterladen und wie unter „Auf einem neuen Server“ verwenden.

## 6. Der Schlüssel `SECRET_KEY`

`SECRET_KEY` verschlüsselt gespeicherte Zugangsdaten, auch die des SFTP-Ziels. Er ist **in keiner Sicherung enthalten**.
Er gehört in den Passwortmanager (Datei `labhub_secret_key` aus Schritt 1). Er wird nie ersetzt. Nicht mehr zur Hand?
Auf einem Knoten, auf dem das Backend läuft, zeigt ihn:

```
docker exec $(docker ps -qf label=com.docker.swarm.service.name=labhub_backend | head -n 1) sh -c 'cat "$SECRET_KEY_FILE"'; echo
```
