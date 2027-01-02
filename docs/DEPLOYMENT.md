# Deployment (WP-ST8)

LAB hub läuft als Docker-Swarm-Stack (Hauptweg) oder als Compose-Projekt auf einem einzelnen Host. Betreiber brauchen keinen
Quellcode: Der Branch `deploy` enthält nur Stack-Dateien, Skripte und Betriebsdoku, die Images kommen fertig aus der
GitHub Container Registry. Dieselbe Kette wie bei Timetrack: Workflows `docker`, `release`, `deploy-branch`.

## Wo die Einstellungen liegen

Alle Einstellungen stehen in `.env` im Projektordner (Vorlage `.env.example`), für Swarm und Compose. Installationen mit
`deploy/swarm/stack.env` oder `deploy/.env` laufen **eine Version lang** weiter; jedes Skript nennt dann den Befehl zum
Umziehen (`mv <alte Datei> <Projektordner>/.env`). Die Skripte verschieben nichts von selbst.

## 1. Bausteine

| Teil | Wo | Was |
| --- | --- | --- |
| Images | `ghcr.io/magicalwig34653/lab-hub:<tag>` und `…:<tag>-worker` | Multi-Arch (linux/amd64, linux/arm64), Workflow `docker` |
| Tags | main: `:sha-<kurz>`, `:latest`; Tag `v1.2.3`: `:1.2.3`, `:1.2`, `:sha-<kurz>`, `:latest` | Vorabversionen (`v1.2.3-rc.1`) ohne `:1.2`/`:latest` |
| Branch `deploy` | `scripts/sync-deploy-branch.sh`, Workflow `deploy-branch` | bei jeder Änderung an `deploy/**`, `scripts/swarm-deploy.sh` oder dieser Doku auf main neu geschrieben |
| Release | Workflow `release` bei Tag `v*` | CI, dann GitHub-Release mit Quellcode (AGPL), OpenAPI, Lizenztexte und Paketlisten aus den Images, Deploy-Paket, SHA256SUMS; ein von Hand angelegtes Release oder ein Entwurf zum Tag bleibt (Titel, Notizen), die Dateien und der Notizkopf kommen dazu |
| Einrichtung | `deploy/swarm/setup.sh` | fragt alles ab, erzeugt Secrets, schreibt `.env` im Projektordner, startet (Migration vor dem Rollout) |
| Einstellungen | `deploy/swarm/settings.sh` | ansehen, prüfen, ändern (Menü oder Kommandozeile), Secrets austauschen; zeigt nie einen Wert |
| Update | `git pull --ff-only`, dann `deploy/swarm/update.sh` | sucht den neuesten Tag, zeigt was neu ist, Migration, dann rollierend Backend und Worker |
| Vorlage | `.env.example` | alle Einstellungen mit Erklärung (Swarm und Compose) |

Aufbau, Befehle und Optionen sind dieselben wie bei Todolino; Abweichungen stehen begründet im Kopf der jeweiligen Datei.

Jedes Image läuft vor dem Push auf seiner Architektur durch `scripts/deploy-smoke.sh`: Ersteinrichtung in einem frischen Verzeichnis
mit dem Inhalt des Branches `deploy`, Einstellungen, Sicherung samt Test-Wiederherstellung, unterbrechungsfreies Update, Updates mit
fehlerhaftem Backend und mit fehlerhaftem Worker (beide Dienste und `.env` stehen danach wieder auf dem alten Stand), Übernahme
einer Installation der früheren Skripte (Daten und Secrets bleiben) und Compose. Pull Requests bauen und prüfen nur.

## 2. Swarm einrichten (Hauptweg)

Kurz und in der richtigen Reihenfolge: [ANLEITUNG-SWARM-START.md](ANLEITUNG-SWARM-START.md).

Voraussetzungen: Docker (das Skript bietet `docker swarm init` an), `openssl`, `curl`, Bash 4.4 oder neuer, ein Reverse Proxy mit TLS.

```
git clone --branch deploy --single-branch --depth 1 https://github.com/MagicalWig34653/lab-hub.git lab-hub-deploy
cd lab-hub-deploy
deploy/swarm/setup.sh --save-generated ~/labhub-secrets
```

Optionen: `--env-file`, `--answers-file`, `--non-interactive`, `--reconfigure`, `--stack`, `--tag`, `--swarm-init`, `--skip-checks`,
`--no-deploy`, `--dry-run`, `--yes` (siehe `--help`). Alle Antworten haben Standardwerte (Domain `localhost`, Port 8080,
2 Backend-Repliken, 1 Worker, PostgreSQL im Stack, Dateien im Volume).

- **Secrets:** nur Passwörter und Schlüssel: `<stack>_db_password`, `<stack>_secret_key` (AES-256-GCM für Mail-Passwörter und
  Import-Tokens) und `<stack>_setup_token`. Alles andere steht lesbar in `.env` (Modus 600).
  `--save-generated` legt eine Kopie (0600) ab: in den Passwortmanager übernehmen, dann löschen. Docker zeigt Secrets nie wieder an,
  und **ohne den Schlüssel `<stack>_secret_key` sind verschlüsselte Zugangsdaten nach einem Restore unlesbar.**
  Ohne `--save-generated` eingerichtet? Solange der Stack läuft, zeigt dieser Befehl den Schlüssel (Stack-Name `labhub`):
  `docker exec $(docker ps -qf label=com.docker.swarm.service.name=labhub_backend | head -n 1) sh -c 'cat "$SECRET_KEY_FILE"'; echo`
- **Datenbank:** `DB_IN_STACK=true` (Standard) startet PostgreSQL im Stack, fest auf einem Knoten. Das Skript zeigt die
  Knoten und fragt nach dem gewünschten (ohne Fragen: `DB_NODE=<Hostname>`, sonst der eigene) und setzt das Label `labhub-db=true` auf
  genau diesen. Eine laufende Datenbank zieht nur `move-db.sh` um (Abschnitt 4). Mit `false` zeigt `DB_HOST` auf eine externe PostgreSQL 17.
  Die Verbindung zur Datenbank ist **ohne TLS** (keine Einstellung): eine externe PostgreSQL muss unverschlüsselte Verbindungen
  annehmen und gehört in ein eigenes, nicht öffentliches Netz. Wer bisher `DB_TLS=require` hatte, muss das vor dem Update an der
  Datenbank umstellen; die Zeile wird beim Update mit Warnung entfernt.
- **Netz:** eigenes Overlay-Netz `<stack>_labhub`. Das Backend veröffentlicht `BACKEND_PORT` über das Routing-Mesh auf jedem Knoten;
  den Port per Firewall nur für den Reverse Proxy öffnen und `TRUSTED_PROXIES` auf das Subnetz des Ingress-Netzes setzen
  (`docker network inspect ingress --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}'`), sonst teilen sich alle Clients einen
  Zähler im Rate-Limit.
- **Healthchecks:** Backend `GET /ready` (503, bis das Schema passt); Swarm nimmt eine neue Replik erst bei grünem Healthcheck in Betrieb.

Erstes Konto (Betreiber): Die Einrichtung zeigt das Einrichtungs-Token einmal an; im Browser `<Adresse>/setup` öffnen und dort eingeben.
Ein neues setzt man mit `openssl rand -hex 24 | tee /dev/stderr | deploy/swarm/settings.sh --secret SETUP_TOKEN` (zeigt es dabei an), danach `deploy/swarm/update.sh --force`.

## 3. Einstellungen ändern

```
deploy/swarm/settings.sh                     # Menü (whiptail oder dialog)
deploy/swarm/settings.sh --list              # alle Variablen mit Wert, Default und Quelle
deploy/swarm/settings.sh --info TRUSTED_PROXIES
deploy/swarm/settings.sh --set TRUSTED_PROXIES=10.0.0.0/24 --set DMS_MAIL_HOST_ALLOWLIST=imap.example.org
deploy/swarm/settings.sh --check
deploy/swarm/update.sh --force               # Änderungen ausrollen (--set rollt nie selbst aus)
```

- Passwörter und Schlüssel kommen nie in die Datei, sondern per `--secret NAME` (Wert über die Tastatur oder stdin) in ein Docker-Secret.
  Ein vorhandenes Secret wird durch eines mit neuem Namen (`…_v2`) ersetzt; das alte entfernt `update.sh` nach geglücktem Rollout.
  Beim Datenbank-Passwort vorher die Rolle in PostgreSQL ändern. `SECRET_KEY` wird nie ersetzt, sonst wären gespeicherte
  Zugangsdaten unlesbar.
- Vor jeder Änderung entsteht eine Sicherung `.env.bak.<Zeitstempel>`.
- Mail-Abruf (IMAP): Quellen und ihre Passwörter legt man in der Anwendung an; über `settings.sh` laufen nur die Betriebsgrenzen
  (`DMS_MAIL_HOST_ALLOWLIST`, `DMS_MAIL_PORT_ALLOWLIST`, `DMS_MAIL_TLS_VERIFY`, `DMS_MAIL_CA_PATH`, `DMS_ALLOW_INTERNAL_TARGETS`).
- Geräte im eigenen Netz erreicht der Hub ab Werk, für Mail-Abruf, Import und Webhooks (dort auch per `http`). Sperren: `DMS_ALLOW_INTERNAL_TARGETS=false` und
  `WEBHOOK_ALLOW_INTERNAL_TARGETS=false`; empfohlen, wenn fremde Firmen den Hub mitnutzen. Einzelheiten: `deploy/README.md`.

## 4. Update und Rollback

```
git pull --ff-only                     # immer zuerst: neue Skripte holen
deploy/swarm/update.sh                 # neueste Version (Tag zu :latest), zeigt vorher was neu ist
deploy/swarm/update.sh --dry-run       # nur ansehen
deploy/swarm/update.sh --force         # auch ohne neue Version neu ausrollen
deploy/swarm/update.sh --tag sha-abc1234   # bestimmte Version
deploy/swarm/update.sh --rollback      # zurück auf den Tag von vor dem letzten Update
```

Ablauf: neuesten Tag suchen, was ist neu, Sicherungsfrage (`--yes` überspringt sie), Sperre gegen gleichzeitige Deploys, Migration
mit dem neuen Image, dann Backend rollierend (start-first) und Worker, zum Schluss die Abfrage von `/ready`.

- **Neue Version startet nicht** (Version nicht ladbar, Migration fehlgeschlagen, Backend oder Worker bricht ab): Das Skript stellt beide Dienste und `.env` auf den Stand von vorher und
  endet mit Fehler (Exit 1). Änderungen der Datenbank-Migration bleiben; der alte Stand läuft damit weiter. Klappt das Zurückstellen
  nicht, nennt das Skript den Befehl für den betroffenen Dienst.
- **Ausgerollt, aber `/ready` meldet nicht bereit** (Exit 2): Es wird nichts zurückgestellt; die Meldung nennt den Befehl für die
  Logs und für den Rückweg.

Migrationen sind Expand/Contract, damit alte und neue Repliken gleichzeitig laufen können (ADR 0003).

**Zurück auf eine ältere Version** (Swarm: `update.sh --rollback`; Compose: `deploy/update.sh --image <altes Image>`): Die Skripte
bleiben auf dem neuen Stand. Kennt die ältere Version eine Job-Art noch nicht (z. B. `webhook.deliver`), startet der Worker ohne sie
und schreibt das ins Log. Aufträge dieser Art bleiben liegen und laufen nach dem nächsten Update weiter.

### Sicherung

**Von selbst (Datenbank im Stack):** Der Dienst `<stack>_backup` sichert alle `BACKUP_INTERVAL_HOURS` (24) Datenbank und Dateien,
spielt jede Sicherung zur Probe in eine Wegwerf-Datenbank zurück und behält die letzten `BACKUP_KEEP` (14) geprüften (mit
Repository am Ziel genau eine, siehe unten). `BACKUP_INTERVAL_HOURS` und `BACKUP_KEEP` sind nur Anfangswerte: in der Anwendung
gespeicherte Werte gelten ohne Neustart. Kein Cron, nichts
von Hand. Ziel ist `BACKUP_TARGET`: Standard ist das Volume `<stack>_labhub-backups` auf dem Datenbank-Knoten, möglich ist auch ein
absoluter Host-Pfad; er wird beim Deploy auf dem Datenbank-Knoten angelegt, falls er fehlt (ein Netzlaufwerk muss dort eingehängt
sein). Alle drei Werte fragt `setup.sh` ab, ändern mit `settings.sh`, danach `update.sh --force`; `BACKUP_ENABLED=false`
schaltet den Dienst ab. Ein Ziel auf derselben Platte schützt nicht vor deren Ausfall: dafür einen NFS-Pfad oder eine zweite Platte nehmen.

```
docker service logs labhub_backup --tail 20     # "Sicherung geprüft: …" oder FEHLER
docker volume inspect labhub_labhub-backups --format '{{.Mountpoint}}'   # dort liegen die Ordner <Datum_Uhrzeit>
```

**Fehlerfall:** Die App zeigt dem Betreiber (erster Nutzer) auf jeder Seite einen roten Hinweis, wenn der letzte Versuch gescheitert ist
(Sicherung oder Test-Restore) oder seit mehr als zwei Abständen (plus 1 h) keine geprüfte Sicherung entstand; dazu meldet der Dienst
seinen Stand in die Tabelle `backup_status`. Eine E-Mail gibt es nicht. Der unbrauchbare Stand bleibt als
`<Datum_Uhrzeit>.ungeprueft` liegen, die geprüften bleiben unangetastet, und der Dienst versucht es nach 15 Minuten erneut.
Startet der Dienst nach einem Deploy nicht, sagen `setup.sh` und `update.sh` das und enden mit Exit 3. `update.sh` verlangt eine
Handsicherung nur, wenn der Dienst nicht läuft oder die letzte Sicherung gescheitert ist.
Bei `OBJECT_STORE=fs` und mehreren Knoten muss der Dateispeicher geteilt sein (Abschnitt 5), sonst sieht der Dienst nicht alle Dateien.

**Freier Platz:** Vor jeder Sicherung (geplant, „Jetzt sichern“, vor Upgrade und Umzug) und vor jedem Zurückspielen wird gemessen, ob
der Platz am Sicherungsziel und auf der Platte der Datenbank reicht. Reicht er nicht, beginnt nichts, und die Anwendung wird auch nicht
angehalten. Der Hinweis in der App und die Meldung im Terminal nennen freien, nötigen und fehlenden Platz.
- Nötig am Ziel: 1,2 × Datenbank (mit Repository 2 ×, weil der Dump dann unkomprimiert ist) plus 2 × Dateien aus dem Volume (Kopie und Test-Restore). Auf der Platte der Datenbank: einmal die
  Datenbank für den Test-Restore plus Journal (höchstens `max_wal_size`, 1 GB). Je Platte bleiben zusätzlich 1 GB frei. Liegt beides auf
  einer Platte, zählt die Summe. In der App abgewählte Inhalte zählen nicht mit.
- Der Dienst misst außerdem stündlich und warnt in der App, bevor es zu eng wird.
- Mit freiem Platz läuft es von selbst weiter, spätestens nach 15 Minuten, auch wenn gerade keine Sicherung fällig ist. Ein kleineres `BACKUP_KEEP` räumt vor der Prüfung auf.
- `restore.sh` und `backup.sh` enden bei zu wenig Platz mit Exit 28. `deploy/restore.sh VERZEICHNIS --space-only` prüft nur.
- Bei einer externen Datenbank ohne Superuser ist deren Platte nicht messbar; dann steht ein Hinweis im Protokoll und nur das Ziel zählt.

Ein abgebrochener Lauf räumt Prüf-Datenbank, `.neu` und `.work` sofort weg, nach einem harten Abbruch (Stromausfall) beim nächsten Start
des Dienstes.

**In der App** (Einstellungen → Sicherung, nur der Betreiber):

- **Jetzt sichern:** der Dienst `<stack>_backup` beginnt nach wenigen Sekunden, mit Test-Restore wie sonst.
- **Inhalt:** Rechnungen, Dokumente und Dateien lassen sich abwählen; die Grunddaten (Konten, Firmen, Kontakte, Einstellungen)
  sind immer dabei. Abgewählte Tabellen bleiben leer erhalten. Die Wahl gilt für die Sicherungen des Dienstes, nicht für die
  Sicherung vor einem Datenbank-Upgrade oder Umzug und nicht für `deploy/backup.sh` von Hand (dort `--without`).
- **Ziel:** SFTP oder S3. Der Dienst `<stack>_backup-upload` (App-Image) kopiert jede geprüfte Sicherung dorthin, je Sicherung
  in einen Ordner `<Datum_Uhrzeit>`; `manifest.sha256` und `manifest.hash` kommen zuletzt, erst damit ist die Kopie vollständig.
  Ohne bestätigtes Repository wird am Ziel nichts gelöscht: dort selbst aufräumen (Lebenszyklus-Regel oder Cron). Ein Fehlschlag
  erscheint als roter Hinweis, der nächste Versuch folgt nach 15 Minuten oder gleich nach dem Speichern.
- **Zugangsdaten** liegen verschlüsselt in der Datenbank (`SECRET_KEY`) und werden nie wieder angezeigt. Ändert sich Server oder
  Benutzer, müssen sie neu eingegeben werden. Bei SFTP merkt sich der Hub beim ersten Mal den Schlüssel des Servers und bricht
  ab, wenn er sich ändert (Server erneut eintragen, wenn die Änderung gewollt ist).
- **Vom Ziel zurückholen:** den Ordner mit einem eigenen Programm (sftp, S3-Werkzeug) herunterladen, dann
  `deploy/restore.sh <Ordner> --verify-only` und wie unten wiederherstellen.
- Wer als Betreiber angemeldet ist, kann die ganze Datenbank an das eingetragene Ziel schicken lassen. Jede Änderung steht im
  Protokoll (`backup.settings.update`, `backup.run.request`).

**Repository am Ziel (restic)**, bisher nur über die Schnittstelle (`/api/v1/system/backup/…`), die Seite dazu folgt:

- Einrichten: Ziel speichern, `POST repository` erzeugt das Passwort, `POST repository/confirm` mit diesem Passwort bestätigt, dass
  es **getrennt gesichert** ist. Die gespeicherte Fassung liegt in der gesicherten Datenbank und hilft bei einem Totalverlust
  nicht. Ohne Passwort sind die Kopien wertlos.
- Danach ist jede Kopie ein Stand im Ordner `lab-hub-repository` unter dem eingestellten Ordner, verschlüsselt und nur mit den
  Änderungen. Frühere einfache Kopien bleiben unberührt liegen.
- Auf dem Server liegt dann **genau eine** Sicherung. Die alte wird vor der nächsten erst gelöscht, wenn `backup-upload` bestätigt,
  dass ihre Kopie am Ziel liegt. Antwortet das Ziel nicht, bleibt sie, und eine neue entsteht nur, wenn Platz für beide ist.
  Sicherungen vor Upgrade, Umzug und Zurückspielen löschen nichts.
- Aufbewahrung am Ziel: Vorgabe **nie löschen**. Gestaffelt (alles der letzten Tage, dann eine pro Tag, dann eine pro Monat) nur
  nach Bestätigung (`POST retention/preview` nennt vorher die Zahl). Entfernt wird nur, was diese Installation angelegt hat;
  jede Entfernung steht im Protokoll (`backup.copy.remove`).
- Geht die Uhr hinter der neuesten Sicherung nach, wird nichts gesichert, kopiert oder gelöscht. Liegt die neueste Kopie am Ziel
  ungewöhnlich lange zurück (länger als „alles behalten“, mindestens 7 Tage; auch bei vorgehender Uhr oder langer Pause), schaltet
  sich die Aufbewahrung auf „nie löschen“, bis sie neu bestätigt wird.
- Nach dem Zurückspielen steht die Aufbewahrung ebenfalls auf „nie löschen“, und die Installation bekommt eine neue Kennung: eine
  zweite Installation aus derselben Sicherung löscht nichts. Frühere Stände bleiben unter der alten Kennung liegen.
- Solange noch keine Kopie angekommen ist, bleiben auf dem Server höchstens so viele Sicherungen wie eingestellt.
- Wer die Zugangsdaten des Ziels hat, kann das Repository löschen. Dagegen helfen Schnappschüsse der Storage Box bzw.
  Versionierung oder Object Lock beim S3-Anbieter.
- **Zurückholen ohne laufende Anwendung:**
  `deploy/restore-from-target.sh --repository sftp:benutzer@server:ordner/lab-hub-repository --password-file pw --ssh-key schluessel --out zurueck`
  (S3: `--repository s3:https://endpunkt/bucket/praefix/lab-hub-repository`, Zugang in `AWS_ACCESS_KEY_ID`,
  `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`), danach `deploy/restore.sh zurueck --verify-only` und wie gewohnt.

**Von Hand** (jederzeit zusätzlich, auch mit externer Datenbank):

```
deploy/backup.sh                                        # Datenbank und Dateien nach ~/labhub-backups/<Datum_Uhrzeit>/
deploy/restore.sh ~/labhub-backups/<Datum_Uhrzeit> --verify-only    # Test-Wiederherstellung, ändert nichts Bestehendes
```

Beides liest Stack und Datenbank selbst aus `.env` bzw. (vor der Übernahme) der alten `deploy/.env` und läuft auf dem Knoten,
auf dem die Datenbank liegt. Der Schlüssel `SECRET_KEY` ist bewusst nicht dabei; `backup.sh` nennt am Ende den Befehl, der ihn anzeigt.
Wiederherstellen in eine eigene neue Datenbank und alle Optionen: `deploy/README.md`.

**Zurückspielen in den laufenden Stack** (Datenbank im Stack), von einem Manager aus, egal auf welchem Knoten die Datenbank liegt:

```
deploy/swarm/restore.sh --list                 # geprüfte Sicherungen in BACKUP_TARGET
deploy/swarm/restore.sh <Datum_Uhrzeit>        # oder ein absoluter Pfad auf dem Datenbank-Knoten
```

Reihenfolge: Anwendung anhalten, jetzigen Stand sichern (`--skip-backup` nur, wenn er kaputt oder leer ist), Prüfsummen der Sicherung
prüfen, in ein neues Volume einspielen, umschalten, Migration, Start. Bei einem Fehler vor dem Umschalten läuft der alte Stand weiter.
Dateien im Volume werden nur ergänzt, nie gelöscht; der S3-Bucket gehört nicht zur Sicherung. Das Image darf nicht älter sein als die
Version, aus der die Sicherung stammt.

### Datenbank: Speicher, neue Hauptversion, anderer Knoten

Alles nur mit PostgreSQL im Stack; eine externe Datenbank pflegt ihr Betreiber.

- **Speicher:** `DB_MEMORY_LIMIT=auto` (Standard) richtet die Grenze nach dem Bestand: unter 1 GB 1G, unter 4 GB 2G, unter 16 GB 4G,
  sonst 8G, höchstens der halbe Arbeitsspeicher des Knotens. Gemessen wird bei jedem `update.sh`. Ein fester Wert wie `3G` gilt statt dessen.
- **Neue Hauptversion:** `update.sh` hebt sie selbst an, wenn der Stand der Skripte eine neuere vorsieht (`--pg-major N` erzwingt sie):
  Anwendung anhalten, Sicherung mit Test-Restore, Dump und Restore in ein neues Volume, Vergleich der Zeilenzahl je Tabelle, umschalten.
  Scheitert etwas, läuft der alte Stand weiter. `--dry-run` sagt vorher, ob ein Upgrade ansteht.
- **Anderer Knoten:** `deploy/swarm/move-db.sh KNOTEN` (bei Dateien im Volume, `OBJECT_STORE=fs`, mit `--files-shared` und nur, wenn
  jeder Knoten dieselben Dateien sieht) macht dasselbe auf den Zielknoten und setzt das Label `labhub-db` um. Das
  Sicherungs-Volume zieht nicht mit; auf dem neuen Knoten beginnt ein neues.
- **Abbruch:** Bei Fehler, Strg-C oder getrennter Verbindung stellt das Skript den alten Stand wieder her. Wurde es hart beendet
  (Stromausfall), steht `DB_SWITCH=<alter Knoten>` in `.env` und kein Deploy läuft, bis das geklärt ist: Label zurücksetzen
  (`docker node update --label-add labhub-db=true <Knoten>`, beim anderen Knoten `--label-rm labhub-db`), Zeile `DB_SWITCH` löschen,
  `update.sh --force`.
- **Rückweg und Aufräumen:** Das alte Volume bleibt liegen; die Meldung am Ende nennt den Befehl zum Löschen. lab-hub ist während
  Upgrade und Umzug nicht erreichbar.

### Installation mit den früheren Befehlen übernehmen (einmalig)

```
cd lab-hub-deploy && git pull --ff-only
deploy/backup.sh                       # vorher sichern (siehe oben)
deploy/swarm/update.sh                 # --dry-run zeigt vorher nur, was passieren würde
```

`update.sh` erkennt die alte `deploy/.env`, schreibt daraus `.env` im Projektordner, benutzt die vorhandenen Secrets `lh_db_password` und
`lh_secret_key` weiter und legt für das Einrichtungs-Token ein Secret an. `deploy/.env` bleibt unverändert liegen. Die Datenbank
startet dabei einmal neu (wenige Sekunden nicht erreichbar). Die alten Befehle `deploy/update.sh`, `deploy/settings.sh` und
`deploy/setup.sh` rufen mit einem Hinweis die neuen auf.

## 5. Objektspeicher und Volumes

| Volume | Dienste | Inhalt |
| --- | --- | --- |
| `labhub-objects` | backend, worker | Dateien bei `OBJECT_STORE=fs` (`/var/lib/lab-hub/objects`, UID 10001) |
| `labhub-db` | db (nur mit PostgreSQL im Stack oder Compose) | PostgreSQL-Daten, Knoten mit Label `labhub-db=true` |
| `labhub-consume`, `labhub-import` | worker | Konsumordner, Paperless-Export (nur lesend) |

Neue Installationen nutzen `OBJECT_STORE=fs` auf dem Volume `labhub-objects` (setup.sh schreibt es in `.env` bzw. `.env`). Ohne Eintrag gilt
weiter `db` (Dateien in PostgreSQL), damit ältere Installationen unverändert bleiben; ein Wechsel verschiebt keine Dateien.
`OBJECT_STORE_SOURCE` ersetzt das benannte Volume durch einen Host-Pfad (z. B. NFS-Mount).

**Wichtig für Swarm mit mehreren Knoten:** Ein benanntes Volume ist lokal je Knoten. Laufen Backend- oder Worker-Repliken auf mehr als einem
Knoten, sehen sie mit `fs` verschiedene Dateien. Dann braucht es ein geteiltes Volume (NFS, z. B. von TrueNAS, als `OBJECT_STORE_SOURCE`
oder als Volume mit NFS-Treiber) oder S3. Auf einem einzelnen Knoten ist `fs` ohne Weiteres richtig.

**Offene Entscheidung für Lino (F-ST8-1):** Objektspeicher für den Swarm-Betrieb mit mehreren Knoten:
1. `fs` auf NFS (TrueNAS) – vorhanden, keine Codeänderung; NFS wird zur gemeinsamen Abhängigkeit.
2. S3 (z. B. Garage) – sauberste Lösung für mehrere Knoten; `OBJECT_STORE=s3` ist gebaut ([ANLEITUNG-S3.md](ANLEITUNG-S3.md)), offen ist nur, welcher S3-Server im Cluster läuft.
3. `db` – Dateien in PostgreSQL; ohne geteiltes Volume, belastet aber Datenbank und Sicherung.

`deploy/backup.sh` sichert die Dateien mit (Abschnitt 4, „Sicherung“); bei `OBJECT_STORE=db` stecken sie im Datenbank-Dump, bei `s3` wird der Bucket getrennt gesichert.

## 6. Compose (ein Host)

Betriebsart 3 in `deploy/setup.sh`: gleiche Images und Einstellungen in `.env`, Secrets als Dateien in `deploy/compose/secrets/`
(0644 in einem 0700-Verzeichnis, weil die Container als UID 10001 laufen). `deploy/settings.sh` (`--show`, `--check`, `--set … --apply`,
`--setup-token new|off`) und `deploy/update.sh` (`--image repo:tag`; das Backend wird neu erstellt, kurze Unterbrechung).

Erstes Konto (Betreiber): `deploy/setup.sh` erzeugt hier kein Einrichtungs-Token. Nach der Einrichtung:

```
deploy/settings.sh --setup-token new --apply     # zeigt das Token an und startet damit
```

Dann im Browser `<Adresse>/setup` öffnen (die Adresse steht als `PUBLIC_URL` in `.env`), Token eingeben, Konto anlegen. Danach:

```
deploy/settings.sh --setup-token off --apply     # Token entfernen
```

## 7. Nach dem ersten Merge (einmalig, Repository-Besitzer)

- Workflow `deploy-branch` legt den Branch `deploy` beim ersten Lauf an (oder von Hand über „Run workflow“).
- GHCR: Das Paket `lab-hub` entsteht beim ersten Push des Workflows `docker`. Sichtbarkeit unter „Package settings“ auf **public** stellen,
  damit Betreiber ohne Anmeldung ziehen können; „Manage Actions access“ muss dem Repository `lab-hub` Schreibzugriff geben (Standard, wenn
  das Paket vom Workflow angelegt wird).
- Repository-Einstellung „Actions → Workflow permissions“: Die Workflows fordern ihre Rechte selbst an (Job-Ebene); nichts weiter nötig,
  solange die Organisation/der Account `packages: write` und `contents: write` für `GITHUB_TOKEN` nicht verbietet.
- Optional: Branch-Schutz für `deploy` (nur `github-actions[bot]` darf pushen).

## 8. Offene Punkte

- F-ST8-1 Objektspeicher für mehrere Knoten (siehe Abschnitt 5).
- Worker ohne Healthcheck (kein Port); Ausfälle zeigt `docker service ps <stack>_worker`.
