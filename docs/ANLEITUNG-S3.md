# Dokumente auf S3 speichern (`OBJECT_STORE=s3`)

lab-hub spricht die allgemeine S3-API (Signatur v4, Path-Style: `https://server/bucket/schlüssel`). Der S3-Server läuft
**außerhalb** des Stacks; lab-hub bringt keinen mit. Welcher Server im Cluster läuft, ist noch offen.

## Was sich ändert

- Neue Dateien gehen in den Bucket. **Ältere bleiben, wo sie sind** (PostgreSQL oder Volume) und bleiben lesbar. Es wird nichts verschoben.
- Darum das Volume `labhub-objects` behalten, wenn vorher `fs` lief. Bei mehreren Knoten muss es weiter auf jedem Knoten dieselben
  Dateien zeigen (NFS), solange dort alte Dateien liegen.
- Endgültiges Löschen (Aufbewahrungsfrist) entfernt die Datei aus allen Speichern.
- Zurück auf `db`/`fs` macht die inzwischen in S3 gelegten Dateien **unlesbar**. Erst wieder auf `s3` stellen, dann sind sie da.

## Voraussetzungen beim S3-Server

- Ein Bucket (lab-hub legt keinen an) und ein Zugangsschlüssel mit Lesen, Schreiben, Auflisten und Löschen nur auf diesem Bucket.
- Unterstützt: PUT, GET, HEAD, DELETE, ListObjectsV2, Multipart-Upload und serverseitiges Kopieren.
- Uhr von Server und lab-hub synchron (NTP).
- TLS (`https://`), sobald die Verbindung den Rechner oder ein abgeschottetes Netz verlässt.
- Eine Datei darf höchstens 5 GiB groß sein (Grenze des serverseitigen Kopierens).

## Einstellen

Beim Einrichten fragen die Skripte alles ab: bei „Dateien speichern in“ `s3` eingeben, dann Adresse, Bucket, Region und beide
Schlüssel (die Schlüssel werden beim Tippen nicht angezeigt).

**Swarm, neu einrichten:** `deploy/swarm/setup.sh`

**Swarm, bestehende Installation umstellen:**

```
deploy/swarm/settings.sh --set OBJECT_STORE=s3 --set S3_ENDPOINT=https://s3.example.org --set S3_BUCKET=labhub
deploy/swarm/settings.sh --secret S3_ACCESS_KEY     # Wert verdeckt eingeben
deploy/swarm/settings.sh --secret S3_SECRET_KEY
deploy/swarm/update.sh --force
```

Oder alles im Menü von `deploy/swarm/settings.sh` (Gruppe „Objektspeicher“, dann „Geheimnis“).

**Schlüssel wechseln (Swarm):** `--secret` erneut ausführen, dann `deploy/swarm/update.sh --force`. Es entsteht ein neues
Docker-Secret (`…_v2`), `.env` nennt dann dessen Namen, das alte wird nach dem Ausrollen entfernt.

**Compose (ein Host), neu einrichten:** `deploy/setup.sh`, Betriebsart 3. **Umstellen oder Schlüssel wechseln:**
`deploy/settings.sh` (fragt alles ab), danach `deploy/settings.sh --apply`. Ohne Fragen:

```
deploy/settings.sh --set OBJECT_STORE=s3 --set S3_ENDPOINT=https://s3.example.org --set S3_BUCKET=labhub \
  --secret S3_ACCESS_KEY --secret S3_SECRET_KEY --apply < schluessel.txt   # je Zeile ein Wert, Datei danach löschen
```

Die Schlüssel liegen dann in `deploy/compose/secrets/` (Verzeichnis nur für den Besitzer; die Dateien darin müssen für den
Nutzer im Container lesbar sein). Sie stehen nie in `.env`.

Fehlt eine Angabe, startet der Dienst nicht und nennt die fehlende Variable.

## Prüfen

Ein Dokument hochladen und wieder öffnen, dann ein altes öffnen. Im Bucket liegt die neue Datei unter
`<mandant>/<2 Zeichen>/<prüfsumme>`.

## Sicherung

`deploy/backup.sh` sichert Datenbank und die alten Dateien vom Volume, **nicht den Bucket**. Den Bucket getrennt sichern
(Versionierung oder Spiegelung am S3-Server). Datenbank zuerst, Bucket danach: so fehlt im Bucket nichts, was die Datenbank kennt.

## Lokal testen

```
eval "$(scripts/test-s3-server.sh start)"      # Garage auf 127.0.0.1:13900, nur Testdaten
cd backend && swift test --filter S3           # braucht zusätzlich die Test-Datenbank
scripts/test-s3-server.sh stop
```
