# Plan WP-R6 – Server-Renderer und Layout-Engine

Stand 27.11.2026. Status: **R6b, R6c und R6d umgesetzt** (`docs/handoff/WP-R6b.md`, `docs/handoff/WP-R6c.md`, `docs/handoff/WP-R6d.md`), R6e Plan. Grundlage: F-08 entschieden (Typst + Factur-X-Metadatenschritt, ADR 0008), Spike `docs/spikes/WP-R6a/BERICHT.md`, `MODUL-RECHNUNG.md` Abschnitte 5 und 14, ADR 0003/0006.

WP-R6 (L) wird in vier Pakete geschnitten. Jedes ist einzeln testbar und pushbar.

| WP | Titel | Abh. | Größe |
| --- | --- | --- | --- |
| R6b | Render-Werkzeugkette und Standardlayout (ohne Datenbank) | R6a, R2 | M |
| R6c | Render-Job, Speicherung, PDF-Download | R6b | M |
| R6d | Layoutmodell V1, Parameter, Zuordnung, Vorschau | R6c | M |
| R6e | Import vorhandener Layouts | R6d, Importformat | M |

WP-F6 (Rechnungs-UI) braucht R6b–R6d; WP-F7a braucht zusätzlich R6e. Nächster Schritt: **R6e** (blockiert durch das Importformat, F-09/F-31).

## Ausgangslage im Code

- Finalisieren läuft in einer Transaktion und friert Absender, Empfänger, Nummer und Inhalt-Hash ein (`InvoiceDocuments.finalize`).
- Trigger verbieten jedes UPDATE eines finalen Belegs: Render-Ergebnisse brauchen eine eigene Tabelle.
- `JobService` (Lease, `SKIP LOCKED`), `HubModule.jobHandlers` und `FileRecordService` (je Mandant und SHA-256 eine Zeile) sind vorhanden.
- `Dockerfile.worker` basiert auf Ubuntu 24.04 und enthält bereits `qpdf`.

Am 27.11.2026 zusätzlich geprüft (arm64): Das Binary aus `ghcr.io/typst/typst:0.15.1` ist statisch gelinkt und übersetzt in `ubuntu:24.04` als Nicht-Root, mit read-only Root, `tmpfs /tmp` und `--network none` nach PDF/A-3b. Index-Digest des Images: `sha256:032e292249bcd378480cc7c142cfa324b63ef8aadeb88d7e7230320c4c9c422f` (amd64 und arm64).

## R6b – Render-Werkzeugkette und Standardlayout (fertig, 27.11.2026)

Umsetzung und Belege: `docs/handoff/WP-R6b.md`. Abweichungen vom Plan: Die Annahme `qpdf --update-from-json` hat sich bestätigt, braucht aber `--newline-before-endstream` (sonst verletzt der Strom PDF/A 6.1.7.1); der Prozess-Aufruf `OCRProcess` heißt jetzt `ToolProcess` und liegt im Kern.

Umfang:
- Typst 0.15.1 per Digest in die Stufen `worker` und `worker-test` von `Dockerfile.worker`; das API-Image bleibt ohne Typst.
- Schriften als gepinnter Download mit SHA-256 im Image, Aufruf immer mit `--ignore-system-fonts`.
- Renderfunktion: eingefrorene Belegdaten (JSON, Dezimal-Strings) → PDF-Bytes. Eigener Prozess mit Zeitlimit, `--root` auf das Arbeitsverzeichnis unter `/tmp`, `--creation-timestamp` = `finalized_at`.
- Nutzerdaten gehen **nur** als JSON-Datei an die Vorlage, nie als Typst-Quelltext. Keine Paketimporte.
- Factur-X-Metadatenschritt: `fx:`-Schema in die vorhandene `pdfaExtension`-Liste einfügen. **[Annahme, in R6b zu belegen]** `qpdf --update-from-json` (schon im Image); Rückfall: eigener inkrementeller Update-Schreiber in Swift.
- Anhang: Funktion nimmt optional ein E-Rechnungs-XML entgegen (`AFRelationship=Alternative`); ohne XML auch kein `fx:`-Eintrag. Die XML-Erzeugung ist WP-R5.
- Standardlayout 1 für alle fünf Belegarten (Lieferschein ohne Preise), Hinweiszeile je Steuerregime (Wortlaut fachlich zu prüfen).

Akzeptanz:
- AK-R6b-1: fünf synthetische Referenzfälle (Briefkopf, Positionstabelle, mehrseitig, Summenblock, Fußzeile): Seitenzahl und extrahierter Text gleich der Referenz.
- AK-R6b-2: veraPDF (`--flavour 3b`, per Digest gepinnt) besteht mit und ohne Anhang, auch in der CI; `fx:`-Metadaten vorhanden, wenn XML angehängt ist.
- AK-R6b-3: gleiche Eingabe ergibt gleiche Bytes (zwei Läufe; amd64 und arm64).
- AK-R6b-4: Typst-Syntax in Beschreibungen (z. B. `#read(…)`) erscheint wörtlich; Zeitlimit beendet den Prozess.
- AK-R6b-5: Lizenztexte für Typst, eingebettete Schriften und eigene Schriften in `legal/` und `docs/LIZENZEN.md`; `scripts/check-third-party-notices.sh` erweitert.

Tests mit Typst laufen im Worker-Test-Image (Muster `scripts/ocr-container-test.sh`); ohne Typst werden sie sichtbar übersprungen, in der CI nicht.

## R6c – Render-Job, Speicherung, Download (fertig, 27.11.2026)

Umsetzung und Belege: `docs/handoff/WP-R6c.md`. Abweichungen vom Plan: Zusätzlich zu `invoice_render_states` gibt es `invoice_render_jobs` (jüngster Auftrag je Beleg, für den Status von `GET …/pdf` und die Wiederholung); die Migration heißt `invoice_030_render`. Das Beleg-PDF zählt nicht gegen die DMS-Quote. Das DMS-Löschen löscht die `files`-Zeile in einem Savepoint, damit ein Beleg-PDF mit denselben Bytes das Löschen eines DMS-Dokuments nicht scheitern lässt; die Blob-Sperre gibt es jetzt auch im Kern (`FileRecordService.lockBlob`), das DMS nimmt zusätzlich weiter seinen alten Schlüssel (Rolling Update).

Umfang:
- Migration mit der nächsten freien Nummer (zuletzt `invoice_029`): `invoice_render_states` (`tenant_id`, `document_id` eindeutig, Layoutschlüssel, Layoutversion, Inhalt-Hash der Eingabe, SHA-256 des PDF, `file_id`, Renderer-Version, `created_at`), Trigger gegen UPDATE/DELETE. Testlisten für Tabellen und Reverts mitziehen.
- Finalisieren legt den Job `invoice.render` **in derselben Transaktion** an.
- Handler im Rechnungsmodul: nur aus eingefrorenen Daten rendern, Objekt speichern, `files` registrieren, Zustand mit `ON CONFLICT DO NOTHING` schreiben, Abschluss nur als Lease-Besitzer.
- `GET documents/{id}/pdf` (`invoice.document.read`): fertig, in Arbeit oder fehlgeschlagen (eigene Fehlercodes). `POST documents/{id}/render` (`invoice.document.finalize`): idempotent, für fehlgeschlagene Jobs und vor R6c finalisierte Belege; erzeugt nie ein zweites PDF.
- `invoice.render` in `--kinds` in Compose und Swarm, OpenAPI-Vertrag, `deploy/README.md`.

Akzeptanz:
- AK-R6c-1: zwei Worker erzeugen genau ein PDF und eine Zustandszeile je Beleg.
- AK-R6c-2: Rollback beim Finalisieren hinterlässt keinen Job.
- AK-R6c-3: ein fertiges PDF wird nie neu erzeugt oder geändert.
- AK-R6c-4: fremder Mandant 404, Rechte erlaubt/verboten.
- AK-R6c-5: kein Aufräum- oder Löschpfad (DMS, Objektspeicher) entfernt eine referenzierte Beleg-Datei.
- AK-R6c-6: E2E mit echtem Worker: Beleg anlegen → finalisieren → PDF laden.

## R6d – Layoutmodell V1 (fertig, 27.11.2026)

Umsetzung und Belege: `docs/handoff/WP-R6d.md`. Entschieden im WP: Vorschau als Job `invoice.preview`, Ergebnis 15 Minuten als `bytea` in `invoice_previews` (ADR 0008 Nachtrag R6d).

Umfang: `invoice_layouts` als versionierte Mandantendaten, Parameter (Logo, Farben, Schrift aus freigegebener Liste, Kopf-/Fußtexte, Platzhalter) nach `FRONTEND.md` Abschnitt 13 Stufe 1, Zuordnung je Belegart/Serie, Vorschau eines Entwurfs. Das Layoutmodell ist so zu entwerfen, dass der spätere Designer (F7b) es teilt.

Akzeptanz: Roundtrip speichern → laden → rendern ohne Verlust; finale Belege behalten ihre Layoutversion; Logo-Upload nur geprüfte Formate und Größen; Mandantentrennung.

Offen in R6d (entschieden): Das API-Image hat kein Typst. Die Vorschau läuft über den Worker; Ablage in der Datenbank, Ablauf 15 Minuten, Aufräumen beim nächsten Anfordern und mit jedem Vorschau-Job (ADR 0008 Nachtrag R6d).

## Nachtrag 4.12.2026 – Standardlayouts zur Auswahl

FRONTEND.md Abschnitt 13 V1 verlangt „Standardlayouts wählen“; bis dahin gab es nur `base: standard`. Schema 1 kennt jetzt `standard`, `compact` und `classic` (`InvoiceLayoutParams.bases`); dieselbe Vorlage, dieselben Parameter, Platzhalter, derselbe Render-Job. Ohne Layout und für bestehende Layouts bleibt das PDF bytegleich (Referenzprüfsummen unverändert). Keine Migration: die Versionen speichern `base` schon.

Akzeptanz (Tests `InvoiceRenderStandardLayoutTests.swift`, E2E in `InvoiceRenderJobTests.swift`):
- AK-R6-1: jedes Standardlayout wird angenommen, gespeichert und geladen; unbekannte `base` → `unsupported`; die Aufbereitung gibt `base` und gefüllte Platzhalter an die Vorlage.
- AK-R6-2: jedes Standardlayout bricht den langen Referenzfall (60 Positionen) sauber um (Tabellenkopf, Kopfzeile mit Nummer, Fußzeile, „Seite x von y“ je Seite, keine Position fehlt), bytegleich bei gleicher Eingabe; Briefkopf rechts/links/mittig; alle fünf Belegarten in jedem Layout. PDFs gehen über `LH_RENDER_OUT` an veraPDF.
- AK-R6-3: E2E mit zwei echten `App worker`-Prozessen: `classic` über die API wählen, zuordnen, finalisieren, genau ein PDF im gewählten Layout.
- Abnahme-Nachforderung (4.12.2026): In `classic` steht das Logo links oder rechts neben dem mittigen Absendernamen (drei Spalten, äußere gleich breit; das Logo wird höchstens so breit wie seine Spalte) statt darüber (`testAKR6_2_classicLogoSitsBesideCenteredLetterhead`). `testAKR6_4_sampleDocumentsForEveryLayoutKindFontAndPreview` erzeugt die Beispiel-Belege für die Abnahme (jede Belegart × Layout mit Logo, lange Belege, Schriften, Vorschau; mit `LH_RENDER_OUT` auch für veraPDF).

## R6e – Import vorhandener Layouts

Dokumentiertes Importformat → Layoutmodell, nur synthetische Fixtures, Bericht über nicht übertragbare Elemente. Blockiert, bis das Importformat feststeht (F-09, F-31). Private Kundenlayouts werden nie gelesen.

**Stand 28.11.2026 (Nutzer):** kein Datei-Import, die Layouts kommen über die Sync-Schnittstelle (F-09), und neue Belege aus dem Hub sollen **genau wie in der App** aussehen. Damit ist R6e größer (eher L bis XL) und braucht den Vergleich mit Referenz-PDFs der App, der unten noch als „nicht Teil von R6“ steht. Folgeaufwand und Grenzen: `docs/OFFENE-FRAGEN.md`, „Entschieden“. Zuschnitt als eigener Auftrag.

## Offener Punkt für den Nutzer

- **F-37 Reihenfolge E-Rechnung:** Ein finales PDF wird nie neu erzeugt. Belege, die nach R6c, aber vor WP-R5 finalisiert werden, bleiben ohne eingebettetes XML. Empfehlung: R5 nach R6c und vor der ersten produktiven Rechnung im Hub. **[Annahme]** Der Hub stellt noch keine produktiven Rechnungen aus.

## Nicht Teil von R6

E-Rechnungs-XML und Validierung (R5, F-26), grafischer Designer (F7b). Der Treue-Vergleich mit PDFs der bisherigen App war hier ausgenommen; seit dem 28.11.2026 ist er nötig (Abschnitt R6e).
