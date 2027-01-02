# lab-hub – Einstieg für Coding-Agents (Claude Code, Codex)

Das Repository ist das Projektgedächtnis. Sessions sind wegwerfbar: Stand, Entscheidungen und nächste Schritte gehören in die Dateien, nicht in den Chat.

## 1. Lesereihenfolge

1. `README.md` (Status, Dokumentenindex)
2. `docs/ROADMAP.md` (Arbeitspakete WP, Abhängigkeiten) – daraus das nächste offene WP wählen
3. `docs/ARCHITEKTUR.md`, dann das Moduldokument des WP (`docs/MODUL-DMS.md`, `docs/MODUL-RECHNUNG.md`, `docs/FRONTEND.md`)
4. `docs/decisions/` (ADR 0001–0003 und 0008 entschieden, 0004–0007 vorgeschlagen)
5. `docs/OFFENE-FRAGEN.md` – nicht entschiedene Punkte nie still entscheiden; Annahme kennzeichnen und im WP vermerken
6. `docs/PLATTFORM-VISION.md` nur als Hintergrund (Teile veraltet, siehe Kopfzeile dort)
7. `deploy/README.md` bei Betriebs-/Image-Themen

## Grundsatz: Hub ohne Swift-App nutzbar

Der Hub muss **vollständig ohne Swift-App** funktionieren: Alles, was die Apps können (Rechnungsmodul: Belege erstellen, bearbeiten, finalisieren, Nummernvergabe, PDF, E-Rechnung, Zahlungen, Berichte; DMS), muss über Backend + PWA möglich sein. Swift-Apps sind optionale Clients mit Offline-/Eigenständigkeit. Kein WP darf eine App voraussetzen (Entscheidungsvorschlag, `docs/OFFENE-FRAGEN.md` F-08/F-27/F-31).

## 2. Stack und Verzeichnislayout

| Pfad | Inhalt |
| --- | --- |
| `backend/` | Swift 6, Vapor, Fluent, PostgreSQL. Ziele: `HubCore` (Kern), `HubModuleDMS`, `HubModuleInvoice`, `HubKit` (Zusammenbau, Bibliothek), `App` (Executable), `HubKitTests` |
| `backend/Sources/HubCore/` | Kern (Config, Database, Migrations, Services, Auth, Mandanten, Modulprotokoll); kennt kein Modul |
| `backend/Sources/HubModule<Name>/` | je ein Modul; importiert paketintern nur `HubCore` (ADR 0004, WP-ST3). Vom Modul genutzte Kern-Deklarationen sind `package` oder `public` |
| `backend/Sources/HubKit/` | Zusammenbau: Modulliste, Routen, `configure` |
| `backend/Tests/` | XCTest/XCTVapor, Postgres-Tests gegen echte Datenbank |
| `pwa/` | SvelteKit + shadcn-svelte (Struktur `docs/FRONTEND.md`; Build, Unit- und E2E-Tests siehe Abschnitt 3) |
| `contracts/` | OpenAPI-Vertrag `openapi.yaml` (WP-K4; Typen der PWA werden daraus erzeugt) und `invoice-sync/` |
| `bridge/` | Scan-Bridge (WP-BR2): eigenes Swift-Paket ohne Fremdpakete, ruft `scanimage` als Prozess auf; Image `bridge/Dockerfile` |
| `deploy/` | `setup.sh`, `update.sh`, Compose-/Swarm-Dateien |
| `docs/` | Konzept, Module, Roadmap, ADRs |

Sprache: Code, Kommentare, Tests, Bezeichner, Commit-Betreff Englisch; Nutzertexte (UI, menschenlesbare Fehlermeldungen) und alle Dokumente Deutsch. Vorbilder: `../timetrack-backend`, `../timetrack-pwa` (nur lesen).

## 3. Build und Test

Build-Artefakte liegen nie im Repo (Dokumente-Ordner, Codesign-Xattrs). Immer Scratch-Pfad außerhalb setzen:

```
export LH_SCRATCH="${TMPDIR:-/tmp}/labhub-build"
cp -n .env.example .env                              # einmal; darin DB_PASSWORD aktivieren
docker compose up -d db                              # Postgres für Tests und Dev
cd backend
swift build --scratch-path "$LH_SCRATCH" --explicit-target-dependency-import-check=error
swift test  --scratch-path "$LH_SCRATCH" --explicit-target-dependency-import-check=error
swift run --scratch-path "$LH_SCRATCH" App serve     # /health, /ready
```

- `timetrack-backend` braucht `--build-system native` wegen Codesign-Xattrs (`../timetrack-backend/EINRICHTUNG.md`). Für den Hub zu verifizieren; tritt der Fehler auf, Flag hier eintragen.
- Datenbankzugang nur über Umgebung (`DB_HOST`, `DB_PASSWORD(_FILE)` …, siehe `deploy/README.md`). Tests ohne Datenbank dürfen Datenbank-Tests überspringen, müssen das aber ausgeben.
- PWA (WP-F1): `cd pwa && npm ci && npm run check && npm test && npm run build`; E2E gegen Mock-Backend `npm run test:e2e:mock` (darin der PWA-Lauf, einzeln `npm run test:e2e:pwa`), gegen echtes Backend `npm run test:e2e` (Anmeldung) `npm run test:e2e:devices` (Geräteanmeldung, WP-AB1) und `npm run test:e2e:dms` (DMS mit OCR-Worker, eigene frische Datenbank je Lauf; Umgebung siehe `docs/FRONTEND.md` Abschnitt 11).
- Gesamtprüfung: `TEST_DB_NAME=<eigene-db> scripts/ci.sh` (shellcheck, dann bei vorhandenem `node` `npm --prefix pwa ci`, echte YAML-Prüfung von `contracts/openapi.yaml` über `scripts/check-openapi-yaml.mjs` (js-yaml aus `pwa/node_modules`, Fehler bei fehlendem `node_modules`), `npm --prefix pwa run check` (prüft auch, dass `src/lib/api/types.ts` zum Vertrag passt) und `npm --prefix pwa test`, danach Swift-Build und -Tests). `LH_CI_PWA=0` lässt die Node-Schritte aus, `LH_CI_PWA=1` erzwingt sie (fehlt `node`, Abbruch); ohne Angabe laufen sie, sobald `node` vorhanden ist. Der Swift-Vertragstest parst YAML nur zeilenweise und ersetzt diese Prüfung nicht.
- **Teststufen** (Regel für alle Projekte; hier `scripts/test_level.py` mit Test `scripts/test_test_level.py`): Der Job `Test level` wählt aus den geänderten Dateien die Stufe, am Ende steht genau ein Ergebnis `test-scope (docs|small|full)`.
  - `docs`: nur Texte und Doku; Links, private Pfade und Zugangsdaten (`scripts/check_docs.py`).
  - `small`: dazu Skript-Prüfungen, `check` und Unit-Tests; bei Bildschirmen der Module DMS/Rechnung die passenden Mock-E2E. Ziel höchstens 10 Minuten. Backend-Änderungen sind immer `full`: allein der Swift-Build dauert in Actions rund 9 Minuten.
  - `full`: alles (Swift-Suite, arm64-Renderer, Images mit Smoke-Tests, Bridge, Backend-E2E). Ausnahme: Ein einzelner PR lässt die Image-Jobs aus, wenn er das Image nicht berührt (`Dockerfile*`, `.dockerignore`, `docker-entrypoint.sh`, `deploy/`, die Image-Workflows, die nur von ihnen benutzten Skripte und Specs; `needs_images` in `scripts/test_level.py`). Sie laufen immer auf `main`, bei Tags, Handstarts, im Sammel-PR (Zweig `brain/bundle-…`) und mit dem Label `full-tests`. Gilt für alles, was nicht klar harmlos ist (Anmeldung, Rechte, Secrets, Migrationen, Löschen, Mail, Deploy, CI/Test-Werkzeuge, Abhängigkeiten, gemeinsamer Kern, entfernte oder unbekannte Dateien), für Tags `v*`, Handstarts und mit dem PR-Label `full-tests`.
  - Image-Tags (auch `:latest`) entstehen nur nach grünem `full` auf `main` oder einem Tag `v*`. `nightly.yml` startet jede Nacht den vollen Lauf, wenn `main` einen Stand ohne grünes `full` hat; ein kleiner Merge wird also erst dann als Image veröffentlicht.
- GitHub-CI (WP-ST1, `.github/workflows/ci.yml`, bei Push auf `main` und bei Pull Requests), Jobs der Stufe `full`: `scripts/ci-backend.sh` (volle Swift-Suite unter Linux im Worker-Test-Image gegen Postgres 17, auf drei Runner verteilt über `LH_CI_TEST_FILTER`/`LH_CI_TEST_SKIP`: `first` und `second` haben eigene Ausdrücke, `third` läuft alles Übrige; `scripts/check-test-report.sh` listet übersprungene Tests und macht Läufe ohne Datenbanktests rot) und ein PWA-Job (shellcheck, `scripts/test-ci-gates.sh`, `check-env-docs.sh`, Lizenzprüfung mit Test und SBOM (WP-H1: `node --test scripts/generate-sbom.test.mjs`, `swift package resolve`, `generate-sbom.mjs --check`, `test-third-party-notices.sh`, `check-third-party-notices.sh`), Vertrags-YAML, `check`, Unit-Tests) und die Mock-E2E in zwei Hälften (`--shard`). `image-build.yml` baut jedes Image einmal je Lauf und Architektur (auf `main` und bei Tags mit Push per Digest und Build-Cache) und reicht es als Artefakt weiter: an die Image-Jobs (`docker.yml`), die Bridge-E2E und die Backend-E2E. `docker.yml` verteilt die langen Smoke-Tests je Architektur auf eigene Jobs (`suite`, beim Swarm-Smoke in den Teilen `update`, `rollback`, `db` von `LH_SMOKE_PART`), die Backend-E2E laufen in zwei Hälften (`shard`; jeder neue Schritt nennt seine Hälfte). Tags entstehen erst, wenn der ganze volle Lauf grün ist (Job `publish` in `ci.yml`). `image-build.yml`, `docker.yml`, `bridge.yml` und `dms-ocr-failure.yml` laufen nur aus `ci.yml`. Lokal: `TEST_DB_PORT=<port> scripts/ci-backend.sh` (Docker mit Host-Netz; die Mail-Tests laufen nur unter Linux). Actions auf Commit pinnen; Secrets, Image-Push und Release nur in den in `scripts/check-workflows.sh` genannten Workflows.
- Stack-Gesamtlauf (WP-H9): Images `docker build -t <name> .` (Backend inkl. PWA) und `docker build -f Dockerfile.worker --target worker -t <name>-worker .`, Compose mit eigenem `LABHUB_STACK`/Port, danach `cd pwa && E2E_PORT=<port> E2E_SETUP_TOKEN=<token> npm run test:e2e:stack`; `scripts/check-env-docs.sh` prüft, dass jede gelesene Umgebungsvariable dokumentiert ist (Teil von `scripts/ci.sh`).
- Render-Tests (WP-R6b): laufen in der vollen Suite im Worker-Test-Image (`scripts/ci-backend.sh`, dort Typst, Schriften, qpdf, pdftotext) und danach `scripts/verapdf-check.sh` (veraPDF 3b, Image per Digest). Außerhalb des Images überspringen sie sich sichtbar; lokal mit `LH_TEST_TYPST`, `LH_TEST_FONT_DIR`, `LH_TEST_QPDF`, `LH_TEST_RENDER_TMP` (siehe Kopf von `InvoiceRenderTests.swift`). Referenzen neu schreiben: `LH_RENDER_UPDATE=1` (ändert Referenztexte und Prüfsummen, im Diff prüfen). `scripts/render-image-smoke.sh` prüft das Laufzeit-Image. WP-R5: `scripts/ci-backend.sh` prüft danach alle erzeugten E-Rechnungen mit `scripts/einvoice-validate.sh` (KoSIT, braucht Docker und lädt die gepinnten Werkzeuge); lokal Beispiele mit `LH_EINVOICE_OUT=<Verzeichnis>` erzeugen und `scripts/einvoice-validate.sh <Verzeichnis>`, Referenz-XML neu schreiben mit `LH_EINVOICE_UPDATE=1`. WP-R6c: `InvoiceRenderJobTests.swift` (Job, Lease, Zustandstabelle, Download, Löschwege) braucht keine Werkzeuge (Zähler statt Typst); das E2E mit zwei echten `App worker`-Prozessen (`InvoiceRenderWorkerE2ETests`) braucht Typst, qpdf, Schriften und pdftotext (im Worker-Test-Image von selbst, lokal über `LH_TEST_TYPST`, `LH_TEST_QPDF`, `LH_TEST_FONT_DIR`, `LH_TEST_RENDER_TMP`) und überspringt sich sonst sichtbar.
- Scan-Bridge (WP-BR2): `cd bridge && swift test --scratch-path "${TMPDIR:-/tmp}/labhub-bridge-build"` (Einheiten und Ablauf; die SANE-Tests überspringen sich ohne `/usr/bin/scanimage` sichtbar). Mit echtem SANE: `docker build --target test -t labhub-bridge-test bridge && docker run --rm labhub-bridge-test`. E2E Hub + Bridge-Container + `test`-Gerät + eSCL-Attrappe: Images `docker build -t labhub-bridge:e2e bridge`, `docker build --target escl-fake -t labhub-bridge-escl:e2e bridge`, dann `E2E_APP_BIN=<App-Binary> scripts/e2e-scan-bridge-sane.sh` (eigener Postgres-Container, eigenes Netz; CI: `.github/workflows/bridge.yml`, amd64 und arm64). Dasselbe über die PWA (WP-BR3): zusätzlich `npm ci` in `pwa/`, `E2E_PWA=1` (Playwright `pwa/e2e/scan.spec.ts`, Bilder nach `E2E_SCREENSHOT_DIR`).
- OCR-Fehlerweg (WP-H17): `E2E_DB_CONTAINER=<postgres-container> TEST_DB_PORT=<port> scripts/e2e-dms-ocr-failure.sh`; gespeicherte Ansichten und Massenbearbeitung (WP-PA5): `scripts/e2e-dms-views-bulk.sh` (gleiche Voraussetzungen: gebautes `App`-Binary, `pdftotext`/`pdfinfo`, Chromium). Beide laufen in der CI (`.github/workflows/dms-ocr-failure.yml`, in der Stufe `full`).
- Mail-Eingang (Karte 8346CF56): `scripts/e2e-dms-mail.sh` (gleiche Voraussetzungen wie oben, dazu ein Wegwerf-Mailserver GreenMail). Läuft im selben CI-Workflow.
- Aufräumen der Hilfstabellen (Karte D7342E93): `scripts/e2e-table-retention.sh` (Postgres-Container und gebautes `App`-Binary; zwei echte Worker, erfundene Zeilen). Läuft im selben CI-Workflow.
- Regeln für den Mailtext (Karte 2769FC47): `scripts/e2e-dms-mail-rules.sh`, gleiche Voraussetzungen, im selben CI-Workflow.
- Startseite und Sicherung: `scripts/e2e-start.sh` (gleiche Voraussetzungen wie oben) und `scripts/e2e-backup.sh` (Docker, gebautes `App`-Binary, Chromium; eigene Wegwerf-Container Postgres, SFTP, S3). Beide laufen im selben CI-Workflow.
- Mail aus dem eigenen Netz (Karte 7B6E2581): `scripts/e2e-local-mail.sh` (echter IMAP-Server mit privater Adresse, ohne Einstellung und mit `false`; braucht Linux, `openssl`, sudo ohne Passwort). Läuft im selben CI-Workflow.
- Anmeldung und Einladung (`e2e/auth.spec.ts`, `npm run test:e2e`) laufen in der CI (`dms-ocr-failure.yml`, Bilder als Artefakt `invitation-pictures`).
- Nicht in der CI, also von Hand: `test:e2e:devices`, `test:e2e:dms`, `test:e2e:stack`, `test:e2e:stack-restart` und die Paperless-Skripte unten. Die Liste mit Grund steht in `scripts/test-ci-gates.sh`; der Prüfschritt wird rot, wenn ein anderer E2E-Test von keinem CI-Schritt mehr ausgeführt wird.
- **Paperless-Pflichtfälle** (beide Skripte laufen nicht in der CI, daher vor dem Merge von Hand, Ergebnis im PR nennen):
  - `scripts/e2e-paperless-import.sh`: bei Änderungen am Import (Quelldateien `*Import*`/`*Paperless*` in `backend/Sources/HubModuleDMS`, Zielprüfung/SSRF-Schutz, `scripts/paperless-e2e/`) und beim Wechsel der unterstützten paperless-ngx-Version.
  - `scripts/e2e-paperless-pwa.sh`: bei Änderungen an den Importseiten der PWA (`pwa/src/routes/(app)/dms/imports`, `pwa/src/lib/modules-impl/dms/*[Ii]mport*`), an den Import-Routen oder an deren Vertrag.
- Paperless-Import (WP-PA1): `E2E_DB_CONTAINER=<postgres-container> TEST_DB_PORT=<port> scripts/e2e-paperless-import.sh` (startet eine lokale paperless-ngx-Instanz mit erfundenen Daten, braucht ein gebautes `App`-Binary; läuft nicht in der CI).
- PWA-Importseiten (WP-PA2): `scripts/e2e-paperless-pwa.sh` (eigene Wegwerf-Container Postgres, Redis und paperless-ngx mit erfundenen Daten, Backend, Worker, Playwright `pwa/e2e/dms-import.spec.ts`; braucht ein gebautes `App`-Binary und Chromium, läuft nicht in der CI; `E2E_SCREENSHOT_DIR=<dir>` für Bilder hell/dunkel).
- Zielrechner und Restore (WP-PA7): `docs/ANLEITUNG-ZIELRECHNER.md`; `scripts/pa7-restore-probe.sh` misst Backup und Restore mit erfundenem Bestand auf einem laufenden Compose-Stack (verlangt `DMS_OCR_ENABLED=false`, läuft nicht in der CI). Die Gate-Tests von `setup.sh` (Port in `PUBLIC_URL`, Secret-Modus) stehen in `scripts/test-ci-gates.sh`.
- S3-Speicher: `eval "$(scripts/test-s3-server.sh start)"` (Garage, nur Testdaten), dann `swift test --filter S3`; ohne die Variablen überspringen sich die S3-Tests sichtbar.
- Nur Befehle als „ausgeführt“ melden, die wirklich liefen. Nicht ausgeführte Prüfungen im Übergabevermerk als offen führen.

## 4. Stateless-Regeln (ADR 0003, verbindlich)

Eine Instanz hält keinen korrektheitsrelevanten Zustand. Verboten: In-Memory-Cache als Wahrheit, Dateien im Container-Dateisystem (read-only Root, `tmpfs` für /tmp), Instanzuhr für Reihenfolge/Lease (stattdessen DB `now()`), Zähler im Speicher, Migrationen beim Start (`AUTO_MIGRATE=false`), Sticky-Session-Annahmen. Jedes Feature, das Zustand, Dateien, Jobs, Zähler oder Ereignisse berührt, braucht einen Test mit zwei Instanzen/Verbindungen (Muster: `backend/Tests/HubKitTests/PostgresTests.swift`).

## 5. Datenschutz und Sicherheit

- Keine Kundendaten, Zugangsdaten, Tokens, echten Belege im Repo, in Tests, Logs oder Ausgaben. Nur synthetische Testdaten. `.env` nie committen, nur `.env.example` mit Platzhaltern.
- Keine privaten Pfade, Hostnamen, IPs, Domains, E-Mail-Adressen oder Personennamen (außer erfundenen) in Dateien (Platzhalter `hub.example.org`; für die Person „der Nutzer“).
- Keine Namen, Pfade oder Interna privater Projekte in Dateien oder Commit-Texten; die Vorgänger-App heißt hier „bisherige Rechnungs-App“.
- Private Bestandsdaten (Paperless-Archive, Datenbanken anderer Anwendungen (insbesondere der bisherigen Rechnungs-App), Kundenlayouts) nie lesen oder in den Modellkontext bringen; Import-Code nur mit synthetischen Fixtures entwickeln.
- Externe Dienste und KI nur mit ausdrücklicher Freigabe je Kunde (Opt-in, protokolliert, deaktivierbar). Standard: lokal. Keine Telemetrie.
- Jede Abfrage mandantengefiltert (`tenant_id`); jedes Modul liefert Mandantentrennungs-Tests (fremde ID liefert 404).
- Geldbeträge: Dezimalarithmetik (`Decimal`/`numeric`), nie Gleitkomma.

## 6. Git, Commit, Push

- Remote: **öffentliches** GitHub-Repo `MagicalWig34653/lab-hub` (Nutzer 25.11.2026: Absicht), Branch `main`. Sichtbarkeit nie ändern. Jeder Push ist sofort weltweit lesbar und bleibt in der Historie: vorher Abschnitt 5 prüfen (`gitleaks git --redact`), auch Doku, Bilder und Commit-Nachrichten.
- Vor Commit `git status` und `git diff --cached --stat` prüfen. Keine Binärdateien, Archive, Builds, `.env`, Schlüssel, Kundendateien.
- Commit-Nachricht: kurzer englischer Betreff mit WP-ID (z. B. `WP-K2: tenants and roles`). Nach jedem abgeschlossenen WP `git push origin main`. Nie `--force`.
- Lizenz AGPL-3.0-only. Neue Abhängigkeiten: Lizenz prüfen und in `docs/LIZENZEN.md` eintragen (Inventar zwischen Marken, erzeugt und geprüft von `scripts/generate-sbom.mjs`). **Lizenzprüfung BoringSSL (WP-K0, Rechtsfrage nicht abschließend geklärt):** BoringSSL steht upstream seit dem Commit „Switch the license to Apache 2.0, matching OpenSSL upstream“ (`boringssl.googlesource.com/boringssl/+/33d1049b1f730d2725bb09b2256fd5fe4c46b17e`) unter Apache-2.0, das mit AGPLv3 kompatibel ist. Offen ist, ob die in `swift-nio-ssl` gebündelte Kopie (`CNIOBoringSSL`) der im Hub aufgelösten Version diesen Stand hat (ältere Checkouts tragen noch den Header „Licensed under the OpenSSL license“). Prüfauftrag und Rückfalloptionen: `docs/OFFENE-FRAGEN.md` F-03. Stand 20.11.2026: `swift-nio-ssl` 2.37.6 (BoringSSL `8eb25be6`, Apache-2.0) ist gepinnt, die Lizenztexte liegen in `legal/` und werden in die Images kopiert (`docs/LIZENZEN.md`, `scripts/check-third-party-notices.sh`); die Rechtsfrage bleibt keine Rechtsberatung.
- Paperless-ngx steht unter GPL-3.0: keinen Code, keine Texte, keine Testdaten übernehmen; nur Funktionen sind Vorbild.

## 7. Arbeitsweise und TDD

1. WP aus `docs/ROADMAP.md` wählen (Abhängigkeiten erfüllt, nicht von anderem Agent bearbeitet; Status im WP-Eintrag pflegen).
2. Test zuerst (rot), minimale Umsetzung (grün), Refactor. Tests nennen das Akzeptanzkriterium (`AK-<WP>-<n>`).
3. Kleine Schritte; nur Code für das gewählte WP. Keine Vorratsabstraktion.
4. Entscheidungen als ADR (Status „vorgeschlagen“, bis der Nutzer bestätigt). Getroffene Nutzerentscheidungen mit Datum in `docs/OFFENE-FRAGEN.md` nachtragen.
5. Parallele Agents: Dateibesitz trennen; Migrationen und OpenAPI-Vertrag nur von einem Agent gleichzeitig ändern.
6. Fragen an den Nutzer gesammelt im Chat; offene Entscheidungen zusätzlich in `docs/OFFENE-FRAGEN.md`.

## 8. Definition of Done (je WP)

- [ ] Alle Akzeptanzkriterien des WP durch automatische Tests belegt; `swift test` (bzw. `npm test`) grün und tatsächlich ausgeführt.
- [ ] Stateless-Test (zwei Instanzen/Verbindungen) für alles mit Zustand.
- [ ] Mandantentrennungs- und Berechtigungstest (erlaubt/verboten) für jede neue Route.
- [ ] Migration vorwärtskompatibel (Expand/Contract), `schema_version` erhöht, Revert vorhanden oder begründet entfallen.
- [ ] OpenAPI-Vertrag aktualisiert, Vertragstest grün (ab WP-K4).
- [ ] Nutzertexte nur über i18n (PWA) bzw. Fehlercodes mit deutscher Meldung (Backend).
- [ ] Doku im selben Schritt: WP-Status in `docs/ROADMAP.md`, betroffene Moduldokumente, ADR falls Entscheidung.
- [ ] Keine Secrets/Nutzerdaten im Diff; Lizenzen neuer Abhängigkeiten geprüft.
- [ ] Commit und Push erfolgt; Übergabevermerk (Stand, Tests, offene Punkte, nächster Schritt) im WP-Eintrag.
