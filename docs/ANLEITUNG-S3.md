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

In `.env`:

```
OBJECT_STORE=s3
S3_ENDPOINT=https://s3.example.org
S3_BUCKET=labhub
S3_REGION=            # leer = us-east-1; Garage: meist garage
```

**Swarm:** Zugangsdaten als Docker-Secrets anlegen (Wert per Tastatur, danach Strg-D, ohne Zeilenumbruch), dann ausrollen:

```
printf '%s' 'ZUGANGSSCHLUESSEL' | docker secret create labhub_s3_access_key -
printf '%s' 'GEHEIMER_SCHLUESSEL' | docker secret create labhub_s3_secret_key -
deploy/swarm/update.sh --force
```

Andere Namen (z. B. nach einem Schlüsselwechsel): `S3_ACCESS_KEY_SECRET` und `S3_SECRET_KEY_SECRET` in `.env`.

**Compose (ein Host):** beide Werte in `deploy/compose/secrets/lh_s3_access_key` und `lh_s3_secret_key` schreiben (Rechte wie bei den
anderen Secrets) und `compose.s3.yaml` dazunehmen:

```
docker compose --env-file .env -f deploy/compose/compose.yaml -f deploy/compose/compose.s3.yaml up -d
```

`deploy/update.sh` nimmt `compose.s3.yaml` bei `OBJECT_STORE=s3` selbst dazu.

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
