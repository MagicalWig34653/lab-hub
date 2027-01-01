# Roadmap und Arbeitspakete

Status: Entwurf, Stand 01.11.2026, ergänzt 25.11.2026 (Phasen 7–10); Statusspalte am 27.11.2026 gegen `git log` abgeglichen (je WP der Commit auf `main`; ohne Commit bleibt `offen`). **Nächste Arbeit zuerst:** PA1. Reihenfolge: Kern → DMS M1 → OCR/Suche → PWA + DMS-UI → Rechnungsmodul → Verknüpfung → Hardening. Aufwand: S ≈ 1 Agent-Session, M ≈ 2–4, L ≈ 5+ (Schätzungen, keine Zusage). **P** = parallelisierbar mit den genannten WPs (kein gemeinsamer Dateibesitz: Migrationen und `contracts/openapi.yaml` nur von einem Agent zugleich ändern, `AGENTS.md` Abschnitt 7).

Statusspalte pflegen: `offen` · `in Arbeit (Agent/Branch)` · `fertig (Commit)`. Jedes WP erfüllt die Definition of Done aus `AGENTS.md` Abschnitt 8; sie wird unten nicht wiederholt. Testkennungen `AK-<WP>-<n>`.

Ausgangsstand (vorhanden, getestet laut `deploy/README.md`/Tests): `migrate`, `schema_version`, `counters`/`CounterService`, `idempotency_keys`/`IdempotencyService`, `jobs`/`JobService` (Lease), `/health`, `/ready`, `HubConfig`, Deploy-Skripte (Compose real getestet, Swarm ungetestet).

## Übersicht

| Phase | WP | Titel | Abh. | Größe | Parallel | Status |
| --- | --- | --- | --- | --- | --- | --- |
| 0 Kern | K0 | Baseline: Build/Test verifizieren, CI-Skript | – | S | P zu allen | fertig (2ce99f6); F-03 offen |
| | K1 | Auth: Nutzer, Passkeys, Sitzungen, Einladung, Audit | K0 | L | P K4, D1 | fertig (4ee9d63; Übergabe `docs/handoff/WP-K1.md`) |
| | K2 | Mandanten, Mitgliedschaft, Rollen, Berechtigungen | K1 | M | | fertig (0260821; Übergabe `docs/handoff/WP-K2.md`) |
| | K2b | Bugfix: `GET /tenants/{tenant}` liefert Modulrechte wirksamer Module (Befund F4b) | K2, K3 | S | | fertig (1ab884d; Übergabe `docs/handoff/WP-K2b.md`) |
| | K3 | Modul-System (`HubModule`, Aktivierung, Guard) | K2 | M | P K4, K6 | fertig (83a9f4c; Übergabe `docs/handoff/WP-K3.md`) |
| | K4 | OpenAPI-Vertrag, Fehlerformat, Pagination, Vertragstest | K0 | M | P K1, D1 | fertig (fff8f2f, 01a8722; Übergabe `docs/handoff/WP-K4.md`) |
| | K5 | Kontakte und `links` | K2, K4 | M | P K6, K7 | fertig (435ab05, 8dbdb3d; Übergabe `docs/handoff/WP-K5.md`) |
| | K6 | Zähler-Erweiterung (transaktional, Schlüsselraum) | K0 | S | P K3, K5 | fertig (0c9af59; Übergabe `docs/handoff/WP-K6.md`) |
| | K7 | Events/Outbox, Webhooks | K3 | M | P K5 | fertig (Branch brain/webhooks-6c642911) |
| | K12 | Nutzerverwaltung (Karte 093FA4B6): Konten, eigene Firma, Einladung per Kennung, Verlassen; Server und MCP im ersten PR, Oberfläche im zweiten | K1, K2 | L | | fertig ([Handoff](handoff/WP-K12.md)) |
| 1 DMS M1 | D1 | ObjectStore (FS, DB, S3), `files`, Hash | K0 | M | P K1, K4 | fertig (235378a; S3 17.12., `docs/ANLEITUNG-S3.md`; Übergabe `docs/handoff/WP-D1.md`) |
| | D2 | DMS-Kern: Dokumente, Upload, Stammdaten, Papierkorb | K3, K5, D1 | L | | fertig (d356350; Übergabe `docs/handoff/WP-D2.md`) |
| 2 OCR/Suche | O1 | Job-Erweiterung, Ingest-Zustandsautomat, Worker-Befehl | D2 | M | | fertig (96cbed9; Übergabe `docs/handoff/WP-O1.md`) |
| | O2 | OCR-Worker, Textspeicherung, Archivversion | O1 | L | P S1 (Teil) | fertig (689cda0; Übergabe `docs/handoff/WP-O2.md`) |
| | S1 | DMS-Suche (tsvector, pg_trgm, Filter) | D2 (O2 für OCR-Text) | M | P F1 | fertig (25fc02e; Übergabe `docs/handoff/WP-S1.md`) |
| | S2 | Globale Suche im Kern | S1, K3 | M | P F2 | offen |
| 3 PWA | F1 | PWA-Gerüst, Login, Shell | K1, K4 | M | P D2, S1 | fertig (ba87814; Übergabe `docs/handoff/WP-F1.md`) |
| | F2 | Modul-Navigation, Mandantenwechsel, Einstellungen | F1, K3 | M | P S2 | fertig (538637a; Übergabe `docs/handoff/WP-F2.md`) |
| | F3 | Service Worker, Offline-Shell, Update | F1 | M | P F2, F4 | umgesetzt 23.12.2026 (siehe Status unter WP-F3) |
| | F4 | DMS-UI: Upload, Liste, Detail, Suche | F2, D2, S1 | L | P F3 | fertig (b70fab8; Übergabe `docs/handoff/WP-F4.md`) |
| | F4b | PWA an Backend-Stand (Verarbeitungsstatus, Durchsuchen, Quota/Unterbrechung) und echter E2E mit OCR-Worker | F4, O2, H6 | S | | fertig (1e41b5f), echter E2E nur mit lokalem Backend-Patch grün (Übergabe `docs/handoff/WP-F4b.md`) |
| 3b DMS vertiefen | D3 | Regeln, Vorschläge, Kontakt-Matching, Duplikate | O2, S1 | L | P F4 | fertig (47824cc, 677793e; Übergabe `docs/handoff/WP-D3.md`) |
| | D4 | Quellen: Mail-Ingest, Konsumordner, Share-API | O1 | L | P D3 | fertig (c490b6f; Übergabe `docs/handoff/WP-D4.md`) |
| | D7 | Dokumenterkennung (alle Arten, voll: Rechnung) im Mail-Eingang und OCR-Text; Mail als Original, HTML-Text | D3, D4 | L | | fertig (ea09a5f; Übergabe `docs/handoff/WP-D7.md`) |
| | D8 | Weitere Dokumentarten im Extraktor: Vertrag, Versicherung, Behörde/Steuer, Kontoauszug, Kassenbon mit eigenen Fakten | D7 | M | | fertig (f6b7828, 869696a; Übergabe `docs/handoff/WP-D8.md`) |
| | D9 | Backend-Lücken der Dokumentübersicht: Summe je Währung, Quelle am Dokument, Suche mit Extraktionswerten/-filtern/Sortierung, `has_open_suggestions`, Dashboard-Zähler | D7, D4, D6, F4c | M | | fertig (895c444; Übergabe `docs/handoff/WP-D9.md`) |
| | D5 | Revisionssicherheit: Löschkonzept, Prüf-Job, Export | D2 | M | P D3, D4 | fertig (5d6166e, 931b374; Übergabe `docs/handoff/WP-D5.md`) |
| | D6 | Paperless-Import | D2, D3 | M | P D5 | fertig (07cff9d; Übergabe `docs/handoff/WP-D6.md`); Prüfung gegen echte Instanz in PA1 |
| | F5 | DMS-UI: Prüfen, Regeln, Stammdaten, Papierkorb | F4, D3, D5 | M | | fertig (285fbba; Übergabe `docs/handoff/WP-F5.md`) |
| | F5b | DMS-UI: Quellen-Verwaltung, API-Tokens, Scanner-Hinweis, Dashboard-Karte | F5, D4 | S | | fertig (987579f; Übergabe `docs/handoff/WP-F5b.md`) |
| | F4c | Dokumentübersicht (alle Dokumentarten), Eingang, gegliederte Seitenleiste der App-Shell | F4, F5, F5b, D7 | M | | fertig (72290d6, c479f5c; Übergabe `docs/handoff/WP-F4c.md`) |
| | F4d | PWA an D8/D9: Summenzeile je Währung, Quelle (Spalte/Filter), Dashboard-Zähler aus `dms/stats`, serverseitiger Filter offene Vorschläge, Fakten je Art, Suchtreffer mit Art/Betrag | F4c, D8, D9 | S | | fertig (8040fa3), Gate siehe Übergabe `docs/handoff/WP-F4d.md` |
| 4 Rechnung | R0 | Spike: Linux-Build Rechenkern, Testvektoren | K0 | S | P ab Phase 0 | fertig (2ca868d; Übergabe `docs/handoff/WP-R0.md`) |
| | R1 | Stammdaten Rechnung | K3, K5, R0 | M | | fertig (fe32957; Übergabe `docs/handoff/WP-R1.md`) |
| | R2 | Belege, Berechnung, Finalisieren mit Hub-Zähler | R1, K6 | L | | fertig (b2600e8, 5a168bc; Übergabe `docs/handoff/WP-R2.md`) |
| | R3 | Zahlungen, Gutschrift, Umwandlung | R2 | M | | fertig (2938d2c; Übergabe `docs/handoff/WP-R3.md`) |
| | R2b | Auftrag ohne vorheriges Angebot: Herkunft `order_origin`, abgeleiteter Zustand `order_state` (offen, geliefert, abgerechnet) | R2, R3 | S | | fertig (Übergabe `docs/handoff/WP-R2b.md`) |
| | R4a | Sync-Vertrag und synthetische Beispiele (F-09, F-10) | R2 | S | P AB1 | fertig ([Handoff](handoff/WP-R4.md)) |
| | R4b | Erstübertragung und geprüfter Wechsel in den Hub-Modus | R4a, AB1, App-Anbindung | M | | Hub umgesetzt (AK-R4b-1 bis -3, Gerätebestätigung der Umschaltprobe WP-R4 am 02.12.2026), App-Wechsel offen (AK-R4b-4) |
| | R4c | Laufender Abgleich mit Revisionen und Löschmarkern | R4b, AB2 | M | P R6e | Hub-Seite fertig (Feed für Belege, Kontakte, Zahlungen, Verknüpfungen und Kern-Links mit Leserecht je Art, If-Match, Löschmarker, Cursor-Ablauf, Aufräumen, `client_ref` für Offline-Entwürfe; Übergabe `docs/handoff/WP-R4.md`), App-Adapter offen |
| | R5 | E-Rechnung Erzeugung (Server) | R2 | M | P R3, R4 | fertig (1a26598, CI-Lauf 46254753952; Übergabe `docs/handoff/WP-R5.md`), Steuerfragen F-40 offen |
| | R6a | Spike Renderer: Optionen (a)/(b)/(c) gegen Referenz-PDFs | R0 | M | P R1, R2 | fertig (35b8fe7), F-08 entschieden: Typst (Bericht `docs/spikes/WP-R6a/BERICHT.md`; Übergabe `docs/handoff/WP-R6a.md`) |
| | R6 | Server-Renderer und Layout-Engine (Pflicht, Linux), geteilt in R6b–R6e | R6a, R2 | L | | R6b, R6c und R6d fertig, drei Standardlayouts wählbar (4.12.2026), R6e offen (`docs/handoff/WP-R6-PLAN.md`) |
| | R6b | Typst-Werkzeugkette, Factur-X-Metadatenschritt, Standardlayout | R6a, R2 | M | | fertig (6e6c898, CI-Lauf 46029049038; Übergabe `docs/handoff/WP-R6b.md`) |
| | R6c | Render-Job `invoice.render`, Speicherung, PDF-Download | R6b | M | | fertig (12188bb, CI-Lauf 46046345610; Übergabe `docs/handoff/WP-R6c.md`) |
| | R6d | Layoutmodell V1, Parameter, Vorschau | R6c | M | | fertig (88dc278, CI-Lauf 46057812654; Übergabe `docs/handoff/WP-R6d.md`) |
| | R6e | Vorhandene Layouts über die Sync-Schnittstelle, neue Belege genau wie in der App | R6d, R4a (F-09, F-31) | L–XL | | offen |
| | R7 | Ausgaben, EÜR/USt-Berichte | R3 | L | | Backend umgesetzt (Ausgaben, EÜR, USt Soll/Ist, Herkunftsposten, Rechenweg je Kennzahl; `MODUL-RECHNUNG.md` Abschnitt 20, Übergabe `docs/handoff/WP-R7.md`), Kriterium 2 (Abgleich mit dem Referenzwerkzeug) erfüllt (04.12.2026), F-41/F-42 entschieden (06.12.2026), Opus-Rechtsprüfung und Backend-Rest (N1–N4, CSV/PDF, Steuerberater-ZIP, Ausgabenverknüpfung und Cursor) umgesetzt, UI in F6 |
| | R7b | Nicht abgebildete Steuerfälle: Rückzahlungen und Erstattungen, § 13b bei Eingangsleistungen, AfA/GWG (F-44) | R7 | M | | Backend umgesetzt (Rückzahlungen/Erstattungen, § 13b an der Ausgabe, AfA/GWG; `MODUL-RECHNUNG.md` Abschnitt 21, Übergabe `docs/handoff/WP-R7b.md`), GWG-Regel (F-44) und fachliche Freigabe offen, UI in F6 |
| | F6a | Schnitt der Rechnungs-UI: Belegliste, „Neues Angebot“ und „Neuer Auftrag“, Formular, Detail mit Finalisieren und Umwandeln | F2, R2b | S | | fertig (Übergabe `docs/handoff/WP-R2b.md`); Rest von F6 offen |
| | F6m | Stammdaten-UI: Belegtypen und Nummernserien (`/invoice/masters`), Standardsatz für frische Mandanten, Hinweis in Übersicht und Formular, Belegtyp-Auswahl im Formular | F6a, R1 | S | | fertig (E2E Mock und echtes Image im Docker-Workflow; Abnahme-Nachbesserung: Vergabestand, Zustände, Hinweise zu Kunden und Absender) |
| | F6b | Schnitt der Rechnungs-UI: Belegeditor für Entwürfe mit Live-Summenvorschau (Netto, USt je Satz, Brutto vom Server), PDF ansehen und herunterladen nach dem Finalisieren | F6a, R6 | M | | fertig (Übergabe `docs/handoff/WP-F6b.md`); Zahlungen, E-Rechnung und Berichte bleiben offen |
| | F6c | Seiten „Kunden“ (`/invoice/customers`) und „Absenderdaten“ (`/invoice/sender`), Kunde direkt am Beleg anlegen, Rückfrage zu fehlenden Angaben vor dem Abschließen einer Rechnung, dieselben Funktionen über MCP (Karte 0CED3CEF) | F6b | M | | fertig (E2E Mock und echtes Image im Docker-Workflow) |
| | F6d | Seite „Rechnungslayout“ (`/invoice/layouts`): eigenes Layout aus einer Layoutdatei, Logo, Schriften, Vorschau, Wahl für neue Rechnungen, dieselben Funktionen über MCP (Karte AD085754); Logo direkt im Standardlayout, ohne Layoutdatei (Karte 1EC875E5, `MODUL-RECHNUNG.md` Abschnitt 23); ausgelegt auf ein vorhandenes Layout, allgemeine Layouts folgen in F7 | F6c, R6d | L | | fertig (E2E Mock und echtes Image im Docker-Workflow) |
| | F6 | Rechnungs-UI (erstellen, bearbeiten, finalisieren, PDF, Zahlungen, Berichte) | F2, R2, R6; Berichte nach R7b | L | P R3.. | offen: Zahlungen, E-Rechnung und Berichte (fertig: F6a, F6m, F6b, F6c, Artikelseite Karte 3FC0EF22) |
| | F7 | Layout-Verwaltung und Designer in der PWA | F6, R6 | L | | offen |
| 5 Verknüpfung | X1 | Beleg↔Dokument, Events, Steuerberater-Export | D5, R3 | M | | Ausgabenverknüpfung und Steuerberater-ZIP in R7 Rest; Belegablage und Eingangsrechnungsvorschlag offen |
| 6 Hardening | H1 | Lizenzen (BoringSSL), SBOM, Abhängigkeitsprüfung | K0 | M | P ab Phase 0 | technisch fertig bis auf Image-Pakete (f8c212c, 4160389, 476b442, 04.12.: Inventar, Test, CI); OS-/Toolchain-Pakete der Images offen; F-03 Rechtsfrage offen |
| | H2 | Backup/Restore mit Hash-Verifikation | D2 | M | | fertig (c3c77fc; Übergabe `docs/handoff/WP-H2.md`) |
| | H3 | Datenschutz: Export/Löschung je Kontakt/Mandant | K5, D5 | M | | offen |
| | H4 | Update-/Swarm-Test real (Repliken, Rolling, Rollback) | K3, O2 | M | | offen |
| | H5 | Last-/Skalierungstest (Suche, OCR-Backlog) | S1, O2 | M | | offen |
| | H6 | Befunde Security-Review 07.11.2026 (Quota/Waisen-Blobs, merged_into-Prüfung, Idempotency-Hash bei Streams, Rate-Limit hinter Proxy, Audit-Trigger-Rechte) | O1, S1 | S | | fertig (306a73a; Übergabe `docs/handoff/WP-H6.md`) |
| | H7 | Flaky `testTwoWorkersCompleteEachRunExactlyOnce` (Hash-Ketten-Prüfung nicht atomar) und echte YAML-Prüfung des Vertrags in `scripts/ci.sh` | D5, H6 | S | | fertig (73cff2a; Übergabe `docs/handoff/WP-H7.md`) |
| | H8 | Migrationen mit normaler Einzelrolle: `018_audit_hardening` entzog TRIGGER, `dms_021_revision` scheiterte (`permission denied for table audit_log`); Folgemigration `019_audit_trigger_privilege` und Test mit nicht-privilegierter Rolle | H6, D5 | S | | fertig (0d86df0; Übergabe `docs/handoff/WP-H8.md`) |
| | H9 | PWA-Auslieferung durch das Backend (Dockerfile-Stufe, Static-Middleware, CSP/Header), Gesamtlauf Compose-Stack mit Browser-E2E, Umgebungsvariablen-Doku-Prüfung (`scripts/check-env-docs.sh`), ObjectStoreConfig-Validierung beim Start | F1, F4c, O2, D4, H8 | M | | fertig (a56d9f5; Übergabe `docs/handoff/WP-H9.md`; Replik-Proxy und Migrationsrolle nur dokumentiert) |
| | H10 | Befunde Security-Audit 08.11.2026: Extraktor-ReDoS (Frist, Kappung, begrenzte Quantoren, `extraction_timeout`), IMAP-Zielprüfung (nur DNS-Namen, SSRF-/Port-Sperre, Rebinding-Schutz, `target_not_allowed`), Meta-Refresh in HTML-Vorschau, Pfadpräfix `exp`/`exp2` und Manifest-Race, SecretBox >= 32 Byte, IMAP-Antwortgrenzen. Offen: **H10b** (Befund 5: API-Token an Mandant binden, braucht Migration und Vertragsänderung, nach D9) | D7, D8 | M | | fertig (fd5e8a7, 9eabc3f als H10a; Übergabe `docs/handoff/WP-H10.md`) |
| | H11 | Codex-Review 17.11.2026, hohe Befunde: Paperless-Zahlen außerhalb von Int64 (kein Absturz), Quota für Export-ZIP und OCR-Archivdatei (`storage_quota_exceeded`), Dateideskriptor des Filesystem-Stores bei Abbruch/Fehler schließen | H10 | S | | fertig (203fe0f; Übergabe `docs/handoff/WP-H11.md`) |
| | H10b | API-Token an genau einen Mandanten binden (Befund 5): `api_tokens.tenant_id` (Migration `dms_026_api_token_tenant`, Expand, nullable, Backfill bei genau einer Mitgliedschaft), Prüfung bei jeder Nutzung (fremder Mandant 404 `not_found`, ungebundenes Token 401 `api_token_unbound`), Vertrag und i18n. Contract-Schritt (NOT NULL) offen | H10, D4 | S | | fertig (6b5d93e; `docs/handoff/WP-H10b.md`); Contract-Schritt (NOT NULL) offen |
| | H12 | Codex-Befunde 7 und 10: Idempotency-Key mit Lease (`locked_at`, Takeover nach Ablauf, `executeAtomic`, `purgeExpired`; Migration `021_idempotency_lease`) und `DMSModule.onActivate` stößt die Job-Kette aktiver Quellen neu an | H10 | S | | fertig (d12d546; Übergabe `docs/handoff/WP-H12.md`) |
| | H13 | Codex-Befunde 5 und 6: Recovery-Codes-Erzeugung unter Nutzerzeilen-Sperre, Passkey-Login mit `FOR UPDATE` auf der Credential-Zeile (Zaehler faellt nie zurueck) | H12 | S | | fertig (c9f222c; Übergabe `docs/handoff/WP-H13.md`) |
| | H14 | Codex-Befunde 8 und 4: OCR-Retry nach Quarantäne durch Absturzschleife (Item `ocr_queued` mit Job `failed_permanent` gilt als fehlgeschlagen, Status `failed`/`lease_expired`) und generische Link-Route schützt `dms.document` (Modul aktiv, Mandant, Papierkorb 409, Berechtigung, Zeilensperre, `rev+1`; auch Entfernen/Rückgängig) | H10 | S | | fertig (f644e78, af8b90a; Übergabe `docs/handoff/WP-H14.md`) |
| | H15 | Codex-Befund 9: DMS-Detail speichert mit der rev des Formulars (`formRev`, nur von `fillForm` gesetzt), nicht mit der vom OCR-Polling aktualisierten; 412 zeigt Konflikt und Knopf „Aktuellen Stand laden“ | H14 | S | | fertig (89c18e6; Übergabe `docs/handoff/WP-H15.md`) |
| | H16 | Lastempfindliche Tests stabilisieren: `testIdempotencyMiddlewareParallelRunsWorkOnce` (Test-Fixture legte `idempotency_keys` ohne `locked_at` an, Takeover-Pfad lieferte 500 unter Last; jetzt echte Migrationen) und `testHugeInputIsBounded` (Wanduhr-Frist unter Last; jetzt Zeichenbudget deterministisch, Produktfrist unverändert) | H12, H10 | S | | fertig (0e902d1; Übergabe `docs/handoff/WP-H16.md`) |
| | H17 | Codex-Befund 8 (Rest): Scheitert ein `dms.ocr`-Job endgültig (Absturzschleife im Kern, Versuche erschöpft, `permanent`), setzt ein Trigger auf `jobs` (Migration `dms_027_ocr_quarantine_sync`, mit Backfill) den Ingest-Eintrag in derselben Transaktion auf `failed_permanent`; Übersicht zählt `failed` statt `queued`, Banner und Retry der PWA greifen, Retry bleibt einmalig (zweiter 409). Regression `DMSH17Tests` (kontrollierte Zeit per Lease in der Datenbank) und echtes E2E `scripts/e2e-dms-ocr-failure.sh` (Backend, Postgres, Worker-Prozess, ohne Mocks), Handoff `docs/handoff/WP-H17.md` | H14 | S | | fertig (1738d15; Übergabe `docs/handoff/WP-H17.md`) |
| 7 Struktur | ST1 | GitHub-CI (Backend mit Postgres, PWA, Vertrag; ohne Image/Release) | – | S | P zu allen | fertig (b07afd5; Übergabe `docs/handoff/WP-ST1.md`) |
|  | ST2 | Kern vom DMS-Modul entkoppeln (Job-Handler, Token-Scopes, Link-Schutz, Fehlertyp) | ST1 | M |  | fertig (7f53cff; Übergabe `docs/handoff/WP-ST2.md`) |
|  | ST3 | Swift-Targets `HubCore`/`HubModule*` (F-14) | ST2 | M | nicht parallel zu Backend-WPs | fertig (c913d79; Übergabe `docs/handoff/WP-ST3.md`) |
|  | ST4 | PWA Darstellung: System/Hell/Dunkel mit Einstellungsseite | – | S | P ST1–ST3 | fertig mit ST7 (488f6f6), Nachtrag 03.12.2026: Mock-E2E unter Produktions-CSP, `theme-color` vor App-Start, Bilder 1280/390 mit Kontrast (Übergabe `docs/handoff/WP-ST4.md`) |
|  | ST5 | PWA Grundbausteine: Fehlertexte, Versions-/Fähigkeitsprüfung, Betreiber-Modulschalter | ST4 | M | P ST2 | umgesetzt (Übergabe `docs/handoff/WP-ST5.md`) |
|  | ST6 | PWA-Namen: „LAB hub“, Module „docs“ und „invoice“ (F-01) | – | S | P ST1–ST3 | fertig (171461b; Übergabe `docs/handoff/WP-ST6.md`) |
|  | ST7 | PWA-Redesign nach Vorbild TimeTrack, Akzentfarbe je Benutzer | ST4 | M |  | umgesetzt (488f6f6, 1275fef; Übergabe `docs/handoff/WP-ST7.md`). Die Gestaltung ist seit 23.12.2026 durch das Laborglas des Nutzers ersetzt (Karte 703A0C3B), damit entfällt die Abnahme dieses Stands; Akzentfarbe, Hell/Dunkel und Aufbau bleiben |
|  | ST8 | Release- und Deploy-Kette wie Timetrack: Images amd64/arm64 nach GHCR (`:<sha>`, `:latest`, `-worker`), Release bei `v*`, Branch `deploy`, `settings.sh`, Swarm als Hauptweg | ST1 | M |  | fertig (b633e8d; Swarm- und Compose-Smoke amd64/arm64 in `docker.yml`, Anleitung `docs/DEPLOYMENT.md`) |
| 8 Scan-Bridge | BR1 | Hub: Scan-Aufträge, Geräte, Bridge-Routen, Scope und Rechte | ST2 | M |  | fertig (fa2707f, 14c16bf; Übergabe `docs/handoff/WP-BR1.md`) |
|  | BR2 | Bridge-Dienst (SANE, sane-airscan), Container, E2E mit `test`-Gerät | BR1 | L |  | fertig 04.12.2026 (`bridge/`, Image amd64/arm64 nur lokal und CI; Übergabe `docs/handoff/WP-BR2.md`) |
|  | BR3 | PWA: Scanner wählen und Scan starten | BR2, ST4 | M | P BR4 | fertig 05.12.2026 (Seite „Scannen“, `/dms/scan`; Übergabe `docs/handoff/WP-BR3.md`) |
|  | BR4 | Bridge-Betrieb, Lizenzhinweise, optionaler Ordner-Eingang (F-22) | BR2 | M | P BR3 | offen |
| 9 Ablösung | PA1 | Paperless-Import gegen echte Instanz (lokal, erfundene Daten) und Sicherheitsprüfung | D6 | M | P ST4 | fertig (bac77a2; Übergabe `docs/handoff/WP-PA1.md`; echter E2E gegen paperless-ngx 3.5.1 mit erfundenen Daten) |
|  | PA2 | PWA: Import anlegen, Trockenlauf, Bericht, Notizen | PA1, F2 | M |  | fertig (Übergabe `docs/handoff/WP-PA2.md`; E2E gegen echtes Backend und lokale paperless-ngx 3.5.1 mit erfundenen Daten) |
|  | PA3 | Probelauf mit API-Lese-Token gegen die echte Instanz und Inventur der Eingangswege (Nutzer) | PA1, PA2, PA7 (Teil 1) | S |  | offen |
|  | PA4 | Miniaturen (Worker, Route, Liste) | O2 | M | P PA2 | fertig (PR #41, 06.12.2026) |
|  | PA5 | Gespeicherte Ansichten, Mehrfachauswahl, Massenbearbeitung | F4c, S1 | L | P PA4 | umgesetzt (PR #42, 07.12.2026) |
|  | PA6 | Lücken aus dem Probelauf (Dateitypen, signierte PDFs, Import-Abbildung) | PA3 | M–L |  | offen |
|  | PA7 | Betriebsreife: Zielrechner, Restore, Zeitplan Prüflauf, Aufräumen Exporte | H2, H9 | M |  | fertig 28.11.2026 (PA7-1 bis PA7-3; Übergabe `docs/handoff/WP-PA7.md`) |
|  | PA8 | Vollimport, Parallelbetrieb, Umschalten (Nutzer) | PA3–PA7 | M |  | offen |
| 10 Modul-Apps | AB1 | Geräteanmeldung für Apps (Token mit Scopes, Widerruf) | ST2 | M |  | fertig ([Handoff](handoff/WP-AB1.md)) |
|  | AB2 | Änderungs-Feed für Zwischenstände | D2 | M | P AB1 | fertig |
|  | AB3 | Abgeleitete Fassungen (Anmerkungen) hochladen | D2, D5 | M |  | fertig (Hub-Seite) |
|  | APP-M0 | App „docs“: Anzeigename, Bundle-ID, Xcode-Projekt, gemeinsame Pakete, CI | F-33 (Rest) | S |  | offen |
|  | APP-M1 | iPhone/iPad: Anmeldung, Dokumentenscanner, Teilen, Eingang | APP-M0, AB1 | L |  | offen |
|  | APP-M2 | Finden, Klärstapel, Live Text, Mehrfenster, Scan über Bridge | APP-M1, AB2, BR2, PA4 | L |  | offen |
|  | APP-M3 | Native Mac-App, ImageCaptureCore, Continuity, Spotlight, App Intents | APP-M2 | L |  | offen |
|  | APP-M4 | Widgets, Steuerelemente, Sperrbildschirm, Live Activities, Mitteilungen, Handoff | APP-M2 | M | P APP-M3 | offen |
|  | APP-M5 | Dateien/Finder (File Provider), Quick Look, Miniaturen, Drucken | APP-M3, PA4 | L |  | offen |
|  | APP-M6 | Eigenständiger Modus, CloudKit, Verbinden mit Hub, Anmerkungen | APP-M3, AB3 | L |  | offen |
|  | APP-M7 | Foundation Models, Vision Pro, Watch, Push, eSCL direkt | APP-M4–M6 | L |  | offen |
|  | APP-I0 | App „invoice“: Konzept zum Anbinden an den Hub (eigene App je Modul) | APP-M1, R4a | S |  | offen |

Grundsatz: Hub ohne Swift-App nutzbar (`AGENTS.md`); die Rechnungsphase ist daher kein optionaler Anhang, sondern gleichwertig. Kritische Pfade: **DMS** K0 → K1 → K2 → K3 → D2 → O1 → O2 → S1 → F4; **Rechnung** R0 (Linux-Rechenkern) → R1 → R2 → R6a/R6 (Renderer) → F6 → F7; beide laufen nach K3 parallel (getrennter Dateibesitz). Früh parallel starten: K4, D1, K6, R0, H1, F1 (sobald K1/K4).

## Phase 0 – Kern

**WP-K0 Baseline (S).** Ziel: Bestehendes verifizieren und Lizenzbefund prüfen. Zusatzauftrag: in der aufgelösten `swift-nio-ssl`-Version (`Package.resolved`) `LICENSE` und Header der `CNIOBoringSSL`-Dateien auswerten (Anzahl Dateien mit altem OpenSSL-/SSLeay-Header, Apache-2.0, ISC; ISC unkritisch), Befehl und Ergebnis in `docs/LIZENZEN.md` dokumentieren, Rückfalloptionen laut `OFFENE-FRAGEN.md` F-03; Rechtsfrage bleibt nicht abschließend geklärt. Akzeptanz: `swift build`/`swift test` mit Scratch-Pfad laufen gegen lokales Postgres; falls `--build-system native` nötig, in `AGENTS.md` eintragen; `deploy/` unverändert lauffähig; `.env.example` vollständig. Test: vorhandene `HealthTests`, `PostgresTests` grün; Ergebnis in `README.md` notiert. Abh.: –.

*Übergabevermerk 01.11.2026:* `scripts/ci.sh` (shellcheck, `swift build`, `swift test`, Scratch-Pfad) lief grün: 11 Tests, 0 Fehler, davon 6 Postgres-Tests gegen lokales Postgres 17; kein `--build-system native` nötig (Swift 6.4.2, macOS arm64). `.env.example` vervollständigt. `deploy/` unverändert, **nicht** erneut ausgeführt. Lizenzbefund (`docs/LIZENZEN.md`): 323 von 643 CNIOBoringSSL-Dateien mit altem OpenSSL-Header, 2.37.5 ist die neueste Version; F-03 braucht Nutzerentscheidung. Nächster Schritt: K4, K6, D1, R0 (parallel möglich), dann K1.

**WP-K1 Auth (L).** Ziel: Nutzer, Passkeys, Sitzungen. Details `ARCHITEKTUR.md` 4.1; Vorbild-Dateien dort. Akzeptanz: AK-K1-1 Setup-Token-Bootstrap des ersten Nutzers; K1-2 Passkey-Registrierung/-Login mit virtuellem Authenticator; K1-3 Einladung, Einmal-Link, Ablauf; K1-4 Recovery-Codes einmalig; K1-5 Sitzung gilt auf zweiter Instanz; K1-6 Rate-Limit instanzübergreifend (DB); K1-7 „alle Geräte abmelden“; K1-8 Audit-Einträge ohne Nutzdaten, Tabelle append-only (UPDATE scheitert). Test: XCTVapor + Postgres, virtueller Authenticator als Testhilfe, Zwei-Instanzen-Test. Migrationen `users`, `passkey_credentials`, `sessions`, `invitations`, `recovery_codes`, `audit_log`. Offen: F-04, F-05.
*Status WP-K1: AK-K1-1…8 umgesetzt und getestet (Branch wp-K1); offen: Notfall-Passwort, API-Tokens mit Scopes, Proxy-Vertrauen fürs Rate-Limit, siehe `docs/handoff/WP-K1.md`.*

**WP-K2 Mandanten und Rechte (M).** Ziel: `tenants`, `memberships`, Rollen, Berechtigungen (`ARCHITEKTUR.md` 4.2). Akzeptanz: AK-K2-1…3 (dort). Test: generierte Matrix Rolle×Berechtigung×Route; Mandantentrennung mit zwei Mandanten und fremden IDs (404). Abh.: K1.

*Status WP-K2: AK-K2-1 und AK-K2-2 umgesetzt und getestet (Branch wp-K2); AK-K2-3 (RLS-Spike, F-15) nicht durchgeführt, siehe `docs/handoff/WP-K2.md`.*

**WP-K3 Modul-System (M).** Ziel: `HubModule`, Registry, `tenant_modules`, `ModuleGuard`, `/api/v1/modules`, Beispielmodul `ping` (nur Test). Akzeptanz: AK-K3-1…6 (`ARCHITEKTUR.md` 3.5). Test: Zwei-Instanzen-Aktivierung, Guard-Test über alle Routen, Migration deaktivierter Module. Abh.: K2. ADR 0004 auf „akzeptiert“ setzen, wenn Nutzer bestätigt.

*Status WP-K3: AK-K3-1…6 umgesetzt und getestet (Branch wp-K3); Aufteilung in Swift-Targets (F-14) mit WP-ST3 erledigt; offen: Events/Jobs/Suchindex-Hook im Protokoll, siehe `docs/handoff/WP-K3.md`.*

**WP-K4 API-Vertrag (M).** Ziel: `contracts/openapi.yaml`, Problem-Details-Fehler, Cursor-Pagination-Helfer, `Idempotency-Key`-Middleware (nutzt `IdempotencyService`), `X-Request-Id`, Versionsendpunkt. Akzeptanz: AK-K4-1…3 (`ARCHITEKTUR.md` Abschnitt 5). Test: Vertragstest Routen↔Vertrag (Vorbild `timetrack-backend/Tests/.../Contract/`), Pagination-Parallelitätstest. Abh.: K0.

**WP-K5 Kontakte und Links (M).** Akzeptanz: CRUD mit Mandantentrennung; Dubletten-Hinweis (USt-ID/IBAN); Merge mit Umschreiben der `links` und Audit; `links` mit Quelle, Umkehrbarkeit (Löschen = Eintrag mit `removed_at`, nicht still). Test: Merge-Test, Mandantentrennung, Rechte. Abh.: K2, K4.

**WP-K6 Zähler (S).** Akzeptanz: `CounterService.next(on: tx)` innerhalb fremder Transaktion; Rollback gibt Nummer frei (Zählerstand rollt zurück); `ensureAtLeast(tenant,key,value)` für Importe mit Audit; Test mit 2 Verbindungen parallel 1000 Nummern ohne Doppel/Lücke. Abh.: K0.

**WP-K7 Events/Outbox/Webhooks (M).** Akzeptanz: AK-K7-1…3 (`ARCHITEKTUR.md` 4.9); Webhook-Signatur, Retry/Backoff, SSRF-Schutz getestet; `LISTEN/NOTIFY` als Weckruf. Abh.: K3.
*Status WP-K7 (24.12.2026): umgesetzt und getestet (`WebhookTests.swift`): Kern-Outbox `events`, `webhook_endpoints`, `event_deliveries` (Migration `029_events_webhooks`), Job `webhook.deliver`, API und Vertrag, keine Oberfläche, keine MCP-Werkzeuge. Ereignisse: `dms.document.classified`, `invoice.document.finalized`. Offen: Zustellung an Module (kommt mit dem ersten Modul, das ein Ereignis abnimmt), Aufräumen alter Ereignisse, PWA-Live-Updates, weitere Ereignisarten; Tabelle `dms_event_outbox` wird nicht mehr beschrieben und später entfernt (Contract-Schritt).*

*Nachtrag B970F69A (29.12.2026): Einstellungen → Verbundene Dienste und die MCP-Werkzeuge setzen AK-K7-4/5 mit denselben Mandantenrechten um. Stand und Tests stehen in [der Übergabe zu WP-K7](handoff/WP-K7.md).*

## Phase 1 – DMS M1

**WP-D1 ObjectStore (M).** Ziel: Protokoll `ObjectStore`, Implementierungen FS und DB (`bytea`/Large Object), S3 (nach F-06 priorisieren), Tabelle `files`. Akzeptanz: AK-D1-1 Contract-Test gegen alle Backends (put/get/exists/delete, Hash-Prüfung, Streaming ohne Vollpuffern bei 1 GiB synthetisch, Speicherverbrauch begrenzt); D1-2 `put` mit falschem Hash scheitert; D1-3 gleiche Bytes → eine Speicherung (Dedup); D1-4 FS-Backend nur mit Konfigurationswarnung bei Replikas>1 (Test der Konfigurationsprüfung). Test: S3 gegen lokalen Garage/MinIO in Testprofil (Docker), sonst übersprungen mit Ausgabe. Abh.: K0. **P**.
*Status WP-D1: Protokoll, FS, DB, `files` fertig und getestet (Branch wp-D1); S3 seit 17.12.2026 (Karte 72787880): `S3ObjectStore` gegen lokales Garage in `scripts/ci-backend.sh`, Einrichtung `docs/ANLEITUNG-S3.md`; welcher S3-Server im Cluster läuft, ist offen.*

**WP-D2 DMS-Kern (L).** Ziel: Tabellen `dms_*` (Dokument, Dateien, Typ, Tag/Gruppe, Pfad, Felder, Papierkorb), Upload-Route, Audit, Events, Berechtigungen (`MODUL-DMS.md` Abschnitte 3, 4.1, 7, 9). Akzeptanz: AK-D1 (Modul gesamt, Upload), AK-D8, Papierkorb/Restore, ASN-Vergabe atomar (AK-D7), Original per DB-Constraint unveränderlich (AK-D-REV-1), Mandantentrennung. Test wie genannt, plus Zwei-Instanzen-Upload. Abh.: K3, K5, D1.
*Status WP-D2: AK-D1 (Upload, ohne Event), AK-D7, AK-D8, AK-D-REV-1, Papierkorb/Restore, Mandantentrennung, Rechte je Route, Zwei-Instanzen-Upload umgesetzt und getestet (Branch wp-D2); offen: Events (K7), `purge`, Versionen, Archiv-/Thumbnail-Erzeugung (O2), siehe `docs/handoff/WP-D2.md`.*

## Phase 2 – OCR und Suche

**WP-O1 Ingest-Automat und Worker-Befehl (M).** Ziel: `dms_ingest_items` mit Zustandsautomat, `jobs.priority` (Migration, Expand-Regel), `App worker --kinds …`, Graceful Shutdown gibt Leases frei (`JobService.release`), Lease-Erneuerung. Akzeptanz: AK-O1-1 jeder Zustandsübergang idempotent (Wiederholung ohne Effekt); O1-2 Kill -9 eines Workers → Job nach Lease-Ablauf von anderem; O1-3 Poison-Job nach 3 Versuchen `failed_permanent`; O1-4 SIGTERM gibt Lease frei. Test: Mehrprozess-Test mit zwei Worker-Prozessen/Verbindungen. Abh.: D2.

**WP-O2 OCR (L).** Ziel: Job `dms.ocr` (`MODUL-DMS.md` 5.2, ADR 0006), Textextraktion, `dms_document_texts`, Archivversion, Worker-Image. Entscheidung F-07 nötig (Empfehlung Tesseract/ocrmypdf). Akzeptanz: AK-O2-1 synthetisches Scan-PDF (selbst erzeugte Bilder mit bekanntem Text) → Text enthält Soll-Wörter (Wortfehlerrate ≤ Schwelle, Schwelle im Test festlegen); O2-2 PDF mit Textschicht ohne OCR extrahiert; O2-3 Original bleibt byte-identisch; O2-4 Zeit-/Speicherlimit greift (Bombentest); O2-5 Worker schreibt nicht außerhalb `tmpfs` (Test mit read-only Root im Container); O2-6 AK-D2 (zwei Worker, genau einmal). Abh.: O1.

*Status WP-O2: umgesetzt und getestet (Branch wp-O2): Job `dms.ocr`, Textschicht ohne OCR, ocrmypdf/Tesseract (deu, eng) mit PDF/A-2b-Archivversion, Zeit-/Seiten-/Speicherlimit, `GET …/documents/{id}/processing`, `ingest_item_id` in der Upload-Antwort, `Dockerfile.worker`, Compose-Dienst `worker` (Swarm nur Syntax); AK-O2-1…6 siehe `docs/handoff/WP-O2.md`. F-07/F-21 nach Empfehlung als Annahme umgesetzt (Nutzerbestätigung offen).*

**WP-S1 Suche (M).** `MODUL-DMS.md` Abschnitt 6, ADR 0005. Akzeptanz: AK-S1-1 Wortstamm („Rechnung“↔„Rechnungen“); S1-2 Tippfehler per Trigram; S1-3 Phrase/Operatoren (`websearch_to_tsquery`); S1-4 Filter + Facetten; S1-5 Mandant/Berechtigung je Treffer; S1-6 Qualitätskorpus (200 synthetische Texte) Recall@10-Schwelle, Ergebnis dokumentiert; S1-7 Antwortzeit bei 100 000 synthetischen Dokumenten dokumentiert (kein hartes Ziel, Messwert in ADR 0005 nachtragen). Abh.: D2. **P** F1.
*Status WP-S1: AK-S1-1…7 umgesetzt und getestet (Branch wp-S1); Messlauf S1-7 nur mit `LH_SEARCH_PERF=1`, Messwerte in ADR 0005; offen: OCR-Text (O2), Objektfreigaben je Treffer (grants), Text-Tippfehler, siehe `docs/handoff/WP-S1.md`.*

**WP-S2 Globale Suche (M).** Kern `search_documents`, `SearchIndexing`-Protokoll, Endpunkt `GET /search`. Akzeptanz: Kontakte und DMS-Dokumente in einer Trefferliste, Treffer ohne Berechtigung fehlen, deaktiviertes Modul fehlt. Abh.: S1, K3.

## Phase 3 – PWA und DMS-UI

**WP-F1 PWA-Gerüst (M).** `FRONTEND.md` Abschnitte 2, 3, 5, 12: Projekt anlegen, shadcn-Basis, Login/Passkey, Guard, API-Client, i18n de/en, Mock-Backend, Build ins Backend-Image. Akzeptanz: AK-F1-1 `npm run check`/`test` grün; F1-2 E2E: Einladung → Passkey → Dashboard gegen echtes Backend; F1-3 `npm run build` erzeugt statisches Bundle, Backend liefert `/` und Deep-Link-Fallback; F1-4 i18n-Vollständigkeitstest. Abh.: K1, K4.

*Status WP-F1: AK-F1-1…4 umgesetzt und getestet (Branch wp-F1); Backend-Auslieferung und Dockerfile-Stufe sind nur als Vorschlag im Handoff, siehe `docs/handoff/WP-F1.md`.*

**WP-F2 Modulnavigation (M).** AK-F2-1…3 (`FRONTEND.md` 4), Mandantenwechsel, Einstellungsseiten (Profil, Passkeys, Sitzungen, Module). Abh.: F1, K3.
*Status WP-F2: umgesetzt und getestet (Branch wp-F2): Modulnavigation, Mandantenwechsel, Einstellungen (Profil, Passkeys, Recovery-Codes, Sitzungen, Module, Mitglieder/Einladungen), Platzhalter `/dms`; siehe `docs/handoff/WP-F2.md`.*

**WP-F3 PWA/Offline (M).** AK siehe `FRONTEND.md` Abschnitt 7; Manifest, Icons, Service Worker, Update-Hinweis. Test: Playwright-PWA-Lauf. Abh.: F1.

*Status WP-F3 (23.12.2026): umgesetzt; `pwa/e2e-mock/pwa.spec.ts` belegt Installierbarkeit, Offline-Hinweis, Cache ohne private Daten und Update-Hinweis. Beschreibung: `FRONTEND.md` Abschnitt 7.*

**WP-F4 DMS-UI (L).** Upload (Dropzone, Fortschritt), Liste + Suche + Filter, Detail + Vorschau, Metadaten bearbeiten, Papierkorb. Akzeptanz: AK-F4-1 E2E Upload → Verarbeitung abgeschlossen → Treffer in Suche; F4-2 a11y (axe) ohne serious/critical; F4-3 Tastaturbedienung der Liste; F4-4 Fehlerzustände (Quarantäne, Duplikat) sichtbar. Abh.: F2, D2, S1.

*Status WP-F4: AK-F4-1…4 gegen das Mock-Backend umgesetzt und getestet (Branch wp-F4), E2E gegen das echte Backend nicht gelaufen; offen: Verarbeitungs-/Quarantänestatus (Backend-Route fehlt, O2), Datumsfilter/Facetten ohne Suchbegriff, siehe `docs/handoff/WP-F4.md`.*

*Status WP-F4b: PWA auf Verarbeitungsstatus (`…/processing`, `…/processing/retry`), Durchsuchen über `…/search`, `storage_quota_exceeded`/`upload_interrupted` umgestellt; Mock-E2E und Vitest grün; echter E2E (`npm run test:e2e:dms`, echtes Backend + OCR-Worker im Container) belegt Upload bis Papierkorb, aber nur mit einem lokalen, nicht committeten Backend-Patch: `GET /tenants/{tenant}` liefert keine Modulberechtigungen (`dms.*`), die PWA zeigt allen Rollen „Berechtigung fehlt“. Siehe `docs/handoff/WP-F4b.md`.*

**WP-D3 Regeln und Vorschläge (L).** `MODUL-DMS.md` 5.4, Tabellen `dms_rules`, `dms_suggestions`, `dms_duplicates`; Kontakt-Matching. Akzeptanz: AK-D5, deterministische Vorschläge, Trockenlauf, Regex-Zeitlimit-Test, Duplikat-Stufen 1–2. Abh.: O2, S1.
*Status WP-D3: umgesetzt und getestet (Branch wp-D3): Regeln (CRUD, Bedingungen Text/Regex/Absender/Dateiname/Quelle, Priorität, Version), Trockenlauf, Vorschläge mit Begründung und Konfidenz (Annehmen/Ablehnen, Audit), Kontakt-Matching (IBAN, USt-ID, Alias, Name), `auto` nur je Regel ausdrücklich, Duplikate Stufe 1 (Hash) und 2 (Text-Hash, Shingles, pg_trgm-Titel); Migration `dms_020_rules`; AK-D3-1…13 siehe `docs/handoff/WP-D3.md`. Offen: Extraktionskandidaten Betrag/IBAN/Rechnungsnummer, Tippfehler im Kontakt-Matching, Regeln für Mail-Absender erst mit D4.*

**WP-D4 Quellen (L).** Mail-Ingest (IMAP-Polling mit Lease), Konsumordner (Stabilitätsprüfung), Share-/Scan-API. Akzeptanz: AK-D3 plus Mail-Test gegen lokalen Test-IMAP-Server (Docker, synthetische Mails); Geheimnisse nie in DB/Log. Abh.: O1. Offen: F-22.
*Status WP-D4: umgesetzt und getestet (Branch wp-D4; Migrationen `dms_022_sources` und Kern `020_api_tokens`): Mail-Ingest per IMAP-Polling (implizites TLS, eigener schlanker Client, Passwort AES-256-GCM mit `SECRET_KEY`, Job-Kette `dms.mail.poll` mit Lease, Idempotenz über Message-ID + Anhang-Hash, Absender für `sender_contains`, Mail danach gelesen/verschoben, nie gelöscht), Konsumordner (`dms.folder.scan`, Stabilitätsprüfung über zwei Messungen, `processed/`/`failed/`, Worker-Volume pro Mandant), Share-/Scan-API mit persönlichem API-Token (Minimalstand F-05, Scope `dms.upload`), Quellen-Verwaltung (`dms.source.*`, Test-Verbindung, letzter Lauf); Mail-Tests gegen GreenMail in Docker; Worker-Deploy mit allen fünf Job-Arten (Compose real getestet, Swarm nur Syntax). Offen: SSRF-Beschränkung (nur `DMS_MAIL_HOST_ALLOWLIST`), STARTTLS/OAuth2, PWA-Seiten, Neuverschlüsselung bei Schlüsselwechsel, F-22 SMB/FTP-Brücke; siehe `docs/handoff/WP-D4.md`.

**WP-D5 Revisionssicherheit (M).** `MODUL-DMS.md` Abschnitt 8: AK-D-REV-1…4, Prüf-Job, Export-Job (ZIP + Index + Manifest). Abh.: D2.
*Status WP-D5: umgesetzt und getestet (Branch wp-D5; Migration `dms_021_revision`): Aufbewahrung je Dokumenttyp (konfigurierbar, GoBD-orientiert, keine Konformitätszusage), Löschsperre, Purge nur aus Papierkorb nach Frist/ohne Sperre/ohne Verknüpfung mit Löschprotokoll und Blob-Referenzprüfung, Hash-Kette des DMS-Audits (F-16), Prüf-Job `dms.verify`, Export-Job `dms.export` (ZIP + index.csv + manifest.json mit SHA-256), 231 Tests grün; offen: Deploy der Worker-Arten, Zeitplaner, Alarmkanal; siehe `docs/handoff/WP-D5.md`.*

*WP-D5b (28.11.2026, Befund PA3V „Karte 3“): `dms.verify` löscht Blobs ohne `files`-Zeile und `tmp:`-Staging-Teile nach 24 h Schonfrist (DB-Zeit) unter der Blob-Sperre und zählt sie im Bericht (`report.orphans`); Migration `023_object_chunk_age`; Zwei-Instanzen-Test mit laufendem Upload. Offen: Anzeige in der PWA. Übergabe `docs/handoff/WP-D5b.md`.*

**WP-D7 Dokumenterkennung (L).** Allgemeiner, deterministischer Extraktor (Detektoren je Dokumentart, voll ausgebaut `invoice`, einfach `reminder` und Stichwortarten, Fallback `other`), Fakten mit Fundstelle/Konfidenz/Begründung, Tabelle `dms_extractions`, Vorschläge (nie still angewendet), Felder in Liste/Details/Filter/Sortierung, `DocumentFacts` + Outbox für spätere Module; Mail-Original (.eml), Anhänge verknüpft, HTML-Text im Index. Abh.: D3, D4.
*Status WP-D7: umgesetzt (Branch wp-D7, Handoff `docs/handoff/WP-D7.md`, Migration `dms_024_extraction`): AK-D7-1…17, Korpus mit 42 synthetischen Fällen (Precision 1,0, Recall 1,0 für „Rechnung“). Offen: Hervorhebung/UI (PWA), Rechnungsmodul-Anbindung (X1) über `DocumentFacts`, HTML-zu-PDF-Rendern (spätere Option).*

**WP-D6 Paperless-Import (M).** `MODUL-DMS.md` Abschnitt 10, AK-D9, nur synthetische Fixture. Abh.: D2, D3. Offen: F-23.
*Status WP-D6: umgesetzt (Branch wp-D6, Handoff `docs/handoff/WP-D6.md`): Export-Verzeichnis (D6a) und REST-API (D6b) mit Trockenlauf/Bericht, idempotent und fortsetzbar, Abbruch, ASN über `ensureAtLeast`, Worker-Job `dms.import.paperless` mit Lease; synthetische Fixture + Mock-API. Nicht gegen eine echte Instanz verifiziert, F-23 wie vorgeschlagen umgesetzt (Annahme bis Bestätigung).*

**WP-F5 DMS-UI vertiefen (M).** Prüf-Warteschlange mit Vorschlägen, Regeln mit Trockenlauf, Tag-Pflege/Merge, Quellen, Papierkorb/Löschkonzept, Export. Abh.: F4, D3, D5.
*Status WP-F5: umgesetzt (Branch wp-F5, Handoff `docs/handoff/WP-F5.md`): Prüf-Warteschlange (Tastatur, Stale-Hinweis), Regeln mit Trockenlauf, Duplikate, Stammdaten, Papierkorb/Löschkonzept mit Purge-Bestätigung, Integritätsprüfung, Export; Mock-E2E und echter E2E (Regel -> Scan -> Vorschlag -> annehmen) grün. Quellen-Verwaltung (D4) nicht gebaut; Tag-Merge, Neu-Klassifikation und Zeitplan haben keine Backend-Route. Befund: Migration `dms_021` scheitert bei einer einzelnen, nicht-privilegierten Datenbankrolle nach `018_audit_hardening`.*

**WP-F5b DMS-UI Quellen und API-Tokens (S).** Quellen-Verwaltung (Mail/IMAP, Konsumordner) mit Verbindungstest, letztem Lauf, Fehlercodes; API-Tokens (einmalige Anzeige, Widerruf); Seite „Scanner einrichten“; Dashboard-Karte „Verarbeitung“. Abh.: F5, D4.
*Status WP-F5b: umgesetzt (Branch wp-F5b, Handoff `docs/handoff/WP-F5b.md`); Befunde und fehlende Routen siehe Handoff.*

**WP-F4c Dokumentübersicht und Eingang (M).** Eigene tabellarische Übersicht für alle Dokumentarten (Art, Betrag, Fälligkeit, Referenz, Status; Presets, Filter, Sortierung, Suche), Detail mit erkannten Fakten und Mail-Vorschau, Eingangsansicht, gegliederte Seitenleiste für die ganze Shell. Abh.: F4, F5, F5b, D7.
*Status WP-F4c: umgesetzt (Branch wp-F4c, Handoff `docs/handoff/WP-F4c.md`); fehlende Backend-Felder siehe Handoff.*

## Phase 4 – Rechnungsmodul

(Details `MODUL-RECHNUNG.md`. Vollständigkeit ohne App: Belege erstellen/bearbeiten/finalisieren, Nummern, PDF, E-Rechnung, Zahlungen, Berichte. Entscheidungen F-08/F-27/F-31 neu bewertet, F-09 am 28.11.2026 entschieden (automatischer Abgleich), F-26 offen.)

**WP-R0 Spike Rechenkern (S–M).** Ziel: Rechenkern der bisherigen App (mit Nummernformat, Berichten und E-Rechnung ohne Rendering) unter Linux bauen und testen; bei Erfolg Auslagerung in gemeinsames SwiftPM-Repo planen, sonst Neuimplementierung gegen Testvektoren. Akzeptanz: dokumentiertes Ergebnis (Ja/Nein, nötige Änderungen) in `MODUL-RECHNUNG.md`; gemeinsame synthetische Testvektoren (JSON). Teststrategie: Docker `swift:6.2` Build der Pakete. Abh.: K0. **P**.
*Status WP-R0: abgeschlossen; 50 synthetische Testvektoren; siehe `MODUL-RECHNUNG.md` Abschnitt 12 und `docs/handoff/WP-R0.md`. F-27 entschieden (07.11.2026): Neuimplementierung gegen die Vektoren.*

**WP-R1 Stammdaten (M).** Einstellungen, Steuerzeiträume, Serien, Belegtypen, Artikel. Mandantentrennung/Rechte. Abh.: K3, K5, R0.
*Status WP-R1: umgesetzt (Modul `invoice`: Einstellungen/Absender, Steuerzeiträume, Belegtypen, Nummernserien über den Kernzähler, Artikel; Details und Annahmen `MODUL-RECHNUNG.md` Abschnitt 13 und `docs/handoff/WP-R1.md`). Nächster Schritt: WP-R2 (Belege, Finalisieren).*

**WP-R2 Belege und Finalisieren (L).** Entwurf CRUD, Positionen, Berechnung (Konformität mit Testvektoren), Zustandsautomat, Finalisieren mit Hub-Zähler; Invarianten per DB (`MODUL-RECHNUNG.md` Abschnitte 2, 4). Akzeptanz: AK-R4 (50 parallele Finalisierungen, zwei Instanzen), Final unveränderlich (SQL-Test), Idempotenz. Abh.: R1, K6.
*Status WP-R2: umgesetzt (Rechenkern gegen die Testvektoren, Beleg-Entwurf CRUD mit Serversummen, Finalisieren mit Hub-Zähler in einer Transaktion, Unveränderlichkeit per Trigger, AK-R4 mit 50 parallelen Finalisierungen über zwei Instanzen; Details `MODUL-RECHNUNG.md` Abschnitt 14 und `docs/handoff/WP-R2.md`). Nächste Schritte: R3 (Zahlungen, Gutschrift), R5, R6a.*

*Karte 32A6A6AE: Gemeinsame Begrenzung für Belege, offene Posten, Belegverknüpfungen, Fremdaufträge und Stammdaten. Stand und Prüfnachweise in [der Übergabe](handoff/Karte-32A6A6AE.md).*

**WP-R3 Zahlungen, Gutschrift, Umwandlung (M).** Skonto, Zuordnung nie still, Verknüpfungen Beleg↔Beleg. Abh.: R2.
*Status WP-R3: umgesetzt (Zahlungen mit Skonto, Zuordnung nur nach Bestätigung, Gutschrift, Umwandlung, Verknüpfungen, Salden gegen die Testvektoren, E2E über HTTP gegen Postgres; Details `MODUL-RECHNUNG.md` Abschnitt 15 und `docs/handoff/WP-R3.md`). Skontoregeln sind Annahme (F-32). Nächste Schritte: R4, R5, R6a, danach Bankimport (R3b), R7.*

**WP-R4 Übernahme und Abgleich mit der bisherigen App.** F-09 und F-10 sind entschieden. Die App verbindet sich mit dem Hub und übernimmt den Bestand direkt über die Sync-Schnittstelle. Der vollständige Ablauf folgt [RECHNUNGS-SYNC.md](RECHNUNGS-SYNC.md) und MODUL-RECHNUNG.md Abschnitt 8.

| Teil | Inhalt und Abhängigkeiten | Akzeptanz |
| --- | --- | --- |
| R4a | Versionierter Sync-Vertrag mit Schema und synthetischen Beispielen, nach R2 | AK-R4a-1: Zwei Mandanten mit überlappenden Quell-IDs bestehen die Schemaprüfung, ungültige Daten scheitern, Anhangsgröße und SHA-256 stimmen. AK-R4a-2: Belegsummen und Steuersummen stimmen mit dem Hub-Rechenkern überein bzw. weisen den im Beispiel eingebauten Cent-Unterschied genau aus. |
| AB1 | Geräteanmeldung als eigenes WP (Phase 10); danach App-Anmeldung als Teil der App-Anbindung | Siehe AK-AB1-1 bis -4. Übertragung erfordert einen zum Rechnungsmodul und Mandanten berechtigten Zugang. |
| R4b | Probelauf und Erstübertragung nach R4a und AB1; der Wechsel benötigt die App-Anbindung | AK-R4b-1: Probelauf meldet Konflikte und Summenabweichungen ohne Fachschreibzugriff. AK-R4b-2: Zwei Instanzen übertragen denselben Bestand höchstens einmal. Nummern, Summen, Zeitstempel und Original-PDF-Hashes bleiben gleich. Ein Fehler rollt die gesamte fachliche Übernahme zurück. AK-R4b-3: Je Mandant und Serie bleibt der höchste Zählerstand erhalten, auch bei konkurrierender Finalisierung. Rechte und Mandantentrennung sind getestet. AK-R4b-4: Mit synthetischem Bestand und simuliertem Abbruch belegt die App den Wechsel nach bestätigter Übernahme und iCloud-Schreibstopp auf allen Geräten. |
| R4c | Laufender Abgleich nach R4b mit AB2 als Basis des Änderungs-Feeds | AK-R4c-1: Wiederholte und unterbrochene Abrufe führen am gleichen Cursor ohne Lücken oder Doppelanwendung weiter. AK-R4c-2: Veraltete Revisionen erzeugen einen sichtbaren Konflikt, Löschmarker wirken nur auf löschbare Objekte. Mandanten bleiben getrennt. AK-R4c-3: Offline vorgemerkte Entwürfe werden später abgeglichen, die Nummer kommt beim Online-Finalisieren vom Hub. |

*Stand WP-R4: R4c Hub-Seite umgesetzt (Änderungs-Feed für Belege, Kontakte, Zahlungen, Verknüpfungen und Kern-Links mit Leserecht je Art, Cursor, `If-Match`, Löschmarkern, Cursor-Ablauf und Aufräumen; `client_ref` für offline vorgemerkte Entwürfe), AK-R4c-1 bis AK-R4c-3 im Hub belegt; App-Adapter und Umschaltprobe stehen aus (Schnittstellenvorschlag: [UMSCHALTPROBE-ENTWURF](UMSCHALTPROBE-ENTWURF.md)). R4a umgesetzt, [Handoff](handoff/WP-R4.md). AB1 ist umgesetzt ([Handoff](handoff/WP-AB1.md)). Der Hub liefert Probelauf und Erstübertragung aus R4b. Der Adapter und die Umschaltprobe auf der App-Seite stehen aus. Layouts folgen separat in R6e.*

**WP-R5 E-Rechnung (M).** Erzeugung CII/XRechnung aus finalem Beleg; Validierung nach F-26. Abh.: R2.

*Status WP-R5: umgesetzt (29.11.2026, CI-Lauf 46254753952, `docs/handoff/WP-R5.md`, `MODUL-RECHNUNG.md` Abschnitt 18): der Render-Job erzeugt beim ersten Rendern CII nach EN 16931 (im PDF als `factur-x.xml`) und XRechnung 3.0, speichert beide unveränderlich, Abruf `GET …/documents/{id}/e-invoice`. KoSIT-Validator nur in Tests und CI. Offen F-40 (Steuerkategorien Kleinunternehmer und 0 %, Absender ohne USt-IdNr., Ablehnen beim Finalisieren): in diesen Fällen entsteht keine E-Rechnung. Oberfläche (Käuferreferenz, Download) fehlt noch.*

**WP-R6a Spike Renderer (M).** Ziel: Entscheidungsgrundlage F-08: Optionen (a) Swift-Portierung des App-Renderers mit Swift-PDF-Bibliothek, (b) HTML/CSS + headless Chromium, (c) Typst-Pipeline. Akzeptanz: je Option dieselben 5 synthetischen Layouts (Briefkopf, Positionstabelle, mehrseitig, Summenblock, Fußzeile) → PDF; Vergleich Treue (Seitenzahl, Textpositionen ±Toleranz, extrahierter Text), Determinismus, Laufzeit, Image-Größe, Lizenz, PDF/A-3-Fähigkeit; Ergebnis als ADR 0008 (vorgeschlagen). Abh.: R0. **P**.

*Status WP-R6a: Spike abgeschlossen (27.11.2026). Typst, WeasyPrint und Chromium(+Ghostscript) an einer synthetischen dreiseitigen Musterrechnung verglichen, alle drei PDF/A-3b PASS (veraPDF; Chromium nur über Ghostscript). Empfehlung Typst (schnellster Lauf, kleinstes Image, byte-deterministisch über amd64/arm64; Factur-X-XMP per Nachbearbeitung), Rückfall WeasyPrint. Option (a) nur auf dem Papier, keine App-Referenz-PDFs. Bericht `docs/spikes/WP-R6a/BERICHT.md`, ADR 0008 vorgeschlagen, Übergabe `docs/handoff/WP-R6a.md`. F-08 am 27.11.2026 entschieden (Typst + Factur-X-Metadatenschritt, ADR 0008). Nächster Schritt: WP-R6b.*

**WP-R6 Server-Renderer und Layout-Engine (L).** Linux-tauglicher Renderer als Worker-Job (`invoice.render`, Lease wie ADR 0006), Layoutmodell (Import vorhandener Layouts), Platzhalter, Seitenumbruch, Standardlayouts. Akzeptanz: Referenz-Layoutfälle aus R6a bestehen mit festgelegter Toleranz; Finalisieren speichert PDF + Layoutversion + Inhalt-Hash (nie neu erzeugt); zwei Worker erzeugen genau ein PDF je Beleg. Abh.: R6a, R2.

*Status WP-R6: R6b fertig (27.11.2026, `docs/handoff/WP-R6b.md`): Typst-Werkzeugkette und Standardlayout 1 ohne Datenbank. Renderer Typst (ADR 0008). R6c fertig (27.11.2026, `docs/handoff/WP-R6c.md`): Render-Job `invoice.render` (in der Finalisieren-Transaktion eingereiht, Lease, nur eingefrorene Daten), unveränderliche Zustandstabelle `invoice_render_states`, PDF-Download `GET …/documents/{id}/pdf` und `POST …/render`; ein fertiges PDF wird nie neu erzeugt, keine Löschfunktion entfernt eine referenzierte Beleg-Datei. R6d fertig (27.11.2026, `docs/handoff/WP-R6d.md`): Layouts als versionierte Mandantendaten (Parameter nach FRONTEND.md Abschnitt 13 Stufe 1), geprüfter Logo-Upload, Zuordnung je Belegart/Serie mit beim Finalisieren eingefrorener Version, Vorschau eines Entwurfs über den Worker (`invoice.preview`, 15 Minuten in der Datenbank, ADR 0008 Nachtrag). Nächster Schritt R6e (Layout-Import, blockiert durch F-09/F-31) mit Akzeptanzkriterien in `docs/handoff/WP-R6-PLAN.md`; offen F-38 (Wortlaut der Steuerhinweise); F-37: R5 ist umgesetzt, alle Worker vor der ersten produktiven Rechnung aktualisieren.*

**WP-R7 Ausgaben und Berichte (L).** EÜR/USt serverseitig, Vergleich mit Referenzwerten der bisherigen App (synthetische Fälle). Abh.: R3.

*Status WP-R7 (04.12.2026): Teil 1 (Backend) umgesetzt: Ausgaben (CRUD), `reports/euer` und `reports/vat` mit Herkunftsposten und Annahmen; Vektoren `backend/Tests/Fixtures/report-vectors/reports.json` von Hand nachgerechnet. Rechenweg je Kennzahl (`calculation`) seit 07.12.2026. F-41 entschieden (06.12.2026): Soll/Ist je Mandant einstellbar, Standard Soll. F-42 entschieden (06.12.2026): Feld „Zuordnung zum Jahr“ an der Ausgabe, von Hand gesetzt, mit Hinweis im Bericht. WP-R7 Rest setzt F-41, F-42 und N1–N4 aus der Opus-Rechtsprüfung um, ergänzt Ausgabenverknüpfung und Cursor sowie CSV, PDF und Steuerberater-ZIP. Die Oberfläche folgt in F6. Abgleich der Vektoren mit dem Referenzwerkzeug des Nutzers: 6 von 7 vergleichbaren Fällen gleich, Abweichung beim Vorsteuerzeitpunkt; Kriterium 2 vom Nutzer als erfüllt bewertet, der Hub bleibt bei Vorsteuer nach Rechnungsdatum (F-43, 04.12.2026).*

**WP-R7b Nicht abgebildete Steuerfälle (M).** Die Fälle aus F-44, die die Berichte bisher nur unter „Nicht enthalten“ nennen, in dieser Reihenfolge: (1) Rückzahlungen an Kunden und Erstattungen durch das Finanzamt (Zahlungsrichtung „aus“ bzw. Einnahmeart); (2) § 13b UStG als Merkmal an der Ausgabe (Umsatzsteuer und Vorsteuer in gleicher Höhe); (3) AfA/GWG als Anlagegut mit Nutzungsdauer. Jeder Fall mit eigenen Vektoren und Herkunftsposten wie in R7. Abh.: R7. Vor den Berichten in F6.

*Status WP-R7b (04.12.2026): Backend umgesetzt: Zahlungsrichtung `out` (nur auf finale Gutschriften) und Zahlungsart `tax_refund`, `reverse_charge` und `useful_life_years` an der Ausgabe, neue Berichtszeilen und Herkunftsposten; Migrationen 043–045 Expand-only mit Revert. GWG-Grenze und Sammelposten sind seit WP-R7 Rest einstellbar. Offen bleiben § 13b nach Leistungszeitpunkt und die Oberfläche (F6).*

**WP-F6 Rechnungs-UI (L).** Kontakte, Artikel, Belegliste/-editor mit Live-Summenvorschau, Finalisieren, PDF-Vorschau/-Download, E-Rechnung, Zahlungen, Berichte (EÜR/USt). Akzeptanz: E2E ohne App: Beleg anlegen → finalisieren → Nummer → PDF → Zahlung → Bericht. Abh.: F2, R2, R6; Berichte nach R7b.

Karte EE2A0E7B: Der Abschließen-Dialog warnt vor einem PDF ohne E-Rechnung. Die Übergabe und die Regressionstests stehen in [WP-F6-E-Rechnungswarnung](handoff/WP-F6-E-RECHNUNGSWARNUNG.md).

Karte FF6C6457: Die Belegliste zeigt den Zahlungsstand abgeschlossener Rechnungen. Die Übergabe und die Prüfungen stehen in [WP-F6-Zahlungsstand](handoff/WP-F6-ZAHLUNGSSTAND.md).

**WP-F7 Layout-Verwaltung und Designer (L).** `FRONTEND.md` Abschnitt 13: Layoutliste, Import, Parameter, Vorschau; grafischer Designer nach Teilung in F7a (Verwaltung) und F7b (Designer) planen. Abh.: F6, R6.

## Phase 5 – Verknüpfung

**WP-X1 Beleg↔Dokument (M).** **Teil 1 umgesetzt (01.01.2027, Karte 87B0610A):** Ausgangsrechnungen und Gutschriften liegen automatisch im DMS, mit Nachholen und Löschschutz. Offen: Eingangsrechnung → Vorschlag „Ausgabe“. `MODUL-RECHNUNG.md` 9, `MODUL-DMS.md` 11: Events `invoice.document.finalized` → DMS-Ablage; Eingangsrechnung-Vorschlag; Löschsperre verknüpfter Dokumente. Die manuelle Ausgabenverknüpfung und das Steuerberater-ZIP sind bereits in WP-R7 Rest enthalten. Akzeptanz: Ende-zu-Ende-Test (E2E Playwright): Rechnung finalisieren → Dokument im DMS verlinkt, Wiederholung erzeugt kein zweites; Eingangsrechnung per Upload → Vorschlag → Ausgabe. Abh.: D5, R3.

## Phase 6 – Hardening

**WP-H1 Lizenzen (M).** `docs/LIZENZEN.md` (Inventar nach Vorbild `timetrack-backend/docs/LIZENZEN.md`), SBOM, Prüfergebnis aus WP-K0 und F-03 umsetzen, Lizenzprüfung als Skript. Akzeptanz: jede Abhängigkeit mit SPDX-Eintrag; Befund BoringSSL dokumentiert mit gewählter Lösung. **P** ab Phase 0. **Stand 20.11.2026:** BoringSSL-Teil fertig (`swift-nio-ssl` 2.37.6, `legal/` im Image, `scripts/check-third-party-notices.sh`); SPDX-Inventar und SBOM (`legal/sbom/lab-hub.cdx.json`, `scripts/generate-sbom.mjs --check` in `ci.sh`) für SwiftPM und npm fertig, Image-Pakete (OS/Toolchain) nicht erfasst. **Stand 04.12.2026:** Inventar aller Abhängigkeiten in `docs/LIZENZEN.md` vom Skript erzeugt und geprüft, zweite BoringSSL-Kopie (`swift-crypto` 4.5.2, `0226f304`) in SBOM und Befund, Lizenzprüfung mit Test (`scripts/generate-sbom.test.mjs`) auch in der GitHub-CI; F-03 als offene Rechtsfrage mit Quellen dokumentiert (keine abschließende Rechtsaussage).

**WP-H2 Backup/Restore (M).** Skripte `deploy/backup.sh`, `restore.sh`; konsistentes Paar DB + ObjectStore; Restore-Test in frischer Umgebung mit Hash-Prüfung aller Dateien. Akzeptanz: automatischer Restore-Test in Docker, Abweichung = Fehlschlag.

**WP-H3 Datenschutz (M).** Auskunftsexport je Kontakt/Mandant, Löschablauf mit Aufbewahrungsprüfung, Löschung aus Suchindex. Abh.: K5, D5. Stand 31.12.2026: Löschen eines Kontakts entfernt alle Angaben (Karte 4251CA76); Auskunftsexport und Löschablauf je Mandant offen.

**WP-H4 Update-/Swarm-Test (M).** Echter Swarm (nicht auf geteiltem Docker-Host): 2 Backend- + 2 Worker-Repliken, rollierendes Update mit Schemaänderung (Expand/Contract), Rollback, `/ready`-Verhalten, Job-Lease beim Verschieben. Akzeptanz: dokumentierter Lauf in `deploy/README.md`, keine verlorene Anfrage/Job.

**WP-H5 Last/Skalierung (M).** Messen: Suche bei 100 000 Dokumenten, OCR-Durchsatz mit n Workern, Upload großer Dateien; Messwerte in `docs/`.

## Phase 7 – Struktur (Abgleich Timetrack)

Grundlage: `docs/ARCHITEKTUR-ABGLEICH-TIMETRACK.md` (25.11.2026). Timetrack ist Strukturidee, kein Code wird kopiert. PWA offline/installierbar bleibt **WP-F3**.

**WP-ST1 GitHub-CI (S).** Akzeptanz: AK-ST1-1 Push/PR startet Backend-Tests gegen Postgres 17 (übersprungene Tests werden sichtbar, ein Lauf ohne Datenbanktests ist rot); ST1-2 PWA `check`, Unit-Tests, Mock-E2E, Vertragsprüfung; ST1-3 Actions auf Commit gepinnt, keine Secrets, kein Image-Push, kein Release; ST1-4 Lauf auf `main` grün.

**WP-ST2 Kern entkoppeln (M).** Akzeptanz: AK-ST2-1 Module liefern Job-Handler über `HubModule`, `WorkerCommand` nennt kein `DMS*`; ST2-2 Token-Scopes deklarieren die Module; ST2-3 Link-Schutz als Haken des Moduls, `LinkService` und `ApiTokens` ohne `DMS*`; ST2-4 Test, der `DMS`/`Invoice`-Bezeichner außerhalb von `Modules/<Name>` und der Modulliste verbietet; volle Suite unverändert grün.

**WP-ST3 Swift-Targets (M).** F-14 (Nutzer 07.11.2026: spätestens vor dem zweiten Modul). Akzeptanz: AK-ST3-1 `HubCore`, `HubModuleDMS`, `HubModuleInvoice`, Zusammenbau in `HubKit`/`App`; ST3-2 Module importieren einander nicht (Package-Manifest erzwingt es); ST3-3 Images, SBOM und Tests grün. Abh.: ST2. *Status 27.11.2026: umgesetzt, Belege je Kriterium in `docs/handoff/WP-ST3.md`.*

**WP-ST4 PWA Darstellung (S).** Akzeptanz: AK-ST4-1 Standard folgt `prefers-color-scheme`, Wahl System/Hell/Dunkel bleibt je Gerät; ST4-2 kein Aufblitzen der falschen Farbe beim Laden (mit der CSP aus H9 verträglich); ST4-3 Playwright-Bilder und axe-Kontrast für Kernseiten hell und dunkel, angesehen.

**WP-ST5 PWA Grundbausteine (M).** Akzeptanz: AK-ST5-1 einheitliche Fehlerbeschreibung je Problem-Code; ST5-2 Prüfung von `/api/version` mit Hinweis bei unpassendem Stand; ST5-3 Betreiber schaltet Module in der Oberfläche (nur Betreiberrecht, Test erlaubt/verboten). *Status 04.12.2026: umgesetzt, Übergabe `docs/handoff/WP-ST5.md`.*

**WP-ST6 PWA-Namen (S).** Nutzer 25.11.2026: Die PWA heißt „LAB hub“, die Module „docs“, „invoice“ usw. Akzeptanz: AK-ST6-1 Titel, App-Name und Recovery-Datei zeigen „LAB hub“ (Manifest in WP-F3 übernimmt den Namen); ST6-2 Modulüberschriften in de und en „docs“ bzw. „invoice“, interne Schlüssel und Routen (`dms`, `invoice`) unverändert; ST6-3 Tests angepasst, Bilder hell und dunkel angesehen.

**WP-ST7 PWA-Redesign (M).** Nutzer 26.11.2026: Oberfläche nach dem Vorbild TimeTrack, Akzentfarbe je Benutzer; vor der Abnahme prüft eine nicht bauende Sitzung die Bilder (hell/dunkel, Handy/Computer). Akzeptanz: AK-ST7-1 Akzent im Konto je Benutzer, zwei Instanzen sehen denselben Stand; ST7-2 nur `#rgb`/`#rrggbb`; ST7-3 Schrift auf Fläche, Hover und Tinte ≥ 4,5:1 für jede Farbe; ST7-4 Zwischenspeicher je Benutzer; ST7-5 E2E: eigene Farbe je Benutzer über Neuladen und Anmeldung; ST7-6 bei 390 px kein seitliches Scrollen. Migration `022_user_accent`.

## Phase 8 – Scan-Bridge

Grundlage: `docs/SCAN-BRIDGE.md`.

**WP-BR1 Hub-Seite (M).** Akzeptanz: AK-BR1-1 Tabellen und Routen laut Abschnitt 3 im Vertrag; BR1-2 zwei Verbindungen übernehmen einen Auftrag genau einmal, Lease über `now()`, Ablauf ⇒ `failed` ohne Wiederholung, spätes Ergebnis derselben Bridge möglich; BR1-3 Mandantentrennung, Rechte, falscher Scope; BR1-4 Upload mit `Idempotency-Key: scan-<job>` erzeugt ein Dokument. *Status 27.11.2026: umgesetzt, Belege je Kriterium in `docs/handoff/WP-BR1.md`.*

**WP-BR2 Bridge-Dienst (L).** Akzeptanz: AK-BR2-1 Verfügbarkeit von SANE-`test`-Backend und sane-airscan im gewählten Basis-Image belegt, Versionen und Lizenzen in `docs/LIZENZEN.md`; BR2-2 E2E Hub + Bridge-Container + `test`-Gerät: mehrseitiger Scan wird Dokument; BR2-3 eSCL-Attrappe über festen Eintrag; BR2-4 Parameter nur aus Positivliste, kein Shell-Aufruf; BR2-5 Upload-Abbruch und Neustart ohne Verlust und ohne Doppel; BR2-6 Image amd64 und arm64 lokal gebaut (kein Push ohne vom Nutzer festgelegtes Ziel).

**WP-BR3 PWA Scannen (M).** Akzeptanz: AK-BR3-1 Gerät, Quelle, Auflösung, Farbe wählen; starten, nächste Seite, fertig, abbrechen; BR3-2 Zustände und Fehler verständlich, Bridge offline sichtbar; BR3-3 Playwright gegen echten Hub und Bridge, Bilder hell und dunkel angesehen. *Status 05.12.2026: umgesetzt, Belege in `docs/handoff/WP-BR3.md`.*

**WP-BR4 Betrieb (M).** Akzeptanz: AK-BR4-1 Anleitung und Compose-Beispiel (feste Geräte, Host-Netz); BR4-2 Lizenztexte und Quellenhinweis im Image, SBOM; BR4-3 optionaler Ordner-Eingang: nur stabile Dateien, genau ein Dokument, Verschieben nach Erfolg (nur nach Entscheidung F-22).

*Status 16.12.2026: BR4-1 und BR4-2 umgesetzt (Belege in `docs/handoff/WP-BR4.md`); BR4-3 offen bis zur Entscheidung F-22.*

## Phase 9 – Paperless-Ablösung

Grundlage und Reihenfolge: `docs/PAPERLESS-ABLOESUNG.md`. Private Bestandsdaten gelangen nie in Repo oder Modellkontext.

**WP-PA1 Import verifizieren (M).** Akzeptanz: AK-PA1-1 lokale paperless-ngx-Instanz im Container mit erfundenen Dokumenten (Skript, Version festgehalten, kein GPL-Code im Repo); PA1-2 Import aus Export **und** API vergleicht Anzahlen und Hashes, Abweichungen als Tests (rot, dann behoben); PA1-3 Sicherheitsprüfung D6 (SSRF, TLS, Pfade, Transaktion), Befunde behoben oder dokumentiert; PA1-4 API-Weg (F-34) mit einem Benutzer nur mit Leserechten: Anzahlen entsprechen dem für ihn Sichtbaren, fehlende Rechte ergeben einen klaren Befund; PA1-5 API-Version fest angefragt (`Accept: …; version=`) und gegen die geprüfte Paperless-Version getestet; PA1-6 Prüfsummen über die API belegt (falls die Quelle sie liefert) oder im Bericht als fehlend ausgewiesen, mit Weg zur Gegenprüfung; PA1-7 gespeichertes Token wird gelöscht, sobald der Lauf beendet ist (fertig, fehlgeschlagen, abgebrochen); PA1-8 Dokumente mit mehreren Fassungen: übernommen oder im Bericht gezählt.

**Stand 27.11.2026:** AK-PA1-1 bis PA1-8 erledigt gegen paperless-ngx 3.5.1 (Übergabe `docs/handoff/WP-PA1.md`, E2E `scripts/e2e-paperless-import.sh`); TLS entschieden (Nutzer, 27.11.2026): öffentlich gültiges Zertifikat verlangt, keine eigene CA einstellbar (die Anleitung in PA3 nennt das als Voraussetzung); offen für PA3: Umgang mit älteren Fassungen. **Unabhängiger Sicherheits-Review 27.11.2026 (`docs/handoff/WP-PA1R.md`):** zwei Befunde (mittel) bestätigt und behoben (SSRF-Zielprüfung: geprüfter und verbundener Host konnten abweichen; Token und Lauf blieben nach Worker-Absturzschleife hängen), E2E zählt 67 Prüfungen (nach den Fixes 70); CI-Lauf 46076225907 grün; PA3 braucht in der Anleitung den Hinweis zu internen Zielen und der Allowlist.

**WP-PA2 Import in der PWA (M).** Akzeptanz: AK-PA2-1 Quelle wählen, Trockenlauf, Fortschritt, Abbruch, Bericht; Adresse und Token trägt der Nutzer hier ein (Passwortfeld, ohne Speichern im Browser), das Token wird nie wieder angezeigt oder protokolliert; PA2-2 Notizen am Dokument sichtbar; PA2-3 E2E gegen echtes Backend, Bilder hell und dunkel.

**Stand 28.11.2026:** AK-PA2-1 bis PA2-3 erledigt (Seite docs → Import, Notizen am Dokument, E2E `scripts/e2e-paperless-pwa.sh`, Bilder `docs/screenshots/pa2/`). Dabei mit erledigt: die Prüfseite zeigt `report.orphans` (WP-D5b). Übergabe `docs/handoff/WP-PA2.md`.

**WP-PA3 Probelauf (S, Nutzer).** Weg entschieden (F-34, 25.11.2026): API-Token nur zum Lesen, vom Nutzer selbst im Hub eingetragen. Start erst nach PA1 und PA2. Akzeptanz: AK-PA3-1 Anleitung (Entwurf liegt vor: `docs/ANLEITUNG-PA3-PAPERLESS-PROBELAUF.md`, mit interner-Ziele-und-Allowlist-Abschnitt; eigener Paperless-Benutzer nur mit Leserechten, Netz- und Zertifikatsvoraussetzungen (Zertifikat öffentlich gültig, keine eigene CA, entschieden 27.11.2026), Token widerrufen) ohne Datenweitergabe; PA3-2 Trockenlauf-Zahlen und Befundcodes liegen vor, Anzahl Dokumente mit Paperless verglichen; PA3-3 genutzte Eingangswege und Funktionen aufgelistet, Lücken eingestuft.

**WP-PA4 Miniaturen (M).** Akzeptanz: AK-PA4-1 Worker erzeugt Rolle `thumbnail`, Quota und Zeitlimit; PA4-2 Nachlauf für Bestand, fortsetzbar; PA4-3 Liste hell/dunkel, ohne Recht kein Zugriff. Umsetzung: Job `dms.thumbnail`, Tabelle `dms_thumbnails`, Befehl `App dms-thumbnails` (MODUL-DMS 5.2a). Tests `DMSThumbnailTests.swift` (AK-PA4-1…3, E2E mit echtem `pdftoppm` im Worker-Image), PWA `e2e-mock/dms-thumbnails.spec.ts` (Bilder hell/dunkel, 390/1280 px).

**WP-PA5 Ansichten und Massenbearbeitung (L).** Akzeptanz: AK-PA5-1 gespeicherte Ansichten je Nutzer/Mandant; PA5-2 Mehrfachauswahl mit Typ, Tags, Korrespondent, Papierkorb, mit `rev`-Konflikten je Dokument und Audit; PA5-3 E2E.

*Status WP-PA5: umgesetzt. Backend `GET/POST dms/views`, `DELETE dms/views/{id}` (nur eigene Ansichten, Filter = Schlüssel der Übersichts-URL), `POST dms/documents/bulk` (Typ, Korrespondent, Tags hinzufügen/entfernen) und `POST dms/documents/bulk-trash`, je Dokument mit `rev` über den Einzelweg; Suchtreffer tragen `rev`. PWA: Ansichtsleiste über den Filtern, Auswahlkästchen und Bearbeitungsleiste in der Übersicht. Tests: `DMSViewsBulkTests` (AK-PA5-1/2), `views.test.ts`, Mock-E2E `e2e-mock/dms-views-bulk.spec.ts` (CI), echter E2E `e2e/dms-views-bulk.spec.ts` (AK-PA5-3, lokal mit echtem Backend, nicht in der CI). Offen: Teilen von Ansichten (Spalte `shared` aus dem Entwurf entfällt bis zum Bedarf).*

**Karte 72A50AE1 E-Rechnungen von Lieferanten (M).** *Status: umgesetzt.* XRechnung (UBL, CII) und ZUGFeRD/Factur-X über Upload, Mail, Konsumordner und API, lesbare Ansicht, verlässliche Felder, Hinweis bei abweichendem PDF, MCP `dms_get_einvoice`. Einzelheiten: `MODUL-DMS.md` Abschnitt 11.

**Karte 02AB965A Ordner (L).** *Status: Datenbank, Server und MCP umgesetzt.* Feste Ordner mit Unterordnern, automatische Ordner aus den gespeicherten Ansichten, Regeln „Absender → Ordner“, Bestand einmalig nach Tag, Typ, Speicherpfad oder Korrespondent ablegen mit Vorschau und Rückgängig, dieselbe Zuordnung beim Import, Ordner im Export (`docs/MODUL-DMS.md` 7.1). Offen: Oberfläche (Karte 62A39513).

**WP-PA6 Lücken aus dem Probelauf (M–L).** Umfang erst nach PA3; je Lücke eigenes Akzeptanzkriterium.

**WP-PA7 Betriebsreife (M).** Teil 1 (für den Probelauf PA3) erledigt am 28.11.2026: AK-PA7-1 `docs/ANLEITUNG-ZIELRECHNER.md`, jeder Schritt in einer frischen Ubuntu-24.04-VM ausgeführt; AK-PA7-2 Messung in Abschnitt 8 der Anleitung, Werkzeug `scripts/pa7-restore-probe.sh`. Teil 3 erledigt am 28.11.2026: AK-PA7-3 als Aufräumschritte der Worker (`DMSMaintenance.swift`): Prüflauf je Mandant spätestens alle 7 Tage, Export-ZIPs nach 30 Tagen entfernt (Zustand `expired`, Migration `dms_032_export_expiry`), Zwei-Prozess-E2E. Akzeptanz: AK-PA7-1 Anleitung Zielrechner inkl. Platzbedarf; PA7-2 Restore mit großem synthetischem Bestand gemessen; PA7-3 Prüflauf periodisch ohne Hand (zustandslos), alte Export-ZIPs nach Frist entfernt; Zwei-Instanzen-Test.

**WP-PA8 Umschalten (M, Nutzer).** Akzeptanz: Abschnitt 6 der Ablösungsplanung.

## Phase 10 – Native Modul-Apps und Hub-Voraussetzungen

Grundlage: `docs/APP-DMS.md`. Je Modul eine eigene native App, an den Hub anbindbar (Nutzer 25.11.2026); „docs“ zuerst. Kein Hub-WP darf eine App voraussetzen. Die APP-Meilensteine liegen außerhalb dieses Repositorys (Aufteilung: APP-M0).

**WP-AB1 Geräteanmeldung (M).** Akzeptanz: AK-AB1-1 Anmeldung über System-Browser, Einmalcode mit PKCE gegen Gerätetoken; AB1-2 Scopes, Mandantenbindung, Widerruf wirkt sofort, Liste in der PWA; AB1-3 abgefangener oder zweiter Code scheitert; Zwei-Instanzen-Test; AB1-4 jede Modul-App erhält ein eigenes Token, begrenzt auf ihr Modul (Test: Token der „docs“-App erreicht keine Rechnungsrouten).

**WP-AB2 Änderungs-Feed (M).** Akzeptanz: AK-AB2-1 „Änderungen seit Cursor“ inkl. Löschungen, rechte- und mandantengefiltert; AB2-2 keine verlorene Änderung bei gleichzeitigen Schreibern (Zwei-Verbindungen-Test).

*Stand 05.12.2026: fertig (Branch `k1/aenderungs-feed-ab2`). `GET /api/v1/tenants/{tenant}/dms/sync/changes` (`DMSChangeFeed.swift`) für Dokumente und DMS-Stammdaten mit Löschmarkern, Cursor-Ablauf und Aufräumen (`DMS_CHANGE_RETENTION_DAYS`, Standard 90, im Aufräumschritt des Export-Workers). Cursor, Seitenform und Aufräumen teilt er mit dem Rechnungs-Feed (`HubCore/API/ChangeFeed.swift`). Migrationen `dms_046_change_feed` und `invoice_047_change_feed_lock` (gemeinsame Sperre beim COMMIT). Tests: `DMSChangeFeedTests` (AK-AB2-1, AK-AB2-2), rot in `08bba28` (7 Tests, 51 Fehler). Offen: App-Seite (APP-M2).*

**WP-AB3 Fassungen (M).** Akzeptanz: AK-AB3-1 Upload einer abgeleiteten Datei, Original unverändert; AB3-2 Quota, Audit, Löschkonzept erfasst sie.

*Stand 06.12.2026: Hub-Seite fertig (Branch `k8/ab3-fassungen`, Tests `DMSDerivativeTests.swift`). `POST /api/v1/tenants/{tenant}/dms/documents/{document}/derivatives` (Recht `dms.document.update`, `Idempotency-Key` Pflicht) legt eine weitere Datei mit Rolle `derivative` an; `files[]` trägt `id` und `created_at`, Abruf einer bestimmten Datei mit `file?role=derivative&file_id=`. Keine Migration. Offen: Fassungen sind nicht Teil des ZIP-Exports (der enthält wie bisher Original und Archivfassung); einzelne Fassungen lassen sich nicht löschen (nur mit dem Dokument); Oberfläche in PWA und App (APP-M6).*

**APP-M0 bis APP-M7 (App „docs“).** Inhalt und „Fertig, wenn“ je Meilenstein: `docs/APP-DMS.md` Abschnitt 9; Integrationen je Meilenstein Abschnitt 5.

**WP-APP-I0 App „invoice“ (S, Konzept).** Annahme: Die vorhandene Rechnungs-App (Bestandsprodukt) wird die native App des Moduls. Akzeptanz: AK-APP-I0-1 Konzept für das Anbinden an den Hub (Anmeldung und gemeinsame Pakete aus `APP-DMS.md` Abschnitt 7, Betrieb mit und ohne Hub, Übernahme gemäß R4a); AK-APP-I0-2 nötige Hub-WPs benannt; kein Eingriff in das App-Repository ohne Absprache.

## Pflege dieser Datei

Beim Start eines WP: Status auf „in Arbeit“ mit Agent/Branch. Beim Abschluss: „fertig (Commit)“, Übergabevermerk (Stand, ausgeführte Tests, offene Punkte, nächster Schritt) direkt unter dem WP. Neue WPs mit Nummer fortlaufend je Präfix ergänzen, nie umnummerieren.

## Security-Review 07.11.2026 (WP-H6)

Statischer Review (Skill `security-audit`) von K1, K2, K3, K4, K5, D1, D2: keine kritischen, hohen oder mittleren Befunde, alle WPs pass. Offene Punkte für WP-H6: (1) D2 Upload: Mandanten-Quota, Idempotency-Key vor `store.put` reservieren oder GC für unreferenzierte Blobs (`DMSUpload.swift`); (2) K5/D2: `ContactService.exists` um `merged_into IS NULL` ergänzen, damit nach einem Merge keine Links auf den Quellkontakt entstehen; (3) K4: Idempotency-Middleware hasht bei Stream-Routen den Body nicht, vor Einsatz auf Stream-Routen Inhalts-Hash ergänzen; (4) K1: Rate-Limit nutzt `remoteAddress`, Trusted-Proxy-Konfiguration fehlt; (5) K1: DB-Rolle darf Audit-Trigger evtl. deaktivieren (Rollenverteilung/REVOKE im Betrieb klären). Kein Review der PWA (F1).

## Ideen aus Vergleich mit „haben“ (17.11.2026, Planung)

Quelle: Funktionsvergleich (Codex-Review, extern). „haben“ steht unter AGPL-3.0: nur Funktionsideen eigenständig umsetzen, keinen Code, keine Vorlagen, Texte oder Testdaten übernehmen. Nutzerhinweis: Strom sparen, Builds/Tests/Docker/Simulator nur nachts 22–6 Uhr.

| Idee | Bezug | Anmerkung |
| --- | --- | --- |
| Durchgängiger Weg Beleg → Rechnung → Zahlung; jede Kennzahl bis zum Beleg aufklappbar | R2, R3, R7, X1 | R7-API liefert Herkunftsposten und Rechenweg; `Decimal`/`numeric` |
| Bankimport CAMT/CSV mit begründeten Zuordnungsvorschlägen (nie still zuordnen) | neu nach R3 (R3b) | dedupliziert, lokal, Bestätigung durch Nutzer |
| Server-PDF mit Livevorschau; Typst im R6a-Spike ernsthaft prüfen (Layouttreue, PDF/A-3, Reproduzierbarkeit, isolierter Kindprozess ohne Netz) | R6a, R6, F6, F7 | Entscheidung erst nach Spike |
| CSV-Import mit Spaltenzuordnung, Trockenlauf, Fehlerbericht (zuerst Kontakte) | neu (K-Import) | ergänzt D6 |
| Globale Schnellsuche und Befehlspalette, Tastaturführung | S2, F2 | |
| Serienrechnungen, Mahnworkflow | nach R3 | Jobs/Leases, idempotent |
| Backup mit regelmäßigem Test-Restore (DB, Objekte, Schlüssel) | H2 | |
| Jahresabgleich nach Fremdimport | R4, R7 | später |

Offen (an Nutzer): Reihenfolge nach Rechnungskern – Bankimport vor oder nach Server-PDF? Annahme bis dahin: R2 → R6a-Spike → R3 → Bankimport → R7.

**Swarm-Zuschnitt (Prüfung):** Zwei Anwendungsservices (Backend inkl. PWA, Worker) mit externem PostgreSQL passen zur Architektur (ADR 0003; `deploy/swarm/stack.yaml` hat bereits diesen Zuschnitt, Migration als einmaliger Job). Mit PostgreSQL als drittem Service wären es drei; ein Einzelservice bräuchte eine gesondert zu prüfende Web+Worker-Zusammenlegung. Realer Swarm-Test bleibt H4 (offen).
