# Deployment (WP-ST8)

LAB hub läuft als Docker-Swarm-Stack (Hauptweg) oder als Compose-Projekt auf einem einzelnen Host. Betreiber brauchen keinen
Quellcode: Der Branch `deploy` enthält nur Stack-Dateien, Skripte und Betriebsdoku, die Images kommen fertig aus der
GitHub Container Registry. Dieselbe Kette wie bei Timetrack: Workflows `docker`, `release`, `deploy-branch`.

## 1. Bausteine

| Teil | Wo | Was |
| --- | --- | --- |
| Images | `ghcr.io/magicalwig34653/lab-hub:<tag>` und `…:<tag>-worker` | Multi-Arch (linux/amd64, linux/arm64), Workflow `docker` |
| Tags | main: `:<kurzer sha>`, `:latest`; Tag `v1.2.3`: `:1.2.3`, `:1.2`, `:<kurzer sha>`, `:latest` | Vorabversionen (`v1.2.3-rc.1`) ohne `:1.2`/`:latest` |
| Branch `deploy` | `scripts/sync-deploy-branch.sh`, Workflow `deploy-branch` | bei jeder Änderung an `deploy/**` oder dieser Doku auf main neu geschrieben |
| Release | Workflow `release` bei Tag `v*` | CI, dann GitHub-Release mit Quellcode (AGPL), OpenAPI, Lizenzhinweisen, Deploy-Paket, SHA256SUMS |
| Einrichtung | `deploy/setup.sh` | fragt alles ab, erzeugt Secrets, schreibt `deploy/.env`, startet (Migration vor dem Rollout) |
| Einstellungen | `deploy/settings.sh` | ansehen, prüfen, ändern, anwenden; Secrets nur prüfen, nie ausgeben |
| Update | `deploy/update.sh` | Migration mit neuem Image, dann rollierend Backend und Worker |
| Vorlage | `deploy/.env.example` | alle Einstellungen mit Erklärung |

Jedes Image läuft vor dem Push auf seiner Architektur durch `scripts/deploy-smoke.sh` (Swarm und Compose): Einrichtung in einem
frischen Verzeichnis mit dem Inhalt des Branches `deploy`, Migration, `/health`, `/ready`, PWA, Repliken, Overlay-Netz,
Objekt-Volume für UID 10001 schreibbar, keine Secrets in `.env`, `settings.sh` (Prüfung, Ablehnungen, Änderung mit `--apply`),
Update auf ein zweites Image mit Verfügbarkeitsmessung während des Rollouts. Pull Requests bauen und prüfen nur.

## 2. Swarm einrichten (Hauptweg)

Voraussetzungen: Docker mit aktivem Swarm (`docker swarm init` auf dem ersten Manager), `openssl`, `curl`, ein Reverse Proxy mit TLS.

```
git clone --branch deploy --single-branch --depth 1 https://github.com/MagicalWig34653/lab-hub.git lab-hub-deploy
cd lab-hub-deploy
deploy/setup.sh --save-generated ~/labhub-secrets
```

`setup.sh` fragt Betriebsart (1 = Postgres im Stack, 2 = externe Postgres, 3 = Compose), Image, Domain, Repliken, Port und
Objektspeicher ab und erledigt dann:

- **Secrets:** `lh_db_password` (40 Zeichen) und `lh_secret_key` (32 Byte, AES-256-GCM für Mail-Passwörter und Import-Tokens)
  werden erzeugt und über stdin als Docker-Secrets angelegt; die Dienste lesen sie über `DB_PASSWORD_FILE`/`SECRET_KEY_FILE`.
  `--save-generated` legt eine Kopie (0600) ab: in den Passwortmanager übernehmen, dann löschen. Docker zeigt Secrets nie wieder an,
  und **ohne `lh_secret_key` sind verschlüsselte Zugangsdaten nach einem Restore unlesbar.**
- **Datenbank-Knoten:** Betriebsart 1 setzt auf Wunsch das Label `labhub-db=true` am aktuellen Knoten; dort liegt das Volume der Datenbank.
- **Erst-Deploy:** Stack mit 0 Backend- und Worker-Repliken, Migrationsjob abwarten (er wiederholt sich, solange die Datenbank startet),
  dann hochskalieren und `/ready` abwarten.
- **Netz:** eigenes Overlay-Netz `<stack>_labhub` für migrate, backend, worker und db. Das Backend veröffentlicht `BACKEND_PORT` über
  das Routing-Mesh auf jedem Knoten; den Port per Firewall nur für den Reverse Proxy öffnen und `TRUSTED_PROXIES` auf das Subnetz des
  Ingress-Netzes setzen (`docker network inspect ingress --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}'`), sonst teilen sich alle
  Clients einen Zähler im Rate-Limit.
- **Healthchecks:** Backend `GET /ready` (503, bis das Schema passt); Swarm nimmt eine neue Replik erst bei grünem Healthcheck in Betrieb.

Erster Owner: `deploy/settings.sh --setup-token new --apply`, Token in der PWA eingeben, danach `deploy/settings.sh --setup-token off --apply`.

## 3. Einstellungen ändern

```
deploy/settings.sh                     # am Terminal: häufige Einstellungen abfragen
deploy/settings.sh --show              # alle Werte, Zustand der Secrets (nie deren Inhalt)
deploy/settings.sh --check             # Pflichtwerte, Format, Secrets vorhanden, Schlüssellänge (Compose)
deploy/settings.sh --set TRUSTED_PROXIES=10.0.0.0/24 --set DMS_MAIL_HOST_ALLOWLIST=imap.example.org --apply
deploy/settings.sh --unset DMS_MAIL_HOST_ALLOWLIST --dry-run
```

- Erlaubt sind genau die Variablen, die `swarm/stack.yaml`, `swarm/stack.db.yaml` und `compose/compose.yaml` lesen; Werte werden geprüft
  (Zahl, true/false, URL, nur unkritische Zeichen, weil `.env` von der Shell gelesen wird).
- Abgelehnt: alles mit `PASSWORD`, `SECRET`, `PRIVATE_KEY` im Namen (gehört in Docker-Secrets), `LABHUB_IMAGE` (→ `update.sh`),
  `LABHUB_MODE`/`LABHUB_STACK` (→ neue Einrichtung), `WEBAUTHN_RP_ID` nur mit `--allow-rp-id-change` (entwertet alle Passkeys).
- Vor dem Schreiben entsteht `deploy/.env.bak`; `.env` bleibt 0600. `--apply` führt im Swarm `docker stack deploy` aus (rollierend,
  start-first), bei Compose `docker compose up -d` mit Warten auf `/ready`.
- Mail-Abruf (IMAP): Quellen und ihre Passwörter legt man in der Anwendung an; sie liegen mit `lh_secret_key` verschlüsselt in der Datenbank.
  Über `settings.sh` laufen nur die Betriebsgrenzen (`DMS_MAIL_HOST_ALLOWLIST`, `DMS_MAIL_PORT_ALLOWLIST`, `DMS_MAIL_TLS_VERIFY`,
  `DMS_MAIL_CA_PATH`, `DMS_ALLOW_INTERNAL_TARGETS`).

Secret austauschen (z. B. neues Datenbank-Passwort): Docker-Secrets sind unveränderlich. Rolle in Postgres ändern, neues Secret unter neuem
Namen anlegen und im Stack auf den neuen Namen zeigen. Dafür gibt es noch keinen Skriptweg (offener Punkt, siehe unten).

## 4. Update und Rollback

```
deploy/update.sh --image ghcr.io/magicalwig34653/lab-hub:1.2.0   # Worker-Image: …:1.2.0-worker
```

Ablauf: Sicherungsfrage, Migrationsjob mit dem neuen Image (nur die Aufgaben dieses Laufs zählen), dann Backend rollierend (start-first,
Rollback bei Fehler), dann Worker. Migrationen sind Expand/Contract, damit alte und neue Repliken gleichzeitig laufen können (ADR 0003).
Rückweg: `update.sh --image <vorherige Version>` (Schema bleibt erweitert) oder `docker service rollback <stack>_backend`.

## 5. Objektspeicher und Volumes

| Volume | Dienste | Inhalt |
| --- | --- | --- |
| `labhub-objects` | backend, worker | Dateien bei `OBJECT_STORE=fs` (`/var/lib/lab-hub/objects`, UID 10001) |
| `labhub-db` | db (nur Betriebsart 1/3) | PostgreSQL-Daten, Knoten mit Label `labhub-db=true` |
| `labhub-consume`, `labhub-import` | worker | Konsumordner, Paperless-Export (nur lesend) |

Neue Installationen nutzen `OBJECT_STORE=fs` auf dem Volume `labhub-objects` (setup.sh schreibt es in `.env`). Ohne Eintrag gilt
weiter `db` (Dateien in PostgreSQL), damit ältere Installationen unverändert bleiben; ein Wechsel verschiebt keine Dateien.
`OBJECT_STORE_SOURCE` ersetzt das benannte Volume durch einen Host-Pfad (z. B. NFS-Mount).

**Wichtig für Swarm mit mehreren Knoten:** Ein benanntes Volume ist lokal je Knoten. Laufen Backend- oder Worker-Repliken auf mehr als einem
Knoten, sehen sie mit `fs` verschiedene Dateien. Dann braucht es ein geteiltes Volume (NFS, z. B. von TrueNAS, als `OBJECT_STORE_SOURCE`
oder als Volume mit NFS-Treiber) oder S3. Auf einem einzelnen Knoten ist `fs` ohne Weiteres richtig.

**Offene Entscheidung für Lino (F-ST8-1):** Objektspeicher für den Swarm-Betrieb mit mehreren Knoten:
1. `fs` auf NFS (TrueNAS) – vorhanden, keine Codeänderung; NFS wird zur gemeinsamen Abhängigkeit.
2. S3 mit Garage oder MinIO – sauberste Lösung für mehrere Knoten; `OBJECT_STORE=s3` ist im Backend noch nicht umgesetzt (WP-D1 offen).
3. `db` – Dateien in PostgreSQL; ohne geteiltes Volume, belastet aber Datenbank und Sicherung.

Backup des Volumes: `deploy/backup.sh --objects <Pfad>`; bei einem benannten Volume den Pfad aus
`docker volume inspect <stack>_labhub-objects --format '{{.Mountpoint}}'` nehmen (auf dem Knoten, auf dem es liegt).

## 6. Compose (ein Host)

Betriebsart 3 in `setup.sh`: gleiche Images und Einstellungen, Secrets als Dateien in `deploy/compose/secrets/` (0644 in einem 0700-Verzeichnis,
weil die Container als UID 10001 laufen). Updates mit `update.sh` erstellen das Backend neu (kurze Unterbrechung).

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
- Skriptweg zum Austausch von Secrets (neuer Name + Stack-Verweis, wie `create-secrets.sh --name-suffix` bei Timetrack).
- Die Docker-Secret-Namen sind global (`lh_db_password`, `lh_secret_key`): eine zweite Installation im selben Swarm braucht andere Namen.
- Worker ohne Healthcheck (kein Port); Ausfälle zeigt `docker service ps <stack>_worker`.
