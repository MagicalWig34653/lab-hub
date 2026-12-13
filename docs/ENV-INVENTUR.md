# Inventur der Deploy-Variablen (Karte 42762D52)

Stand 2026-12-13. Quelle: `deploy/.env.example` (C, Compose) und `deploy/swarm/stack.env.example` (S, Swarm).
`PUBLIC_DOMAIN` steht zusätzlich in `config-extra.tsv` (Eingabe von `setup.sh`), in keiner der beiden Vorlagen.

Ergebnis (55 Variablen): fest im Code: 1, bleibt in .env: 46, ableitbar: 4, bleibt in .env (Kandidat Oberfläche): 4, Altlast: 0.

- Oberfläche: für keine Variable gibt es heute eine Einstellung in der Weboberfläche. „Kandidat“ wäre neue Funktion, nicht Teil dieser Karte.
- Altlast: keine; jede Variable wird von Code, Stack-Datei oder Skript gelesen.
- Umgesetzt: nur `LABHUB_MODE`. Eine alte Zeile `LABHUB_MODE=3` entfernen `update.sh` und `settings.sh` (beim Ändern/Anwenden) einmal und melden es; Trockenlauf, `--show` und `--check` schreiben nichts.

## Startadresse

`/` liefert die Oberfläche (200, `index.html`; `PWAStaticTests`), die PWA leitet auf `/dashboard` und ohne Sitzung auf `/login`.
Browser-Test: `pwa/e2e-mock/auth.spec.ts` („start address without a path shows the sign-in page“).
Ausnahme mit Absicht: `PWA_ENABLED=false` liefert 404.

## Tabelle

| Variable | Gilt für | Einordnung | Begründung |
|---|---|---|---|
| `LABHUB_MODE` | C | fest im Code | Compose kennt nur Wert 3. Mit dieser Änderung entfernt; 1 und 2 übernimmt wie bisher `swarm/takeover.sh`. |
| `LABHUB_STACK` | C, S | bleibt in .env | Name des Stacks, Teil der Volume- und Dienstnamen. |
| `LABHUB_IMAGE` | C | bleibt in .env | Version pinnen; `update.sh` schreibt sie. |
| `LABHUB_WORKER_IMAGE` | C | ableitbar | Standard `<LABHUB_IMAGE>-worker` steht in `compose.yaml`; `setup.sh`/`update.sh` schreiben ihn zusätzlich aus. Nur für ein abweichendes Image nötig. |
| `LABHUB_IMAGE_TAG` | S | bleibt in .env | `update.sh` trägt den ausgerollten Stand ein. |
| `LABHUB_IMAGE_REPO` | S | bleibt in .env | Nur für ein eigenes Repository; sonst Standard. |
| `PUBLIC_URL` | C, S | bleibt in .env | Adresse der Installation, nur der Betreiber kennt sie. |
| `WEBAUTHN_RP_ID` | C, S | ableitbar | Die App nimmt ohne Wert den Host aus `PUBLIC_URL` (`AuthCore.swift`). Bleibt als Zeile: eine abweichende (übergeordnete) Domain ist erlaubt, ein stiller Wechsel entwertet alle Passkeys. |
| `BACKEND_REPLICAS` | C, S | bleibt in .env | Größe der Installation. |
| `WORKER_REPLICAS` | C, S | bleibt in .env | Größe der Installation. |
| `BACKEND_PORT` | C, S | bleibt in .env | Port auf dem Host. |
| `BACKEND_BIND` | C | bleibt in .env | Nur Compose. |
| `BACKEND_CPU_LIMIT` | S | bleibt in .env | Ressourcengrenze mit Standard. |
| `BACKEND_MEMORY_LIMIT` | S | bleibt in .env | Ressourcengrenze mit Standard. |
| `TRUSTED_PROXIES` | C, S | bleibt in .env | Netz des Reverse Proxys. |
| `SETUP_TOKEN` | C | bleibt in .env | Nur während der Ersteinrichtung (`settings.sh --setup-token`); im Swarm ein Secret. |
| `DB_IN_STACK` | S | bleibt in .env | Wahl der Betriebsart. |
| `DB_HOST` | C, S | ableitbar | Bei Datenbank im Stack immer `db`; nötig für eine externe Datenbank. |
| `DB_PORT` | C, S | bleibt in .env | Externe Datenbank. |
| `DB_NAME` | C, S | bleibt in .env | Bestehende Datenbank, nicht ableitbar. |
| `DB_USER` | C, S | bleibt in .env | Bestehender Benutzer, nicht ableitbar. |
| `DB_TLS` | C, S | ableitbar | Im Stack `disable`, extern `require`; bleibt als ausdrückliche Sicherheitsangabe. |
| `OBJECT_STORE` | C, S | bleibt in .env | Wechsel verschiebt keine Dateien, deshalb ausdrücklich. |
| `OBJECT_STORE_SOURCE` | C, S | bleibt in .env | Volume oder Host-Pfad. |
| `DMS_OCR_ENABLED` | C, S | bleibt in .env (Kandidat Oberfläche) | Schalter für Texterkennung. |
| `DMS_MAIL_TLS_VERIFY` | C, S | bleibt in .env | Sicherheitsschalter des Betreibers, nicht für die Oberfläche. |
| `DMS_MAIL_CA_PATH` | C, S | bleibt in .env | Pfad im Container. |
| `DMS_MAIL_HOST_ALLOWLIST` | C, S | bleibt in .env | Grenze des Betreibers gegen Mandanten. |
| `DMS_MAIL_PORT_ALLOWLIST` | C, S | bleibt in .env | Grenze des Betreibers gegen Mandanten. |
| `DMS_ALLOW_INTERNAL_TARGETS` | C, S | bleibt in .env | SSRF-Schutz, nur Betreiber. |
| `DMS_FOLDER_SOURCE` | C, S | bleibt in .env | Einbindung ins Dateisystem. |
| `DMS_IMPORT_SOURCE` | C, S | bleibt in .env | Einbindung ins Dateisystem. |
| `DMS_IMPORT_HOST_ALLOWLIST` | C, S | bleibt in .env | Grenze des Betreibers. |
| `DMS_TENANT_QUOTA_BYTES` | C, S | bleibt in .env (Kandidat Oberfläche) | Grenze je Mandant. |
| `DMS_MAX_UPLOAD_BYTES` | C, S | bleibt in .env (Kandidat Oberfläche) | Größte Datei. |
| `DMS_DEFAULT_RETENTION_YEARS` | C, S | bleibt in .env (Kandidat Oberfläche) | Aufbewahrungsfrist. |
| `DMS_VERIFY_INTERVAL_HOURS` | C, S | bleibt in .env | Wartung, Standard reicht. |
| `DMS_EXPORT_RETENTION_DAYS` | C, S | bleibt in .env | Wartung, Standard reicht. |
| `PWA_ENABLED` | C, S | bleibt in .env | `false` nur für reinen API-Betrieb. |
| `PWA_HSTS_MAX_AGE` | C, S | bleibt in .env | Nur hinter TLS-Proxy. |
| `OCR_TIMEOUT_SECONDS` | C, S | bleibt in .env | Grenze mit Standard, abhängig von der Maschine. |
| `OCR_MEMORY_MB` | C, S | bleibt in .env | Grenze mit Standard. |
| `OCR_MAX_PAGES` | C, S | bleibt in .env | Grenze mit Standard. |
| `RENDER_TIMEOUT_SECONDS` | C, S | bleibt in .env | Grenze mit Standard. |
| `OCR_WORKER_MEMORY` | C | bleibt in .env | Nur Compose. |
| `OCR_WORKER_CPUS` | C | bleibt in .env | Nur Compose. |
| `DB_PASSWORD_SECRET` | S | bleibt in .env | Secret-Name; `settings.sh --secret` erhöht die Version. |
| `SECRET_KEY_SECRET` | S | bleibt in .env | Secret-Name; alte Bestände nutzen `lh_secret_key`. |
| `SETUP_TOKEN_SECRET` | S | bleibt in .env | Secret-Name. |
| `PLACEMENT_CONSTRAINTS` | S | bleibt in .env | Cluster-Platzierung. |
| `PLACEMENT_PREFERENCES` | S | bleibt in .env | Cluster-Platzierung. |
| `EXCLUDE_LABEL` | S | bleibt in .env | Cluster-Platzierung. |
| `PINNED_NODE` | S | bleibt in .env | Cluster-Platzierung. |
| `PINNED_REPLICAS` | S | bleibt in .env | Cluster-Platzierung. |
| `BACKEND_PINNED_PORT` | S | bleibt in .env | Cluster-Platzierung. |
