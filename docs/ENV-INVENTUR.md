# Inventur der Deploy-Variablen (Karte 42762D52)

Stand 2026-12-13. Quelle: `deploy/.env.example` (C, Compose) und `deploy/swarm/stack.env.example` (S, Swarm); seit dem 15.12. ist beides die eine `.env.example` in der Wurzel.
`PUBLIC_DOMAIN` steht zusätzlich in `config-extra.tsv` (Eingabe von `setup.sh`), in keiner der beiden Vorlagen.

Ergebnis (55 Variablen): bleibt in .env: 36, fest im Code: 12, ableitbar: 3, Oberfläche: 4 (umgesetzt, Karte 22D52A15), Altlast: 0.

- Regel: `.env`/`stack.env` nur für das, was vor dem Start feststehen muss; interne Stellschrauben stehen fest im Code, Ableitbares wird abgeleitet, Inhalte gehören in die Oberfläche.
- Altlast: keine; jede Variable wurde von Code, Stack-Datei oder Skript gelesen.
- Alte Zeilen der festen Werte: `update.sh` und `settings.sh` (beim Ändern) sowie die Übernahme melden den alten Wert, dass er nicht mehr gilt, und entfernen die Zeile; die Datei vorher bleibt als Sicherung liegen. Ein abweichender Wert wirkt danach nicht mehr. Trockenlauf, `--show` und `--check` schreiben nichts.

## Dokument-Einstellungen in der Oberfläche (Karte 22D52A15, umgesetzt)

`DMS_OCR_ENABLED`, `DMS_TENANT_QUOTA_BYTES`, `DMS_MAX_UPLOAD_BYTES` und `DMS_DEFAULT_RETENTION_YEARS` sind jetzt Einstellungen in der Datenbank (Migration `dms_051_settings`), nicht mehr Umgebungswerte.

- **Betreiber** (Konto mit Betreiberflag; Einstellungen > Module, Karte „Dokumente der Installation“, Route `/api/v1/operator/dms/settings`): Texterkennung für alle, Obergrenze der Dateigröße, Standard der Speichergrenze je Mandant (je Mandant überschreibbar), Standard der Aufbewahrung.
- **Mandant** (nur Eigentümer, Einstellungen > Dokumente, Berechtigung `dms.settings.manage`, lesen auch Buchhaltung): Aufbewahrungsjahre, Dateigröße bis zur Obergrenze, Texterkennung nur wenn der Betreiber sie erlaubt. Die Speichergrenze sieht der Mandant nur; sie ändert allein der Betreiber (422 `operator_only`).
- **Wirksamer Wert:** Mandantenwert, sonst Betreiberwert, sonst Standard im Code (OCR an, 100 MiB, 1 TiB, 10 Jahre). Dateigröße = der kleinere von Mandantenwert und Obergrenze. Texterkennung = Betreiber an und Mandant nicht aus.
- **Einmalige Übernahme, je Variable:** Bei der ersten Anfrage oder dem ersten Auftrag, der eine gesetzte, gültige Variable sieht (Backend oder Worker, wer zuerst kommt), wird sie in die Betreiberzeile geschrieben und im Log mit Namen und Wert gemeldet; die Oberfläche zeigt, was übernommen wurde. Je Variable entscheidet ein einzelnes `UPDATE ... WHERE NOT (Name = ANY(env_seen))`, genau ein Prozess gewinnt und warnt. Sieht ein Prozess eine Variable nicht (zum Beispiel weil ihm die Zeile im Stack fehlt), geht sie nicht verloren: der Prozess, der sie kennt, holt sie später nach. Eine Variable gilt als verarbeitet, sobald ein Prozess sie mit Wert gesehen hat; ist das Feld in der Oberfläche schon gesetzt, bleibt dieser Wert (Warnung im Log), und ein später in der Oberfläche zurückgesetztes Feld füllt sich nie wieder aus der Umgebung. `DMS_OCR_ENABLED` wird nur bei `false` übernommen (an ist der Standard). Leer, ungültig oder nicht gesetzt: nichts wird übernommen, die Zeile entsteht trotzdem. Danach haben die Zeilen in `.env`/`stack.env` keine Wirkung mehr (sie dürfen stehen bleiben; Bereinigung der Deploy-Skripte ist eine eigene Aufgabe). Backend und Worker bekommen in Compose und Swarm alle vier Variablen (Abnahme f-4fdf9c1a: dem Worker fehlte `DMS_MAX_UPLOAD_BYTES`).
- **Ohne Zwischenspeicher im Prozess** (ADR 0003): jede Anfrage und jeder Auftrag liest die Werte aus der Datenbank, zwei Instanzen sehen sofort denselben Stand.



## Startadresse

`/` liefert die Oberfläche (200, `index.html`; `PWAStaticTests`), die PWA leitet auf `/dashboard` und ohne Sitzung auf `/login`.
Browser-Test: `pwa/e2e-mock/auth.spec.ts` („start address without a path shows the sign-in page“).
Ausnahme mit Absicht: `PWA_ENABLED=false` liefert 404.

## Tabelle

| Variable | Gilt für | Einordnung | Begründung |
|---|---|---|---|
| `LABHUB_MODE` | C | fest im Code | Compose kennt nur Wert 3; 1 und 2 übernimmt `swarm/takeover.sh`. |
| `LABHUB_STACK` | C, S | bleibt in .env | Name des Stacks, Teil der Volume- und Dienstnamen. |
| `LABHUB_IMAGE` | C | bleibt in .env | Version pinnen; `update.sh` schreibt sie. |
| `LABHUB_WORKER_IMAGE` | C | ableitbar | Standard `<LABHUB_IMAGE>-worker` steht in `compose.yaml`; `setup.sh`/`update.sh` schreiben ihn zusätzlich aus. Nur für ein abweichendes Image nötig. |
| `LABHUB_IMAGE_TAG` | S | bleibt in .env | `update.sh` trägt den ausgerollten Stand ein. |
| `LABHUB_IMAGE_REPO` | S | bleibt in .env | Nur für ein eigenes Repository; sonst Standard. |
| `PUBLIC_URL` | C, S | bleibt in .env | Adresse der Installation, nur der Betreiber kennt sie. |
| `WEBAUTHN_RP_ID` | C, S | ableitbar | Ohne Zeile gilt der Host aus `PUBLIC_URL`; `--check` verlangt sie nicht. Nur für eine übergeordnete Domain setzen. Ein Wechsel des Hosts wird abgelehnt, solange er die Passkeys entwerten würde. |
| `BACKEND_REPLICAS` | C, S | fest im Code | 2 im Swarm (rollierendes Update), 1 in Compose; `scripts/swarm-deploy.sh` und `compose.yaml`. |
| `WORKER_REPLICAS` | C, S | fest im Code | 1 Worker; `scripts/swarm-deploy.sh` setzt ihn. |
| `BACKEND_PORT` | C, S | bleibt in .env | Port auf dem Host. |
| `BACKEND_BIND` | C | bleibt in .env | Nur Compose. |
| `BACKEND_CPU_LIMIT` | S | fest im Code | `1.0` in den Stack-Dateien. |
| `BACKEND_MEMORY_LIMIT` | S | fest im Code | `512M` in den Stack-Dateien. |
| `TRUSTED_PROXIES` | C, S | bleibt in .env | Netz des Reverse Proxys. |
| `SETUP_TOKEN` | C | bleibt in .env | Nur während der Ersteinrichtung (`settings.sh --setup-token`); im Swarm ein Secret. |
| `DB_IN_STACK` | S | bleibt in .env | Wahl der Betriebsart. |
| `DB_HOST` | C, S | ableitbar | Bei Datenbank im Stack immer `db`; nötig für eine externe Datenbank. |
| `DB_PORT` | C, S | bleibt in .env | Externe Datenbank. |
| `DB_NAME` | C, S | bleibt in .env | Bestehende Datenbank, nicht ableitbar. |
| `DB_USER` | C, S | bleibt in .env | Bestehender Benutzer, nicht ableitbar. |
| `DB_TLS` | C, S | fest im Code | Die Datenbank läuft ohne TLS (Karte 537C3024); eine alte Zeile wird gemeldet und entfernt. |
| `OBJECT_STORE` | C, S | bleibt in .env | Wechsel verschiebt keine Dateien, deshalb ausdrücklich. |
| `OBJECT_STORE_SOURCE` | C, S | bleibt in .env | Volume oder Host-Pfad. |
| `DMS_OCR_ENABLED` | C, S | Oberfläche | Schalter für Texterkennung. Seit Karte 22D52A15 in der Oberfläche; die Zeile wird nur einmal beim ersten Start übernommen (Abschnitt „Dokument-Einstellungen in der Oberfläche“ oben). |
| `DMS_MAIL_TLS_VERIFY` | C, S | bleibt in .env | Sicherheitsschalter des Betreibers, nicht für die Oberfläche. |
| `DMS_MAIL_CA_PATH` | C, S | bleibt in .env | Pfad im Container. |
| `DMS_MAIL_HOST_ALLOWLIST` | C, S | bleibt in .env | Grenze des Betreibers gegen Mandanten. |
| `DMS_MAIL_PORT_ALLOWLIST` | C, S | bleibt in .env | Grenze des Betreibers gegen Mandanten. |
| `DMS_ALLOW_INTERNAL_TARGETS` | C, S | bleibt in .env | Leer = eigenes Netz erlaubt, `false` = gesperrt. Nur Betreiber. |
| `WEBHOOK_ALLOW_INTERNAL_TARGETS` | C, S | bleibt in .env | Leer = eigenes Netz erlaubt, `false` = gesperrt. Nur Betreiber. |
| `DMS_FOLDER_SOURCE` | C, S | bleibt in .env | Einbindung ins Dateisystem. |
| `DMS_IMPORT_SOURCE` | C, S | bleibt in .env | Einbindung ins Dateisystem. |
| `DMS_IMPORT_HOST_ALLOWLIST` | C, S | bleibt in .env | Grenze des Betreibers. |
| `DMS_TENANT_QUOTA_BYTES` | C, S | Oberfläche | Speichergrenze je Mandant. Seit Karte 22D52A15 in der Oberfläche (Betreiber); die Zeile wird nur einmal beim ersten Start übernommen. |
| `DMS_MAX_UPLOAD_BYTES` | C, S | Oberfläche | Größte Datei. Seit Karte 22D52A15 in der Oberfläche (Betreiber setzt die Obergrenze, der Mandant kann darunter bleiben); die Zeile wird nur einmal beim ersten Start übernommen. |
| `DMS_DEFAULT_RETENTION_YEARS` | C, S | Oberfläche | Aufbewahrungsfrist. Seit Karte 22D52A15 in der Oberfläche (Betreiber setzt den Standard, der Mandant kann abweichen); die Zeile wird nur einmal beim ersten Start übernommen. |
| `DMS_VERIFY_INTERVAL_HOURS` | C, S | fest im Code | 168 h, Standard im Code (`DMSMaintenance.swift`). |
| `DMS_EXPORT_RETENTION_DAYS` | C, S | fest im Code | 30 Tage, Standard im Code. |
| `PWA_ENABLED` | C, S | bleibt in .env | `false` nur für reinen API-Betrieb. |
| `PWA_HSTS_MAX_AGE` | C, S | bleibt in .env | Nur hinter TLS-Proxy. |
| `OCR_TIMEOUT_SECONDS` | C, S | fest im Code | 600 s, Standard im Code (`OCREngine.swift`). |
| `OCR_MEMORY_MB` | C, S | fest im Code | 4096 MB, Standard im Code. |
| `OCR_MAX_PAGES` | C, S | fest im Code | 300 Seiten, Standard im Code. |
| `RENDER_TIMEOUT_SECONDS` | C, S | fest im Code | 60 s, Standard im Code (`InvoiceRenderer.swift`). |
| `OCR_WORKER_MEMORY` | C | bleibt in .env | Nur Compose: muss vor dem Start zum Rechner passen (Standard 6g, kleine Hosts brauchen weniger). |
| `OCR_WORKER_CPUS` | C | bleibt in .env | Nur Compose: Docker startet den Container nicht, wenn der Wert über der CPU-Zahl des Hosts liegt (Standard 2.0). |
| `DB_PASSWORD_SECRET` | S | bleibt in .env | Secret-Name; `settings.sh --secret` erhöht die Version. |
| `SECRET_KEY_SECRET` | S | bleibt in .env | Secret-Name; alte Bestände nutzen `lh_secret_key`. |
| `SETUP_TOKEN_SECRET` | S | bleibt in .env | Secret-Name. |
| `PLACEMENT_CONSTRAINTS` | S | bleibt in .env | Cluster-Platzierung. |
| `PLACEMENT_PREFERENCES` | S | bleibt in .env | Cluster-Platzierung. |
| `EXCLUDE_LABEL` | S | bleibt in .env | Cluster-Platzierung. |
| `PINNED_NODE` | S | bleibt in .env | Cluster-Platzierung. |
| `PINNED_REPLICAS` | S | bleibt in .env | Cluster-Platzierung. |
| `BACKEND_PINNED_PORT` | S | bleibt in .env | Cluster-Platzierung. |
