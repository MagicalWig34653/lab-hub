# Modul Rechnung, Name „invoice“ (Nutzer 25.11.2026) – Entwurf

Status: Entwurf, Stand 01.11.2026. Modulschlüssel `invoice`. **Alle Entscheidungen hier sind Vorschläge**; offene Punkte sind mit **[OFFEN F-xx]** markiert (`OFFENE-FRAGEN.md`). Rahmen: `ARCHITEKTUR.md`. Namensfrage F-01.

Fachliches Vorbild ist die bisherige Rechnungs-App (nicht Teil dieses Repositories). Fachmodell und Regeln werden dort nachgelesen und **nicht kopiert**; dieses Dokument beschreibt nur das Hub-Modul.

Hinweis: Rechtliche und steuerliche Aussagen in diesem Dokument sind keine Beratung; fachliche Freigabe durch Steuerberater ist offen.

## 1. Ziel und Abgrenzung

Grundsatz: Hub eigenständig vollständig; Swift-Apps sind optionale Clients (Offline-/Eigenständigkeit).

Ziel (Nutzeranforderung 01.11.2026): Das Rechnungsprogramm ist im Hub **vollständig ohne Swift-App** nutzbar (Belege erstellen/bearbeiten/finalisieren, Nummernvergabe, PDF-Erzeugung, E-Rechnung, Zahlungen, Berichte), PWA und optionale Apps nutzen denselben Bestand, Belege mit dem DMS verknüpft sind und Nummern zentral vergeben werden. **Nicht Ziel von V1 des Hubs**: Zwei-Wege-Sync mit CloudKit, Bank-Import, Steuer-App (LAB tax), Lagerführung.

| Betriebsart der Swift-App | Datenhaltung | Nummern | Hub nötig |
| --- | --- | --- | --- |
| eigenständig lokal / iCloud (heute) | lokal mit iCloud-Abgleich | Zähler der App | nein |
| **Hub-Modus** (Stufe 1, `ARCHITEKTUR.md` Abschnitt 6) | Hub (Postgres); lokal nur Cache/Warteschlange | Hub-Zähler | ja |

Die App bleibt gleichwertig eigenständig (`PLATTFORM-VISION.md` 8.9). Wechsel nur per Export/Import (Abschnitt 8), nie still.

## 2. Funktionsumfang serverseitig (Vorschlag)

Zuordnung der Funktionsbereiche:

| Bereich | Im Hub-Modul V1 | Anmerkung |
| --- | --- | --- |
| Mandant/Einstellungen | ja, Kern `tenants` + `invoice_settings`, Steuerzeiträume | Kleinunternehmer/Regelbesteuerung mit Zeitraum |
| Kontakte | **Kern** (`contacts`), Vorgaben im Modul | ARCHITEKTUR 4.3 |
| Artikel/Katalog | ja (`invoice_items`), Lagerangaben zunächst nur speichern | Lagerführung später |
| Belegtypen, Belege, Positionen | ja | Zustandsautomat serverseitig erzwungen |
| Verknüpfungen Beleg↔Beleg | ja (Umwandlung, Gutschrift, Referenz) | Beleg↔Dokument über Kern `links` |
| Zahlungen, Skonto | ja | Zuordnung nie still |
| Nummernvergabe | ja, **Hub-Zähler** | Abschnitt 4 |
| Berechnung (Summen, Rundung) | ja, **deterministisch, Dezimal**, Linux-Rechenkern Pflicht | Abschnitt 3 |
| PDF-Rendering, Layouts, Designer | ja, **Pflicht** (Linux-Renderer; Designer in PWA gestuft) | Abschnitt 5 |
| E-Rechnung erzeugen/prüfen | ja (Erzeugung), Prüfung offen | Abschnitt 6 |
| Ausgaben, Eingangsrechnungen, EÜR, USt | ja (Phase 2) | Abschnitt 7 |
| Banking (Kontoauszug-Import) | nein in V1 | später |
| Import aus der bisherigen App | ja | Abschnitt 8 |

Tabellen (Präfix `invoice_`): `invoice_settings`, `invoice_tax_regimes`, `invoice_document_types`, `invoice_series`, `invoice_documents` (Status, Nummer, Kontakt, Datumsfelder, Summen als `numeric`), `invoice_lines`, `invoice_render_states` (Layoutversion, Inhalt-Hash, PDF-`file_id`), `invoice_payments`, `invoice_items`, `invoice_expenses`, `invoice_custom_fields`. Der Spaltenentwurf entsteht je WP; kein Vorab-Schema hier.

Invarianten (als DB-Constraints + Tests):
1. Finale Belege sind unveränderlich (Trigger verbietet UPDATE auf Inhalt, Korrektur nur per Storno/Gutschrift).
2. `UNIQUE (tenant_id, series_id, number) WHERE status = 'final'` (Teil-Index, Grund für PostgreSQL, ADR 0001).
3. Beträge `numeric(18,4)` (Rundungsregeln Abschnitt 3), Währung je Beleg; kein Gleitkomma.
4. Zahlungssumme ≤ Rechnungssumme, außer bewusst als Überzahlung gekennzeichnet.

## 3. Rechenkern

**Entschieden (F-27, 07.11.2026):** Der Hub implementiert die Rechenregeln (Steuergruppen, Rundung, Nummernformat, Salden) selbst, Linux-tauglich, gegen synthetische Testvektoren (JSON, Dezimal-Strings) unter `backend/Tests/Fixtures/invoice-vectors/`. Ein gemeinsames Paket mit der App ist später möglich. Ausgeschlossen bleibt, dass der Hub Summen vom Client übernimmt: Der Server erzwingt die Invarianten.

## 4. Nummernvergabe über den Hub-Zähler

- Hub-Modus: Finalisieren **nur online**, Nummer aus `CounterService.next(tenant:key:)` mit Key `invoice.<series_id>` in derselben Transaktion wie der Statuswechsel → Final (atomar, ohne Lücke bei Erfolg). Nutzerentscheidung „zentraler atomarer Zähler, Finalisieren nur online“ (Stand 18.10.2026).
- `POST …/documents/{id}/finalize` mit `Idempotency-Key`; Wiederholung liefert dieselbe Nummer (vorhanden: `IdempotencyService`).
- Rollback der Transaktion gibt die Nummer nicht frei: `UPDATE … RETURNING` in einer Transaktion bleibt nach Rollback lückenfrei, weil der Zählerstand mit zurückrollt. Die aktuelle `CounterService.next` ist ein einzelnes Statement (autocommit); für Finalisierung muss der Zähler innerhalb der Beleg-Transaktion laufen (WP-K6: `next(on: tx)`). Test: Fehler nach Nummernvergabe → keine Lücke.
- Nummernformat (Jahr, Serie, Stellen, Rücksetzung); Formatierung als reine Funktion.
- Dokumentierte Freigabe einer Lücke (Storno einer Nummer) nur mit Grund, Audit.
- Untergrenzen beim Import/Verbinden (App hatte Nummern bis N): Zähler wird auf `max(Zähler, N)` gesetzt, Audit. (F-09, 28.11.2026: geschieht beim Verbinden der App mit dem Hub)
- AK-R4: 50 parallele Finalisierungen über zwei Instanzen ergeben 50 verschiedene lückenlose Nummern; Fehlerfall ohne Lücke.

## 5. PDF-Rendering und Layouts im Hub (Entscheidung F-08 neu bewertet)

Anforderung: Der Hub rendert selbst, Linux-tauglich, ohne App. Der Renderer der bisherigen App nutzt Apple-Frameworks und läuft nicht unter Linux. Ziel bleibt Treue zu den vorhandenen Layouts. **Nutzer 28.11.2026:** Neue Belege aus dem Hub sollen genau wie in der App aussehen (`OFFENE-FRAGEN.md`, „Entschieden“, mit Folgeaufwand und Grenzen).

| Option | Beschreibung | Vorteile | Nachteile |
| --- | --- | --- | --- |
| a Swift-Portierung | Renderer der App auf Linux: Layout-Engine bleibt, Zeichnen/Schrift über Swift-PDF-Bibliothek bzw. eigenen PDF-Writer, Schriftmetriken über FreeType/HarfBuzz | gleiche Layoutlogik wie App (höchste Treue, ein Layoutmodell), kein Browser im Image | Portierungsaufwand, PDF/A-3 selbst zu liefern |
| b HTML/CSS + headless Chromium | Layoutmodell → HTML/CSS → PDF im Worker-Container | etabliert, gute Typografie | große Images, Abweichungen zur App, Determinismus/Seitenumbruch schwer |
| c Typst-Pipeline | Layoutmodell → Typst → PDF per Binary im Worker | schnell, deterministisch, kleines Image | zweite Layoutsprache, Layouttreue nur über Übersetzer; Lizenz/PDF-A-Unterstützung zu verifizieren |

Entscheidung per Spike WP-R6a (`ROADMAP.md`), Ergebnis als ADR 0008. **Entschieden (Nutzer, 27.11.2026, F-08): Typst mit kleinem Schritt für die Factur-X-Metadaten** (Spike `docs/spikes/WP-R6a/BERICHT.md`; die Tabelle oben ist der Stand vor dem Spike). Umsetzungsplan: `docs/handoff/WP-R6-PLAN.md`. Regeln unabhängig von der Option: Rendering als Worker-Job mit Lease; das PDF eines finalen Belegs ist das zum Finalisierungszeitpunkt erzeugte Artefakt (`invoice_render_states`: Layoutversion, Inhalt-Hash, `file_id`) und wird nie neu erzeugt; Layouts sind versionierte Mandantendaten (`invoice_layouts`); Import vorhandener Layouts über ein dokumentiertes Importformat (nur synthetische Fixtures in Tests). Die App behält ihren eigenen Renderer für Offline-Betrieb; Abweichungen zwischen App- und Hub-PDF sind erwartbar und werden im Konformitätstest quantifiziert. Layout-Designer in der PWA: `FRONTEND.md` Abschnitt 13.

## 6. E-Rechnung

Formate: XRechnung 3.0.x, ZUGFeRD/Factur-X, Validierung (KoSIT-Validator/Schematron als Referenz), Eingang (Einlesen). Vorschlag:
- **Erzeugung** (CII-XML) aus dem finalen Beleg, im Hub gegen das Belegmodell des Hubs. Einbettung in PDF/A-3 setzt PDF-Erzeugung voraus (siehe 5).
- **Validierung** serverseitig: Referenzvalidator ist Java (KoSIT); Betrieb als Sidecar-Container oder nur als CI-/Testwerkzeug **[OFFEN F-26]**. Umsetzung der Erzeugung und Prüfung: Abschnitt 18 (WP-R5).
- **Eingang**: E-Rechnungs-Anhänge (XML in PDF oder reines XML) liefert das DMS ein (`MODUL-DMS.md` Abschnitt 11); das Rechnungsmodul bietet daraus „Eingangsrechnung als Entwurf anlegen“ (nach Nutzeraktion).
- Aufbewahrung: XML und PDF als zusammengehörige unveränderliche Dateien (Kern `files`), Hash im Beleg.
- Rechtlicher Rahmen (Pflichten ab 2025/2027/2028 in Deutschland) wird hier nicht beschrieben; vor Umsetzung fachlich prüfen.

## 7. EÜR/USt-Berichte (Phase 2)

Serverseitig als Berichtsdienst `GET …/reports/euer?year=`, `…/reports/vat?period=` mit demselben Rechenkern (Abschnitt 3); umgesetzt in R7 (Abschnitt 20). Ergebnisse sind Berechnungen aus Daten (reproduzierbar), kein gespeicherter Zustand; CSV und PDF nutzen denselben Rechenkern. Der Steuerberater-Export bündelt die Jahres-EÜR mit Belegverknüpfungen und GWG-Verzeichnis im DMS-ZIP (`MODUL-DMS.md` Abschnitt 11). Fachliche Freigabe durch Steuerberater offen.

## 8. Übernahme aus der bisherigen App

- Nach F-09 und F-10 (entschieden am 28.11.2026) verbindet sich die App direkt mit dem Hub. Nach der geprüften Erstübertragung übernimmt der Hub den Abgleich für diese Daten. Der [Sync-Vertrag](RECHNUNGS-SYNC.md) beschreibt das versionierte Manifest, die Hub-Endpunkte für Probelauf und Übernahme sowie den späteren laufenden Abgleich.
- Auf den Probelauf mit Bericht folgt die vollständige Prüfung der Anhänge per SHA-256. Die Übernahme setzt in einer Transaktion je Mandant auch die Zähler pro Serie und Zeitraum auf das Maximum. Danach prüft die App den Abschlussbeleg. Die Herkunft bleibt unter `(tenant_id, origin_ref = legacy:<uuid>)` stabil. Optional lassen sich Anlagen später als DMS-Dokument verknüpfen.
- Finale Belege behalten Nummer, Summen, Zeitstempel und vorhandenes Original-PDF. Die Konformitätsprüfung meldet Abweichungen zur neu berechneten Summe. Erst nach geprüfter vollständiger Übernahme und iCloud-Schreibstopp auf allen beteiligten Geräten wechselt die App in den Hub-Modus.
- Rückwechsel ist eine gesonderte geprüfte Migration. Die Hub-Anmeldung für Apps folgt in AB1, die Erstübertragung in R4b, der laufende Abgleich in R4c und Layouts in R6e.
- Akzeptanz und Stand je Teilpaket stehen in der [Roadmap](ROADMAP.md) und im [Handoff](handoff/WP-R4.md).

### 8.1 Kunden und Artikel aus einer Datei (Karte 2197CF55)

Für Kunden und Artikel gibt es einen einfachen Weg ohne Abgleich: `POST /api/v1/tenants/{tenant}/invoice/takeover`, in der Oberfläche „Kunden → Aus Totals übernehmen“, für Agenten `invoice_take_over_master_data`. Belege, Zahlungen und Nummern gehören nicht dazu; sie bleiben im alten Programm.

- **Datei:** JSON, `format: "lab-hub-master-data"`, `version: 1`, dazu `customers` und `items` (Schema `InvoiceTakeover` im Vertrag), höchstens 8 MB und 10.000 Einträge. Agenten und eigene Programme schicken sie direkt.
- **Totals:** Die Seite nimmt die im Finder komprimierte Totals-Datenbank (`.totalsdb`, `.totalsdb3`) und macht daraus im Browser dieselbe Anfrage (`totals.ts`, `sqlite.ts`, `zip.ts` in `pwa/src/lib/modules-impl/invoice/`). An den Server gehen nur Kunden, Lieferanten und Artikel; Belege und der Rest der Datenbank verlassen das Gerät nicht. Angaben ohne eigenes Feld (Kundennummer, Telefon, Bankverbindung ohne gültige IBAN …) stehen in der Notiz.
- **Wiederholbar:** Jeder Eintrag trägt eine feste `origin_ref`. Sie steht je Mandant in `invoice_takeover_origins`. Ein zweiter Lauf legt nur Neues an; was hier geändert wurde, bleibt. Ein hier gelöschter Kunde oder Artikel kommt nicht wieder (Karte 3FC0EF22).
- **Vorhandene Einträge:** Gibt es genau einen Kontakt mit demselben Namen (und ohne abweichende PLZ) bzw. einen Artikel mit gleicher Nummer und gleichem Namen, wird er weiterbenutzt; nur fehlende Angaben kommen dazu. Ist nur die Artikelnummer vergeben, kommt der Artikel ohne Nummer.
- **Vorschau:** `dry_run` (Vorgabe `true`) ist derselbe Lauf, am Ende zurückgerollt; ihre Zahlen sind deshalb die echten. Artikel ohne Steuersatz kommen nur mit `default_tax_rate`.
- **Rechte:** `invoice.master.manage`, `contact.contact.create`, `contact.contact.update`. Zwei gleichzeitige Läufe eines Mandanten warten aufeinander.

### 8.2 Artikelseite (Karte 3FC0EF22)

- **Seite „Artikel“** (`/invoice/items`): Liste nach Name mit Suche über Name und Nummer, anlegen, ändern, löschen. Lesen mit `invoice.master.read`, schreiben mit `invoice.master.manage`; ohne Schreibrecht nur Ansicht. „Beim Schreiben eines Belegs anbieten“ ist das Feld `active`. Lagerangaben zeigt die Seite noch nicht und ändert sie nicht.
- **„Artikel einfügen“** im Beleg: Name und Beschreibung, Einheit, Steuersatz und Preis werden als Position **kopiert**, Menge 1. Das Fenster bleibt für den nächsten Artikel offen („Fertig“ schließt es); „n× im Beleg“ zählt Positionen mit demselben Text. Ein fehlender Artikel lässt sich dort anlegen und direkt einfügen. Die Position merkt sich den Artikel (`item_id`): spätere Änderungen wirken nicht auf Belege, aber solange eine gespeicherte Position auf den Artikel verweist, bleibt er erhalten. Der Preis folgt dem Beleg (netto oder brutto); die Datenbank rechnet `net_unit_price` und `gross_unit_price` auf 4 Stellen. Ein Bruttopreis kann bei großen Mengen im Nettobeleg um Cent abweichen.
- **Löschen:** Steht der Artikel in einem gespeicherten Beleg (auch Entwurf), antwortet der Server mit 409; die Seite bietet dann „Nicht mehr anbieten“ an. Positionen ohne `item_id` (von Hand geschrieben, Altbestand) halten keinen Artikel fest.
- **Agenten:** `invoice_list_items`, `invoice_get_item` (Scope `invoice.items.read`), `invoice_create_item`, `invoice_update_item`, `invoice_delete_item` (Scope `invoice.items.write`), mit denselben Rechten und Prüfungen wie die Seite.

## 9. Verknüpfung mit dem DMS

- **Umgesetzt (Karte 87B0610A):** Ist das PDF einer Rechnung oder Gutschrift fertig, meldet ein Trigger auf `invoice_render_states` den Beleg in derselben Transaktion in der Kerntabelle `document_filings` an (Titel, Nummer, Datum, Kunde, Betrag, Datei). Das DMS legt ihn als Dokument vom Typ „Ausgangsrechnung“ ab (`DMSRecordFiling`) und verknüpft per `links(invoice.document → dms.document, kind=attachment, source=rule)`. Die E-Rechnung steckt im PDF; die Datei (`files`) ist dieselbe, nichts wird doppelt gespeichert.
  - Ohne aktives `dms` bleibt die Anmeldung liegen. Wird es später eingeschaltet, legt derselbe Schritt alles Liegengebliebene ab, auch Belege von vor dem Update (Migration `invoice_057`). `UNIQUE (tenant_id, record_type, record_id)` schließt Dubletten aus. Liegt dasselbe PDF schon von Hand hochgeladen vor, wird dieses Dokument verknüpft.
  - Der Schritt läuft im Leerlauf des Workers mit `dms.ocr`. Solange der Worker andere Aufträge abarbeitet, wartet die Ablage. Ein Fehlschlag wird mit wachsendem Abstand (höchstens ein Tag) wiederholt.
  - Die Oberfläche zeigt an der Rechnung „In docs ansehen“, im Dokument „In Rechnungen ansehen“. MCP: `invoice_get_document.filed_document_id`, `dms_get_document.filed_record`.
  - Die Anmeldung nennt auch die Art des Belegs (`document_filings.kind`). „docs“ zeigt eine Gutschrift deshalb als „Gutschrift“ (Marke, Spalte „Art“, Filter, API-Wert `credit_note`); der Dokumenttyp bleibt bei beiden „Ausgangsrechnung“.
  - Der Steuerberater-Export (`InvoiceAdvisorExport`) nimmt Verknüpfungen der Art `attachment` mit und enthält damit auch die abgelegten Ausgangsrechnungen.
- Eingangsrechnung: DMS-Dokument mit Feldern aus Text/E-Rechnung → Vorschlag „Ausgabe anlegen“ (`suggestion kind=link`) → nach Bestätigung Entwurf in `invoice_expenses` + Link `evidence`.
- Zahlung: Beleg (Quittung/Kontoauszugsseite) → `payment_proof`.
- Alle Verknüpfungen mit Quelle, umkehrbar, auditiert; finale Belege behalten Verweis auf Dokument-ID **und** Hash, damit ein nachträgliches Löschen im DMS blockiert wird (MODUL-DMS Abschnitt 8).
- Akzeptanz: Finalisieren mit DMS aus → kein Fehler, kein Link; mit DMS an → genau ein Dokument, Wiederholung erzeugt kein zweites.

## 10. API-Entwurf (Auszug)

Basis `/api/v1/tenants/{t}/invoice`: `contacts` (Kern, nicht hier), `items`, `series`, `documents` (CRUD, `POST /{id}/finalize`, `POST /{id}/cancel`, `POST /{id}/convert`, `GET /{id}/pdf`, `GET /{id}/e-invoice`), `payments`, `expenses`, `reports/euer`, `reports/vat`, `imports/legacy`, `exports/legacy`. Berechtigungen `invoice.*` (`document.read|write|finalize|cancel`, `payment.write`, `report.read`, `import.run`). Fehlercodes u. a. `document_final_immutable`, `number_conflict`, `series_not_found`.

## 11. Meilensteine

| M | Inhalt | WP |
| --- | --- | --- |
| R0 | Spike: Rechenkern unter Linux, Testvektoren | WP-R0 |
| R1 | Stammdaten: Einstellungen, Serien, Artikel, Belegtypen | WP-R1 |
| R2 | Belege (Entwurf), Positionen, Berechnung, Zustandsautomat, Finalisieren mit Hub-Zähler | WP-R2 |
| R3 | Zahlungen, Gutschrift/Umwandlung, Verknüpfungen Beleg↔Beleg | WP-R3 |
| R4 | Übernahme und Abgleich der bisherigen App | WP-R4a–R4c |
| R5 | E-Rechnung Erzeugung (Server) | WP-R5 |
| R6 | Renderer-Spike, Server-Renderer und Layout-Engine (Pflicht) | WP-R6a, WP-R6 |
| R7 | Ausgaben, EÜR/USt-Berichte | WP-R7 |
| R8 | DMS-Verknüpfung | WP-X1 |

## 12. R0 – Spike Rechenkern (WP-R0, 01.11.2026)

Geprüft wurde, ob der Rechenkern der bisherigen App unter Linux nutzbar ist. Entschieden (F-27, 07.11.2026): Neuimplementierung im Hub gegen Testvektoren (Abschnitt 3).

**Testvektoren:** `backend/Tests/Fixtures/invoice-vectors/` (`rounding.json` 14, `document-totals.json` 16, `number-format.json` 15, `balances.json` 5 = 50 Vektoren). Eingaben synthetisch, alle Beträge, Mengen und Sätze als Dezimal-Strings. Sie decken Rundung nur je Steuersatz auf Dokumentebene, Netto-/Brutto-Modus, Positions-/Dokumentrabatt, Zusatzkosten, Gutschrift, Rundungsmodi, Nummernformat-Token und Fehlerfälle sowie Salden ab. Erwartungswerte ohne Nachkomma-Nullen (`"291.9"`): Tests vergleichen numerisch, nicht als Text.

**Offen:** Skonto-Quelle (F-32). F-08 ist am 27.11.2026 entschieden (Typst, ADR 0008).

## 13. R1 – Stammdaten (WP-R1, 17.11.2026)

Umgesetzt als HubModule `invoice` (`backend/Sources/HubModuleInvoice/`), Migration `invoice_027_master` (Expand-only, Revert vorhanden, `schema_version` unverändert wie beim DMS). Routen unter `/api/v1/tenants/{tenant}/invoice/` (Vertrag `contracts/openapi.yaml`):

| Bereich | Route | Tabelle | Besonderheiten |
| --- | --- | --- | --- |
| Absender/Einstellungen | `settings` (GET, PUT, PATCH) | `invoice_settings` (eine Zeile je Mandant) | PUT ersetzt, PATCH ändert nur die genannten Felder (Seite „Absenderdaten“, MCP; der erste Eintrag braucht `sender_name`), `rev` zählt; IBAN mit Prüfziffer, Land ISO-2, Währung ISO-4217, Zahlungsziel, Kürzel für `{ABBR}` |
| Steuerzeiträume | `tax-periods` | `invoice_tax_periods` | `standard` (Regelbesteuerung) oder `small_business`; Zeiträume überlappen nie (API 409 `tax_period_overlap`, Trigger als Rückfall, Sperre je Mandant) |
| Belegtypen | `document-types` | `invoice_document_types` | feste Arten `quote`, `order_confirmation`, `delivery_note`, `invoice`, `credit_note`; Standardserie optional |
| Nummernserien | `series` | `invoice_series` | Format-Syntax `{YYYY} {YY} {MM} {N:n} {ABBR} {CLIENT} {PROJECT}`, Gültigkeitsbereich folgt aus dem Format; Zähler liegt im Kern |
| Artikel | `items` | `invoice_items` | `numeric(18,4)`/`numeric(7,4)`, Beträge nur als Dezimal-Strings |

Zählerschlüssel (Grundlage für WP-R2): `CounterKey(space: "invoice", name: <serie-uuid>[-<jjjj>[-<mm>]])`, je nach Gültigkeitsbereich fortlaufend, je Jahr oder je Monat. Eine Serie gilt als benutzt, sobald ein Zähler-Eintrag existiert (auch durch `start_number`); dann sind Format und Löschen gesperrt (409 `series_in_use`). `start_number` beim Anlegen hebt den Zähler des laufenden Zeitraums (UTC, Datenbankuhr) über `ensureAtLeast` an (Audit `counter.raised`). Nummernformat und Zählerschlüssel sind gegen die Testvektoren `number-format.json` geprüft (F-27: Neuimplementierung). Seit Karte 87A186A3 (Migration `invoice_054_series_start`) speichert die Serie `start_number`: Jeder Zeitraum ohne Zähler beginnt damit; einen laufenden Zeitraum hebt sie nie an.

Berechtigungen: `invoice.master.read` (accountant, member, tax_advisor, Owner) und `invoice.master.manage` (accountant, Owner); `customer_viewer` hat keinen Zugriff auf Stammdaten (Annahme, da hier keine feinere Matrix steht). Anlegen akzeptiert optional `Idempotency-Key`. Annahmen und offene Punkte: `docs/handoff/WP-R1.md`.

## 14. R2 – Belege, Berechnung, Finalisieren (WP-R2, 23.11.2026)

Migration `invoice_028_documents` (Expand-only, Revert vorhanden), Code in `backend/Sources/HubModuleInvoice/` (`InvoiceCalculator`, `InvoiceDocuments`, `InvoiceDocumentMigrations`). Routen unter `/api/v1/tenants/{tenant}/invoice/documents` (Vertrag `contracts/openapi.yaml`):

| Route | Berechtigung | Verhalten |
| --- | --- | --- |
| `GET documents` | `invoice.document.read` | Liste (Filter `status`, `kind`, `contact_id`), ohne Positionen |
| `POST documents` | `invoice.document.create` | Entwurf ohne Nummer; Summen rechnet der Server; optional `Idempotency-Key` (die Oberfläche sendet ihn immer, damit eine verlorene Antwort keinen zweiten Entwurf ergibt); eine Rechnung beginnt ohne `header_text`/`footer_text` mit den Texten der Einstellungen, `null` lässt sie leer |
| `GET documents/{id}` | `invoice.document.read` | Beleg mit `lines`, `charges`, `tax_totals` |
| `PATCH documents/{id}` | `invoice.document.update` | Kopf teilweise, `lines`/`charges` ersetzen komplett; nur Entwurf (sonst 409 `document_final_immutable`) |
| `DELETE documents/{id}` | `invoice.document.update` | nur Entwurf |
| `POST documents/{id}/finalize` | `invoice.document.finalize` | siehe unten; eine Rechnung braucht `delivery_date` (sonst 422 `required`), bei `delivery_period` = `month` zählt nur der Monat; optional `If-Match` mit der zuletzt gelesenen `rev`: weicht sie ab, 412 `precondition_failed`, der Beleg bleibt ein Entwurf ohne Nummer. Die Oberfläche sendet sie immer und zeigt dann die neue Fassung mit Hinweis; MCP nimmt sie als `rev` |

**Zeilenarten (Karte 694E14F5):** `item` (Position mit Menge, Einheit, Preis, Steuersatz; die erste Zeile einer mehrzeiligen Beschreibung wird fett gedruckt), `text` (Text ohne Betrag), `heading` (Zwischenüberschrift über den folgenden Positionen, ohne Nummer, bleibt beim Seitenumbruch bei der nächsten Position). In die E-Rechnung gehen nur `item`-Zeilen, die Einheit als Code nach UN/ECE Rec. 20.

**Rechenkern** (`InvoiceCalculator`, F-27: Neuimplementierung gegen `backend/Tests/Fixtures/invoice-vectors/`): Rundung nur je Steuersatz auf Belegebene, Netto- und Brutto-Modus, Positions- und Belegrabatt (Prozent oder fester Betrag), Zusatzkosten ohne Rabatt, Rundungsmodi `halfAwayFromZero`/`halfEven`/`towardZero`, Zweitmenge. Alle 14 + 16 Vektoren grün (die 15 Zahlenformat- und 5 Saldo-Vektoren betreffen WP-R3/R6). Beträge nur als Dezimal-Strings, nie Gleitkomma; Summen auf 2 Stellen. Der Client sendet keine Summen (422 `unknown_field`), sie entstehen bei jedem Speichern aus den gespeicherten Zeilen.

**Finalisieren** (eine Transaktion, mit `Idempotency-Key` zusätzlich atomar mit dem Schlüssel): Beleg sperren (`FOR UPDATE`), Status und Revision (`If-Match`) prüfen → Vorbedingungen (Kontakt, mindestens eine Positionszeile, aktive Serie aus Beleg oder Standardserie des Belegtyps, Absender-Einstellungen vorhanden; sonst 422) → Nummer über `CounterService.next(on:)` mit dem Schlüssel aus `InvoiceNumbering.counterKey` (Zeitraum nach **Belegdatum**, nicht nach Finalisierungszeitpunkt) → Format der Serie → Steuerregime aus dem Steuerzeitraum zum Belegdatum (sonst `standard`) → Absender (Einstellungen) und Empfänger (Kontakt, erste Adresse) als `jsonb` einfrieren → SHA-256 über Inhalt, Nummer, Zählerwert, Serie, Regime, Absender, Empfänger → Status `final`. Jeder Fehler rollt den Zähler mit zurück (keine Nummernlücke); eine bereits belegte Nummer (Altbestand) = 409 `number_conflict`; zweites Finalisieren = 409 `document_final_immutable`.

**Unveränderlichkeit in der Datenbank:** Trigger `invoice_documents_guard` (UPDATE/DELETE eines nicht-Entwurfs scheitern, Kontakt muss zum Mandanten gehören) und `invoice_children_guard` (Positionen, Zusatzkosten, Steuersummen eines nicht-Entwurfs: INSERT/UPDATE/DELETE scheitern); CHECKs: Entwurf ⇔ keine Nummer/kein Finalisierungszeitpunkt, final braucht Serie, Hash, Absender, Empfänger; Teilindex `(tenant_id, series_id, number) WHERE number IS NOT NULL` hält Nummern eindeutig. Korrektur eines finalen Belegs erfolgt später per Gutschrift (WP-R3), nie durch Ändern.

Berechtigungen (jetzt vom Modul deklariert, aus dem Kernkatalog `Tenancy/Roles.swift` entfernt): `read` accountant/member/tax_advisor/Owner, `create` und `update` accountant/member/Owner, `finalize` nur accountant/Owner. Annahmen und offene Punkte: `docs/handoff/WP-R2.md`.

## 15. R3 – Zahlungen, Skonto, Gutschrift, Umwandlung (WP-R3, 25.11.2026)

Migration `invoice_029_payments` (Expand-only, Revert vorhanden), Code `InvoicePayments`, `InvoiceLinks`, `InvoicePaymentMigrations`. Vertrag `contracts/openapi.yaml`; Basis `/api/v1/tenants/{tenant}/invoice/`:

| Route | Berechtigung | Verhalten |
| --- | --- | --- |
| `GET/POST payments`, `GET payments/{id}` | `invoice.payment.read` / `.write` | Zahlung entsteht immer ohne Zuordnung; Filter `unassigned`, `contact_id` |
| `GET payments/{id}/suggestions` | `invoice.payment.read` | nur Lesen; offene Rechnungen mit Begründung (Nummer im Verwendungszweck, Betrag, Betrag mit Skonto, Kontakt) |
| `POST payments/{id}/allocations` | `invoice.payment.write` | einziger Weg zur Zuordnung: `document_id`, `amount`, optional `skonto_amount`, `overpayment`, Pflicht `confirmed: true` |
| `DELETE payments/{id}/allocations/{allocation}` | `invoice.payment.write` | Rücknahme, Historie bleibt |
| `POST payments/{id}/void` | `invoice.payment.write` | Storno mit Grund, nur ohne aktive Zuordnung |
| `POST documents/{id}/payments` | `invoice.payment.write` | Karte 87A186A3: Zahlung an der Rechnung in einem Schritt (Betrag, Datum, Art), Antwort ist der Saldo. An einer finalen Gutschrift ist es die Rückzahlung an den Kunden (Karte 4FFFA48B, `direction = out`), höchstens das Guthaben (`amount exceeds_refundable`) |
| `DELETE documents/{id}/payments/{payment}` | `invoice.payment.write` | nimmt Zahlung oder Rückzahlung zurück: Zuordnung aufgehoben, Zahlung storniert, wenn sie nur diesen Beleg deckte |
| `GET documents/{id}/balance` | `invoice.payment.read` | `paid`, `skonto`, `credited`, `refunded`, `refunds`, `open_balance`, `total_balance`, Status; auch für eine finale Gutschrift |
| `POST documents/{id}/convert` | `invoice.document.create` | Entwurf der Zielart aus finalem Beleg, Verknüpfung `conversion` |
| `POST documents/{id}/credit-note` | `invoice.document.create` | Gutschrift-Entwurf mit negierten Mengen, Verknüpfung `credit_note`; PDF, Vorschau und E-Rechnung nennen Nummer und Datum der Rechnung; wurde der Kontakt der Rechnung inzwischen zusammengeführt, mit dem Zielkontakt |
| `GET/POST documents/{id}/links`, `DELETE …/links/{link}` | `invoice.document.read` / `.update` | von Hand nur `reference`; Systemverknüpfungen nicht entfernbar |

**Zuordnung nie still:** Beleg, Betrag und Skonto kommen ausschließlich aus der bestätigten Anfrage; `confirmed_by`/`confirmed_at` und Audit werden gespeichert.

**Skonto (Annahme F-32):** Bedingung `skonto_percent` + `skonto_days` am Beleg (nach dem Finalisieren unveränderlich). Gewährt wird nur ausdrücklich, bei Zahldatum ≤ Belegdatum + Tage, höchstens Satz × (Brutto − Gutschriften), und nur wenn Zahlung plus Skonto den Rest ausgleichen.

**Salden:** `open_balance` = Brutto − Zahlungen − Skonto; `total_balance` zieht finalisierte Gutschriften ab (Vektoren `balances.json`).

**Invarianten in der Datenbank:** Zuordnungen ≤ Zahlbetrag; über Rechnung abzüglich Gutschriften nur mit Kennzeichen `overpayment`; nur finale Rechnungen gleicher Währung und gleichen Mandanten; Zahlungen und Zuordnungen nie ändern oder löschen (nur Storno/Rücknahme); Systemverknüpfungen zu finalen Belegen nie ändern oder löschen. Parallele Zuordnungen serialisieren über Zeilensperren (Zahlung, dann Beleg). Annahmen und offene Punkte: `docs/handoff/WP-R3.md`.

**Offene Posten (Karte 3388EE4C, 19.12.2026):** `GET invoice/open-items/summary` zählt finale Rechnungen mit Restbetrag (offen, überfällig, bald fällig = 7 Tage), `GET invoice/open-items?filter=open|overdue|due_soon` listet sie; beide mit `invoice.payment.read`, gleicher Saldo wie oben. Die PWA kann noch kein Fälligkeitsdatum erfassen (es kommt aus Import, App oder API).

**Zahlungsstand in Listen (Karte FF6C6457, 30.12.2026).** `GET invoice/documents` und `GET invoice/open-items` liefern für finale Rechnungen mit `invoice.payment.read` den `payment_state` aus derselben Saldoabfrage. Ein positiver Restbetrag nach Ablauf des Fälligkeitsdatums gilt auch nach einer Teilzahlung als überfällig. Die PWA zeigt daneben „Offen“, „Teilweise bezahlt“, „Bezahlt“, „Überzahlt“ und bei vollständigem Ausgleich durch Gutschriften „Gutgeschrieben“ an. `GET invoice/documents/{id}/balance` (auch `invoice_get_balance` über MCP) liefert denselben Stand im Feld `payment_state`, damit die geöffnete Rechnung dasselbe Wort zeigt wie die Liste; `payment_status` behält seine vier Werte für bestehende Clients. Bei einem Ladefehler meldet die Belegliste „Die Belege konnten nicht geladen werden.“, bei Serverfehlern mit Referenz. Der Leerzustand setzt eine erfolgreiche Abfrage voraus.

**Begrenzte Listen (Karte 32A6A6AE).** Die HTTP-Listen für Belege, offene Posten, Belegverknüpfungen, Fremdaufträge und Rechnungsstammdaten enthalten bis zu 1000 passende Einträge und `has_more`. Genau 1000 Treffer ergeben `false`. Bei `true` erklärt die PWA in der Belegliste und unter den offenen Posten, dass es weitere Einträge gibt. `invoice_list_documents` und `invoice_list_open_invoices` melden im MCP ebenfalls `has_more`, bezogen auf das aufgerufene Limit (1 bis 200, Standard 50).

**Entwurf löschen, Gutschrift, Rückzahlung (Karte 4FFFA48B, 01.01.2027).** Ohne Migration, mit den vorhandenen Wegen: `DELETE documents/{id}` löscht jeden Entwurf (`invoice.document.update`, `If-Match` mit der gelesenen `rev`), fertige Belege bleiben (409 `document_final_immutable`). Die Seite fragt vor dem Löschen und vor einer Gutschrift nach und nennt den Beleg; Abbrechen legt nichts an. Die Rückzahlung steht an der finalen Gutschrift und nutzt dieselben Routen wie die Zahlung. Der Saldo einer Gutschrift hat dieselbe Form wie der einer Rechnung: `total_balance` ist das Guthaben, das noch zurückgezahlt werden kann (negativ), nämlich der Rest der Gutschrift, höchstens aber das Guthaben an ihrer Rechnung. Was nie bezahlt wurde, wird also nicht zurückgezahlt. Mehrere Gutschriften einer Rechnung teilen sich das Guthaben (Sperre: Gutschrift, dann Rechnung). `refunds` nennt die Rückzahlungen, an der Rechnung die aller ihrer Gutschriften. `payment_state` ist `credited`, wenn alles Gezahlte zurückgeflossen ist. `POST payments` mit `direction = out` und Zuordnung bleibt für Clients, dort begrenzt allein die Gutschrift. MCP: `invoice_delete_draft`, `invoice_convert_document` verlangt für `credit_note` `confirmed: true`, `invoice_record_payment`, `invoice_take_back_payment` und `invoice_get_balance` nehmen auch eine Gutschrift. Tests: `InvoiceWriteTests`, `pwa/e2e-mock/invoice-refund.spec.ts`, `pwa/e2e/invoice-refund.spec.ts`.

## 16. R6c – PDF-Erzeugung als Job, Speicherung, Download (WP-R6c, 27.11.2026)

Migration `invoice_030_render` (Expand-only, Revert vorhanden), Code `Render/InvoiceRenderJob`, `Render/InvoiceRenderRoutes`, `Render/InvoiceRenderMigrations`, `InvoiceModuleHooks`. Übergabe `docs/handoff/WP-R6c.md`. Basis `/api/v1/tenants/{tenant}/invoice/`:

| Route | Berechtigung | Verhalten |
| --- | --- | --- |
| `GET documents/{id}/pdf` | `invoice.document.read` | das beim Finalisieren erzeugte PDF (PDF/A-3b) aus dem Objektspeicher; `ETag` = SHA-256; 409 `document_not_final`, `render_pending` (mit `Retry-After`), `render_failed`, `render_not_started` |
| `POST documents/{id}/render` | `invoice.document.finalize` | idempotent: fertig → 200 `ready`; läuft → 202 `pending`; sonst (fehlgeschlagen, vor R6c finalisiert) genau ein neuer Auftrag → 202 |

**Ablauf:** `finalize` reiht den Job `invoice.render` in derselben Transaktion ein (Rollback = kein Job). Der Worker rendert nur aus den eingefrorenen Belegdaten, speichert die Bytes inhaltsadressiert, registriert sie in `files` und schreibt die Zustandszeile `invoice_render_states` (Layoutschlüssel und -version, Inhalt-Hash der Eingabe, SHA-256, `file_id`, Rendererversion). Abschluss nur als Lease-Besitzer; zwei Worker oder doppelte Jobs ergeben ein PDF und eine Zeile.

**Invarianten in der Datenbank:** Zustandszeile nur für einen finalen Beleg mit dessen Inhalt-Hash und einer Datei desselben Mandanten und derselben Prüfsumme; nie ändern, löschen oder leeren; der Fremdschlüssel auf `files` ist RESTRICT, damit keine Löschfunktion (DMS-Löschen, Aufräumen unreferenzierter Bytes) eine referenzierte Beleg-Datei entfernt. **Ein fertiges PDF wird nie neu erzeugt** (F-37: Belege vor WP-R5 behalten ein PDF ohne eingebettetes XML).

## 17. R6d – Layoutmodell V1, Logos, Zuordnung, Vorschau (WP-R6d, 27.11.2026)

Migration `invoice_031_layouts` (Expand-only, Revert vorhanden), Code `Render/InvoiceLayoutModel`, `Render/InvoiceLayoutRoutes`, `Render/InvoicePreviewJob`, `Render/InvoiceLayoutMigrations`. Übergabe `docs/handoff/WP-R6d.md`. Basis `/api/v1/tenants/{tenant}/invoice/`:

| Route | Berechtigung | Verhalten |
| --- | --- | --- |
| `GET/POST layouts`, `GET layouts/{id}` | `invoice.master.read` / `.manage` | Layout mit neuester Version; Anlegen = Version 1 |
| `POST layouts/{id}/versions`, `GET layouts/{id}/versions/{n}` | `.manage` / `.read` | neue, unveränderliche Version (fortlaufend); ältere bleiben abrufbar |
| `POST layouts/logos` | `invoice.master.manage` | rohes PNG/JPEG (415 sonst), Bytes passend zum Typ, gültige Struktur, kein CMYK (`cmyk`, seit 01.01.2027), ≤ 6000×6000 px, ≤ 4 MB (413; bis 29.12.2026 2000 px und 512 KiB) |
| `GET/PUT layout-assignments` | `.read` / `.manage` | Zuordnung je Belegart und/oder Serie, beide leer = Vorgabe |
| `POST documents/{id}/calculate` | `invoice.document.update` | WP-F6b: Summen eines Entwurfs mit noch nicht gespeicherten Positionen (`lines`), gerechnet wie beim Speichern; schreibt nichts; 409 `document_final_immutable` |
| `POST documents/{id}/preview` | `invoice.document.update` | Vorschau eines Entwurfs (optional `layout_id`), 202; 409 `document_not_draft`, 429 bei 20 gültigen Vorschauen |
| `GET previews/{id}` | `invoice.document.read` | PDF, 409 `render_pending`/`render_failed`, abgelaufen 404 |

**Parameter (Schema 1, FRONTEND.md Abschnitt 13 Stufe 1):** `base` = Standardlayout `standard` (Briefkopf rechts), `compact` (8 pt, schmale Ränder, Briefkopf links in einer Zeile, Zeilen abwechselnd hinterlegt) oder `classic` (Briefkopf mittig mit Linie in Akzentfarbe, Tabelle mit Gitter; seit WP-R6, alle mit Tabellenkopf und Kopfzeile auf Folgeseiten und „Seite x von y“), `font` aus `Inter`, `Libertinus Serif`, `New Computer Modern` (Schriften im Worker-Image), `colors.accent`/`colors.text` (`#RRGGBB`), `logo` (`sha256` eines Logos des Mandanten, `width_mm` 10–80, `align`), `texts.header`/`texts.footer` (je ≤ 2000 Zeichen, Platzhalter `{{number}}`, `{{issue_date}}`, `{{due_date}}`, `{{sender}}`, `{{recipient}}`). Unbekannte Felder werden abgelehnt; gespeichert wird die kanonische Form.

**Zuordnung beim Finalisieren:** Belegart und Serie > nur Serie > nur Belegart > Vorgabe > Standardlayout (mit dem Logo des Mandanten, Abschnitt 23); die dann neueste Version wird in `invoice_documents.layout_version_id` eingefroren (Trigger: finaler Beleg unveränderlich). Der Render-Job rendert mit dieser Version und schreibt Layout-Id und Versionsnummer in die Zustandszeile. Neue Versionen wirken nur für künftig finalisierte Belege; ein fertiges PDF bleibt (R6c).

**Vorschau:** Job `invoice.preview` (Priorität 6, vor `invoice.render`), Ergebnis 15 Minuten in `invoice_previews` (Datenbank, kein Objektspeicher, keine `files`-Zeile), Hinweis „ENTWURF – Vorschau, kein gültiger Beleg“ auf jeder Seite, Nummer `ENTWURF`, kein Zählerverbrauch (ADR 0008 Nachtrag R6d).

## 18. R5 – E-Rechnung (CII, XRechnung) (WP-R5, 29.11.2026)

Migrationen `invoice_033_einvoice` und `invoice_034_einvoice_policy` (beide Expand-only, Revert vorhanden), Code `EInvoice/InvoiceEInvoice` (Erzeugung), `EInvoice/InvoiceEInvoiceStore` (Render-Job und Abruf), `EInvoice/InvoiceEInvoiceMigrations`. Übergabe `docs/handoff/WP-R5.md`.

| Route (Basis `/api/v1/tenants/{tenant}/invoice/`) | Berechtigung | Verhalten |
| --- | --- | --- |
| `GET documents/{id}/e-invoice?format=facturx\|xrechnung` | `invoice.document.read` | gespeichertes CII-XML (`application/xml`, `ETag` = SHA-256, Standard `facturx`); 409 `document_not_final`, `render_pending`, `render_failed`, `render_not_started`, `xml_unavailable` (Gründe in `errors`) |

**Ablauf:** Der Render-Job `invoice.render` erzeugt aus denselben eingefrorenen Belegdaten wie das PDF beide Profile: EN 16931 (`urn:cen.eu:en16931:2017`, als `factur-x.xml` ins PDF eingebettet, XMP-Schritt aus ADR 0008) und XRechnung 3.0 (eigenständige Datei). Beide Dateien liegen inhaltsadressiert im Objektspeicher und in `files`; `invoice_einvoices` hält je Beleg und Profil entweder Datei und Prüfsumme oder die Gründe. Alles entsteht in der Transaktion der Zustandszeile des PDF.

**Nur beim ersten Rendern (F-37):** Ein fertiges PDF wird nie neu erzeugt, also auch keine E-Rechnung nachgereicht. Belege, die vor R5 gerendert wurden, antworten mit `document rendered_without_einvoice`; Belege, denen beim Finalisieren Angaben fehlen, bleiben ohne E-Rechnung. Vor der ersten produktiven Rechnung müssen alle Worker auf dem Stand R5 sein (ein älterer Worker rendert PDF ohne XML).

**Warnung beim Abschließen (Karte EE2A0E7B):** Die Weboberfläche und `invoice_finalize_document` fragen nach, wenn eine Rechnung derzeit nur als PDF ausgegeben werden kann. Derselbe Generator wie im Render-Job prüft die eingebettete E-Rechnung (EN 16931) auf den eingefrorenen Daten. `allow_without_einvoice=false` liefert in diesem Fall 409 `finalization_confirmation_required` mit Gründen in `errors`. Die Rechnung bleibt ein Entwurf, ohne Nummer oder Render-Auftrag. Im Dialog kann man abbrechen, eine fehlende USt-IdNr. in den Absenderdaten eintragen oder bewusst trotzdem abschließen. MCP nennt dieselben Feldgründe und nimmt `allow_without_einvoice: true` nach Bestätigung an. Für bestehende HTTP-Clients ist der Standard `true`, für MCP `false`. Zusätzliche Angaben für eine XRechnung werden in der Weboberfläche bei eingetragener Käuferreferenz abgefragt.

**Finalisieren ablehnen (F-40 d, entschieden 29.11.2026):** Die Einstellung `require_einvoice` (Teil von `settings`, Standard `false`, je Mandant) lässt das Finalisieren einer Rechnung oder Gutschrift mit 409 `xml_unavailable` (Gründe in `errors`, Vereinigung beider Profile) scheitern, wenn keine E-Rechnung entstehen kann. Die Prüfung läuft im Finalisieren selbst auf den soeben eingefrorenen Daten (derselbe Generator wie im Render-Job); die Transaktion rollt zurück, es bleibt ein Entwurf ohne verbrauchte Nummer und ohne Job. Angebote und andere Belegarten bleiben frei. Wer ohne PDF-Neuerzeugung (F-37) keine Beleg ohne XML will, schaltet sie vor dem ersten produktiven Beleg ein. Die USt-IdNr. des Absenders wird vorausgesetzt (`sender.vat_id required`); ob das fachlich genügt, bestätigt die Steuerberatung (offen).

**Invarianten in der Datenbank:** Zeile nur für finale Rechnung oder Gutschrift desselben Mandanten, Datei nur desselben Mandanten mit derselben Prüfsumme; entweder Datei oder mindestens ein Grund; nie ändern, löschen oder leeren; Fremdschlüssel auf `files` ist RESTRICT.

**Prüfung (F-26):** Im Server strukturell: Pflichtangaben, Belegart, Steuerkategorie, gespeicherte Summen stimmen je Satz und gesamt. XSD und Schematron (EN 16931, XRechnung) prüft der KoSIT-Validator nur in Tests und CI (`scripts/einvoice-validate.sh`, fest gepinnt, ohne Netz im Prüflauf); er ist in keinem Image des Hubs.

**Gründe, keine E-Rechnung zu erzeugen** (Feld, Code): `kind not_supported` (Angebot, Auftragsbestätigung, Lieferschein); fehlende Pflichtangaben `required`: `number`, `issue_date`, `sender.sender_name`, `sender.country`, `sender.vat_id`, `recipient.display_name`, `recipient.address.country`, `lines`, `due_date` (bei offenem Betrag, außer die Rechnung nennt Skonto); für XRechnung zusätzlich `buyer_reference`, Anschrift, Telefon, E-Mail und IBAN des Absenders, Ort, PLZ und E-Mail des Kunden; `country invalid`, `sender.vat_id`/`recipient.vat_id invalid` (ohne Länderkürzel); `tax_rate`/`tax_regime tax_category_undecided` (F-40); `small_business_with_tax`; `tax_rate invalid`; `skonto_percent too_many_decimals`; `lines credit_must_be_negative`; `totals inconsistent`. Das EN-16931-Profil verlangt weniger als XRechnung, deshalb kann es die eingebettete Datei allein geben.

**Abbildung:** Beträge und Sätze sind die gespeicherten des Belegs (Dezimalarithmetik, kein Gleitkomma, gleiche Eingabe = gleiche Bytes). Positionsrabatt als Nachlass der Position, Belegrabatt und Rundung je Steuersatz als Nachlass oder Zuschlag auf Belegebene („Rabatt“, „Rundungsdifferenz“), Zusatzkosten als Zuschlag; Bruttobelege werden auf netto umgerechnet (Einzelpreis bis acht Nachkommastellen). Negativer Einzelpreis wandert in die Menge (BR-27). Skonto steht in der XRechnung-Syntax `#SKONTO#TAGE=…#PROZENT=…#`. Textpositionen, Kopf- und Fußtext sind Dokumentnotizen. Neues Belegfeld `buyer_reference` (Käuferreferenz/Leitweg-ID, BT-10; Teil des Inhalt-Hashs nur wenn gesetzt, steht als „Ihre Referenz“ im PDF); der eingefrorene Empfänger enthält die erste E-Mail-Adresse des Kontakts (BT-49).

**Annahmen (bis zur Bestätigung):** Die Gutschrift des Hubs (negative Rechnungskorrektur) ist Dokumentart 381 mit positiven Beträgen und Bezug auf die Rechnung (nicht 384, nicht 389); Kontaktstelle des Absenders ist der Absendername; unbekannte Einheiten sind `C62`; Zahlungsart 58 (SEPA) bei EUR, sonst 30. Ein fehlendes Lieferdatum ist zulässig, der Validator meldet dann den Hinweis BR-DE-TMP-32.

Nicht Teil von R5: Eingang und Einlesen von E-Rechnungen, Versand, Oberfläche für Käuferreferenz und Download, Layout-Treue (R6e).

## 19. R2b – Auftrag ohne vorheriges Angebot (WP-R2b, 01.12.2026)

Ein Auftrag (Belegart `order_confirmation`) kann direkt angelegt werden; ein Angebot ist nicht nötig. Der Weg über das Angebot (Umwandlung `quote` → `order_confirmation`) bleibt unverändert. Es gibt **keine Migration** und keine neue Spalte.

| Feld im Beleg (Detail und Liste) | Werte | Bedeutung |
| --- | --- | --- |
| `order_origin` | `direct`, `quote`, `null` | nur bei Aufträgen: `quote`, wenn eine Umwandlungsverknüpfung von einem Angebot existiert, sonst `direct` |
| `order_state` | `open`, `delivered`, `invoiced`, `null` | nur bei finalen Aufträgen; aus den Verknüpfungen abgeleitet: `delivered` mit einem FINALEN Lieferschein, `invoiced` mit einer FINALEN Rechnung (direkt aus dem Auftrag oder über einen finalen Lieferschein), sonst `open` |

- Beide Felder werden bei jeder Abfrage per SQL aus `invoice_document_links` und `invoice_documents` berechnet (Mandant und Beleg über dieselben Prüfungen wie bisher). Sie sind nicht gespeichert, nicht Teil des Inhaltshashs und ändern kein finales Dokument.
- Nummernserie: Aufträge nutzen die Serie ihrer Belegart (Standard `AB-`), unabhängig von der Angebotsserie (`AN-`). Zähler und Finalisieren wie in Abschnitt 4 und 14.
- Lieferschein und Rechnung entstehen wie bisher per Umwandlung (`POST documents/{id}/convert`); aus einem Auftrag ohne Lieferschein darf direkt eine Rechnung entstehen. Rückwärts (Auftrag zu Angebot) bleibt verboten.
- Tests: `InvoiceOrderTests` (AK-R2b-1 bis -4), PWA: `invoice-order.spec.ts` (Mock-E2E, hell/dunkel), `documents.test.ts`.
- Nicht Teil von R2b: Fremdaufträge (Konzept `KONZEPT-FREMDAUFTRAEGE.md`, wartet auf Freigabe), Stammdaten-Oberfläche für Belegarten.

## 20. R7 – Ausgaben, EÜR- und USt-Bericht (WP-R7, 04.12.2026)

Backend und API (die Oberfläche folgt in F6). Die ursprüngliche Migration `invoice_042_expenses` (Expand-only, Revert vorhanden): Tabelle `invoice_expenses`. Code unter `backend/Sources/HubModuleInvoice/Reports/`.

| Route (Basis `/api/v1/tenants/{t}/invoice`) | Berechtigung | Inhalt |
| --- | --- | --- |
| `GET/POST expenses`, `GET/PATCH/DELETE expenses/{id}` | `invoice.expense.read` (Buchhaltung, Mitglied, Steuerberatung), `invoice.expense.write` (Buchhaltung, Owner) | Ausgaben: Rechnungsdatum, Zahldatum (optional), Kategorie, Lieferant, Beschreibung, Belegnummer, Währung, Brutto, Steuersatz, Steuer |
| `GET reports/euer?period=` (oder `year=`) | `invoice.report.read` (Buchhaltung, Mitglied, Steuerberatung) | Einnahmen, Ausgaben je Kategorie, Gewinn |
| `GET reports/vat?period=` | `invoice.report.read` | Umsatzsteuer je Satz, Vorsteuer, Zahllast. Optional `basis=accrual\|cash` zum Vergleich. |
| `PUT payments/{id}/assigned-year` | `invoice.payment.write` | EÜR-Berichtsjahr einer vorhandenen Zahlung zuordnen oder mit `null` zurücksetzen |
| `GET/PUT settings/reporting` | `invoice.master.read\|manage` | Soll/Ist mit Gültigkeit, GWG-Obergrenze und Sammelpostenjahre |
| `POST reports/euer/pdf`, `POST reports/vat/pdf`, `GET reports/pdf/{id}` | `invoice.report.read` | PDF-Auftrag anfordern und innerhalb von 15 Minuten abrufen |
| `POST reports/euer/advisor-export?year=` | `invoice.report.read` und `dms.export.run` bei aktivem DMS | ZIP-Auftrag mit EÜR, GWG-Verzeichnis und den zugehörigen DMS-Belegen |

- **Zeitraum:** `JJJJ`, `JJJJ-Qn` oder `JJJJ-MM` (Grenzen einschließlich, Schaltjahr). Andere Werte sind 422.
- **Ausgaben:** Der Client sendet Brutto und Satz, optional die Steuer laut Beleg (0 bis Brutto; bei 0 % nur 0). Ohne Angabe rechnet der Server die Steuer: Brutto × Satz / (100 + Satz), kaufmännisch auf Cent. Netto ist keine Spalte, sondern immer Brutto minus Steuer. Beträge sind ganze Cent. Löschen ist endgültig, mit Audit-Ereignis `invoice.expense.deleted`.
- **Herkunft:** Jeder Bericht liefert `sources` (Zuordnung, Beleg oder Ausgabe mit Datum, Topf, Satz, Netto, Steuer und Rechenweg `method`) und `notes` (Annahmen). Jede Summe lässt sich so bis zum Beleg zurückverfolgen. Es wird nichts gespeichert; jede Instanz rechnet gleich. Ausgabeposten tragen zusätzlich Lieferant (`supplier`), Belegnummer (`number` = `reference`) und Revision (`rev`). Das Audit (`invoice.expense.created|updated|deleted`) hält je Änderung Brutto, Steuer, Satz, Rechnungs- und Zahldatum, Kategorie und Revision fest, bei Änderung und Löschung auch die alten Werte (`old_*`), ohne Freitext. Ein früher abgerufener Berichtswert bleibt so auch nach Änderung oder Löschung nachvollziehbar.
- **Währung:** Es zählt nur die Währung der Rechnungseinstellungen (Standard EUR); `notes` sagt das, eine Umrechnung gibt es nicht.
- **Listen:** `expenses` und `payments` liefern standardmäßig 50 Einträge. `limit` erlaubt 1–200. Über `next_cursor` und `cursor` geht es seitenweise weiter, `count=true` liefert die Gesamtzahl der passenden Einträge.
- **Export:** `format=csv` liefert je Bericht Kennzahlen, Herkunftsposten und Hinweise. Der Worker erstellt das PDF aus dem beim Anfordern eingefrorenen Bericht. Der Download liefert während der Erzeugung `409 render_pending`, nach einem Fehler `409 render_failed` und nach Ablauf `404`.
- **Belegverknüpfung:** Über die vorhandene Kernroute `POST /links` im Mandanten wird eine `invoice.expense` mit einem `dms.document` verknüpft (typisch `kind=evidence`). Es gelten die Schreibrechte für Ausgabe und DMS-Dokument. Zum endgültigen Löschen eines verknüpften Eintrags zuerst die Verknüpfung entfernen.
- Rechenkern `InvoiceReportCalculator` ohne Datenbank, geprüft gegen die synthetischen Vektoren `backend/Tests/Fixtures/report-vectors/reports.json`.

**Annahmen (keine Steuerberatung, fachliche Freigabe offen):**
1. EÜR nach Zahlungsdatum (§ 11 EStG). Einnahmen sind aktive Zuordnungen nicht stornierter Zahlungen auf finale Rechnungen und Gutschriften. Eine nicht zugeordnete Zahlung fehlt. Das Feld `assigned_year` erfasst regelmäßig wiederkehrende, im 10-Tage-Fenster gezahlte und fällige Ausgaben und Zahlungen (F-42). Vom 22. bis 31.12. ist das Folgejahr zulässig, vom 01. bis 10.01. das Vorjahr. Die Fälligkeit prüft die Buchhaltung. Im Bericht stehen das tatsächliche Zahldatum und das Zieljahr. Bei Monat und Quartal fällt der Betrag in den letzten bzw. ersten Abschnitt des Zieljahrs. Die Zuordnung gilt für die EÜR, einschließlich Umsatzsteuerzahlungen an das Finanzamt. Sie lässt sich bei bestehenden Zahlungen unabhängig von Zahldatum, Betrag und Zuordnungen ändern. Die Änderung wird im Audit und Zahlungs-Feed erfasst.
2. Die Aufteilung einer Teilzahlung auf Steuersätze erfolgt im Verhältnis der Bruttosummen je Satz; der Rest geht an den größten Satz, dann folgt die Steuer je Satz auf Cent.
3. USt Soll (`accrual`, Standard) zählt finale Rechnungen und Gutschriften nach Leistungsdatum, sonst Belegdatum. Ist (`cash`) gilt je Mandant ab einem 1. Januar und zählt nach tatsächlichem Zahlungseingang. Eine frühere Soll-Rechnung bleibt bei Zahlung nach dem Wechsel im Soll. Gutschriften behalten die Versteuerungsart der zugrunde liegenden Leistung. Ein automatischer Rückwechsel mit mehreren Gültigkeitszeiträumen ist offen (N4).
4. Vorsteuer wird nach dem Rechnungsdatum der Ausgabe gezogen. Die Kategorie `vat_payment` (an das Finanzamt gezahlte USt) ist eine EÜR-Ausgabe, aber keine Vorsteuer.
5. § 19 UStG: Für Belege mit `tax_regime = small_business` gibt es keine Umsatzsteuer; sie stehen in `small_business_revenue`. Für Ausgaben in einem Kleinunternehmer-Steuerzeitraum am Rechnungsdatum gibt es keinen Vorsteuerabzug; die Ausgabe zählt brutto.
3a. Soll: vor der Leistung vereinnahmte Anzahlungen (Zahldatum vor Leistungs- bzw. Belegdatum) zählen im Zeitraum der Zahlung, die Leistung zählt nur den Rest (§ 13 Abs. 1 Nr. 1 Buchst. a Satz 4 UStG; Rechtsprüfung 08.12.2026, `RECHTSPRUEFUNG-R7B.md`). GWG-Grenze nach Anschaffungsdatum: 410 EUR vor 2018, danach 800 EUR.
6. 0 % in der Regelbesteuerung landet ohne Fallzuordnung gesondert in `zero_rate_undecided` (`EINVOICE-STEUERKATEGORIEN.md`, F-40).
7. Erwartungswerte sind von Hand nachgerechnet (synthetische Fälle, entschieden 04.12.2026, F-43). Der Abgleich mit dem Referenzwerkzeug des Nutzers ist gelaufen (04.12.2026): 6 von 7 vergleichbaren Fällen stimmen auf den Cent, abweichend ist nur der Vorsteuerzeitpunkt (Punkt 4). Der Nutzer hat das als erfüllt bewertet; der Hub bleibt beim Rechnungsdatum (Frage 42826A2B). Bestandsdaten wurden dafür nicht gelesen.
8. **Skonto** (R3, `skonto_amount` an der Zuordnung) mindert das Entgelt. Soll: Korrektur von Entgelt und USt im Zeitraum der Zahlung (§ 17 UStG), je Satz nach Bruttoanteil wie bei Teilzahlungen; der Posten steht mit negativem Betrag und dem Rechenweg „Skonto …“ in `sources`. Ist und EÜR zählen nur den gezahlten Betrag; das Skonto ist nie zugeflossen und braucht dort keine Korrektur.
9. **Nicht enthalten** (in `notes` genannt): degressive AfA und Sonderabschreibungen (§ 7g EStG), Restbuchwert beim Abgang eines Anlageguts. Die Fälle aus F-44 sind seit WP-R7b enthalten (Abschnitt 21): Rückzahlungen an Kunden und Erstattungen durch das Finanzamt (1), die Steuerschuld nach § 13b UStG (2), AfA und GWG für Anlagegüter (3). Jeder umgesetzte Fall verschwindet aus dem API-Hinweis.

- Tests: `InvoiceReportCalculatorTests` (AK-R7-1 bis -4 mit 10 Vektoren, darunter Skonto Soll/Ist/EÜR; AK-R7-10 bis -12: Skonto-Rechenweg, Ausgabeposten, Hinweise und leerer Zeitraum), `InvoiceReportTests` (AK-R7-5 bis -9: CRUD, Prüfungen, Mandantentrennung, Rechte, EÜR und USt über HTTP gegen Postgres, zwei Instanzen, Migration Revert/Reapply; AK-R7-13 bis -15: Skonto und Ausgabeposten über HTTP, leerer Zeitraum, Audit mit Beträgen).

**Rechenweg je Kennzahl (07.12.2026).** Beide Berichte liefern neben den Herkunftsposten (`sources`) die Liste `calculation`. Jede Zahl der Antwort hat dort genau einen Schritt (`figure` = Pfad in der Antwort, `value`): entweder `sum` (`net`, `tax` oder `amount`) über die Posten der genannten `buckets`, bei `rate` oder `category` nur die passenden, oder `add`/`subtract` über weiter oben aufgeführte Kennzahlen. Der Rechenkern rechnet die Zahlen nur über diese Schritte; Zahl und Rechenweg können nicht auseinanderlaufen. Ausgabeposten tragen dafür zusätzlich `category`.

## 21. R7b – Nicht abgebildete Steuerfälle (WP-R7b, 04.12.2026)

Nutzerentscheidung F-44 (04.12.2026): in dieser Reihenfolge (1) Rückzahlungen und Erstattungen, (2) § 13b UStG an der Ausgabe, (3) AfA/GWG. Jeder Fall mit eigenen synthetischen Vektoren in `backend/Tests/Fixtures/report-vectors/reports.json` (Rechenweg je Fall in `why`), Herkunftsposten und `Decimal`. Annahmen ohne Steuerberatung, fachliche Freigabe offen.

**(1) Rückzahlungen an Kunden und Erstattungen durch das Finanzamt.** Migration `invoice_043_payment_direction` (Expand-only, Revert vorhanden): zwei Spalten an `invoice_payments` mit Standardwert, damit bleibt jede bisherige Zahlung, was sie war.

| Feld | Werte | Bedeutung |
| --- | --- | --- |
| `direction` | `in` (Standard), `out` | `out` = Rückzahlung an den Kunden. Zuordnung nur auf eine finale Gutschrift, ohne Skonto und ohne Überzahlungskennzeichen, zusammen höchstens deren Betrag (`amount exceeds_refundable`); auf eine Rechnung 422 `document_id not_a_credit_note`. |
| `kind` | `customer` (Standard), `tax_refund` | `tax_refund` = Erstattung durch das Finanzamt (Einnahmeart). Immer eingehend (`out` + `tax_refund` ist 422 `kind invalid` und in der Datenbank verboten), nie zugeordnet (422 `kind not_allocatable`), nie in `unassigned=true` und ohne Zuordnungsvorschläge. |

- An das Finanzamt **gezahlte** Umsatzsteuer bleibt die Ausgabekategorie `vat_payment` aus R7; es gibt dafür keinen zweiten Weg über Zahlungen.
- **Saldo:** `refunded` = Summe der Rückzahlungen auf die Gutschriften einer Rechnung. `total_balance` = Brutto − Zahlungen − Skonto − Gutschriften + `refunded`. Eine voll zurückgezahlte Gutschrift macht eine überzahlte Rechnung wieder `settled`. Die Datenbankgrenze für eingehende Zuordnungen rechnet `refunded` ebenso mit.
- **EÜR:** Eine Rückzahlung mindert die Einnahmen im Abflussjahr (§ 11 EStG), aufgeteilt je Steuersatz nach dem Bruttoanteil der Gutschrift wie eine Teilzahlung (Abschnitt 20 Punkt 2); `income.net` und `income.vat` sind nach Abzug. Herkunftsposten: Zuordnung mit Topf `refund`, negativen Beträgen und Rechenweg „Rückzahlung an den Kunden …“. Eine Erstattung des Finanzamts ist Betriebseinnahme in der eigenen Zeile `income.tax_refunds` (Posten `kind = payment`, Topf `tax_refund`).
- **USt Ist:** Die Rückzahlung mindert Entgelt und Umsatzsteuer im Zeitraum der Rückzahlung (Topf `output`, negativ). **Soll:** keine Änderung, die finale Gutschrift hat das Entgelt schon an ihrem Datum gemindert. Die Erstattung des Finanzamts ist keine Umsatzsteuer und fehlt im USt-Bericht.
- Vektoren `euer-refund-and-tax-refund`, `vat-cash-refund-q1`, `vat-cash-refund-q2`, `vat-accrual-refund`. Tests AK-R7b-1 (Rechenkern), AK-R7b-2 (HTTP gegen Postgres: Berichte, Grenzen, Saldo), AK-R7b-3 (Datenbankgrenzen am Dienst vorbei, parallele Rückzahlungen über zwei Instanzen), AK-R7b-4 (Migration Revert/Reapply).

**(2) § 13b UStG an der Ausgabe.** Migration `invoice_044_expense_reverse_charge` (Expand-only, Revert vorhanden): Spalte `reverse_charge` (Standard `false`) an `invoice_expenses`; die Datenbank verlangt dazu einen Satz größer 0 und eine andere Kategorie als `vat_payment`.

- **Beträge:** Der Lieferant stellt netto in Rechnung. `gross_amount` ist der gezahlte Betrag und zugleich das Netto (`net_amount` = Brutto). `tax_amount` ist die Steuer, die der Hub schuldet: Brutto × Satz / 100, kaufmännisch auf Cent, oder die Angabe vom Beleg (0 bis Brutto). Satz 0 mit `reverse_charge` ist 422 `tax_rate invalid`, `vat_payment` mit `reverse_charge` ist 422 `reverse_charge invalid`. PATCH rechnet die Steuer neu, sobald Brutto, Satz oder das Merkmal sich ändern; ohne diese Änderung bleibt die gespeicherte Steuer.
- **USt (Soll und Ist gleich):** Steuer nach § 13b im Zeitraum des Rechnungsdatums (eigene Zeile `reverse_charge.net`/`reverse_charge.tax`, Topf `reverse_charge`), in der Regelbesteuerung zugleich Vorsteuer in gleicher Höhe (§ 15 Abs. 1 Nr. 4 UStG, Topf `input`). `payable` = Umsatzsteuer + Steuer nach § 13b − Vorsteuer. Unter § 19 UStG schuldet der Hub die Steuer ebenfalls, ohne Vorsteuerabzug.
- **EÜR:** Ausgabe ist der gezahlte Nettobetrag im Zahljahr, ohne Vorsteuerzeile. Die Steuer läuft über die Voranmeldung; was tatsächlich an das Finanzamt geht (unter § 19 die ganze Steuer nach § 13b), bleibt die Ausgabekategorie `vat_payment`.
- Vektoren `reverse-charge-19`, `reverse-charge-7-rounding`, `reverse-charge-zero-rate` (Ausgaben) sowie `vat-reverse-charge-standard`, `vat-reverse-charge-small-business`, `euer-reverse-charge` (Berichte). Tests AK-R7b-5 (Rechenkern), AK-R7b-6 (HTTP gegen Postgres: Anlegen, PATCH, Berichte, Audit), AK-R7b-7 (Datenbankgrenze, Migration Revert/Reapply).

**(3) AfA und GWG.** Migration `invoice_045_expense_useful_life` (Expand-only, Revert vorhanden): Spalte `useful_life_years` (ganze Jahre 1 bis 50, `null` = gewöhnliche Ausgabe) an `invoice_expenses`; nicht für `vat_payment` (422 `useful_life_years invalid`, in der Datenbank verboten).

- **GWG-Grenze:** Die Buchhaltung setzt die Obergrenze je Mandant zwischen 0 und 800 EUR netto. Es gilt höchstens die gesetzliche Grenze zum Anschaffungsdatum (410 EUR vor 2018), maßgeblich bleibt das Rechnungsdatum. Für Anschaffungsjahre in `pool_years` beträgt die Grenze für den sofortigen Abzug 250 EUR (vor 2018 150 EUR). Beträge darüber bis 1.000 EUR netto werden zu je einem Fünftel im Anschaffungsjahr und in den vier Folgejahren aufgelöst. Beträge über 1.000 EUR folgen der linearen AfA. Bei unterjährigen Berichten erscheint das erste Fünftel im Anschaffungsmonat, die folgenden im Januar.
- **AfA:** darüber linear und monatsgenau ab dem Anschaffungsmonat über die Nutzungsdauer, unabhängig von der Zahlung. Gerechnet wird kumuliert: AfA bis Ende Zeitraum minus AfA bis Ende Vorzeitraum, je Anschaffungskosten × Monate / (Jahre × 12) kaufmännisch auf Cent. So ergibt die Summe über alle Jahre genau die Anschaffungskosten. Herkunftsposten im Topf `depreciation` mit Rechenweg, EÜR-Zeile `expenses.depreciation`; GWG stehen unter `expenses.net`.
- **Anschaffungskosten:** in der Regelbesteuerung das Netto. Die Vorsteuer bleibt Ausgabe im Zahljahr (eigener Posten, Topf `expense`). Unter § 19 UStG ist es das Brutto (die Steuer ist nicht abziehbar), mit § 13b das gezahlte Netto. Die GWG-Grenze prüft immer das Netto.
- **USt:** unverändert. Die Vorsteuer eines Anlageguts zählt wie bei jeder Ausgabe nach Rechnungsdatum.
- Der EÜR-Bericht lädt Anlagegüter auch aus früheren Jahren (Rechnungsdatum bis Ende Zeitraum).
- Vektoren `euer-depreciation-2026`, `euer-depreciation-2028`. Tests AK-R7b-8 (Rechenkern: Rechenweg, Summe über die Nutzungsdauer, Posten im Zeitraum), AK-R7b-9 (HTTP gegen Postgres: Anlegen, Prüfungen, Folgejahr, PATCH, Audit), AK-R7b-10 (Datenbankgrenze, Migration Revert/Reapply).

## 22. Eigenes Rechnungslayout aus einer Layoutdatei (Karte AD085754, 29.12.2026)

Eine Datei `.taxlayout` (Umschlag `format: "lab.layout"`, `formatVersion: 1`, JSON, höchstens 20 MB) beschreibt eine Rechnung mit festen Positionen: Seiten, Textrahmen, Linien, Bilder, Tabelle mit Zeilenvorlagen. Der Hub speichert sie als Layoutversion mit `schema: 2`; Bilder liegen im Objektspeicher und stehen im Layout nur als Prüfsumme. Migration `invoice_052_positional_layouts` (Expand-only, Revert vorhanden). Code `Render/InvoicePositional*`, `Render/InvoiceLayoutFont`, `Render/InvoiceLayoutService`, `MCP/InvoiceLayoutMCPTools`. Basis `/api/v1/tenants/{tenant}/invoice/`:

| Route | Berechtigung | Verhalten |
| --- | --- | --- |
| `POST layouts/import` | `invoice.master.manage` | legt immer ein neues Layout an; ein vergebener Name bekommt „(2)“; 422 `file: …` nennt den Grund, `params.warnings` nennt, was die Datei nicht mitbringt oder was nicht gedruckt wird |
| `PATCH layouts/{id}` | `invoice.master.manage` | Name; Logo (`logo_sha256`, `null` leert den Platz) und Schriften ergeben eine neue Version |
| `DELETE layouts/{id}` | `invoice.master.manage` | verschwindet aus Liste und Zuordnungen; fertige Rechnungen behalten ihre Version |
| `GET layouts/{id}/export` | `invoice.master.read` | dieselbe Datei mit eingesetztem Logo, ohne Schriften |
| `POST layouts/{id}/preview` | `invoice.master.read` | Rechnung mit eigenem Briefkopf und sonst erfundenen Daten, Abruf über `GET previews/{id}` |
| `POST layouts/{id}/duplicate` | `invoice.master.manage` | Kopie für eine Belegart (`document_kind`), Titel passend, Unpassendes ausgeblendet und in `adjustments` genannt |
| `PUT layout-assignments/{kind}` | `invoice.master.manage` | Layout für neue Belege der Belegart, `null` = Standardlayout; das Layout einer Serie geht vor |
| `GET/POST layouts/fonts`, `DELETE layouts/fonts/{sha256}` | `.read` / `.manage` | eigene Schriften des Mandanten |

- **Belegart:** Ein importiertes Layout gehört zu genau einer Belegart (`params.document_kind`, aus `options.documentKind` oder dem Titel der Datei, sonst Rechnung) und lässt sich nur dieser zuordnen (422 `kind_mismatch`). Layouts nur aus Parametern und das Standardlayout gelten für jede Belegart.
- **Kopieren:** `duplicate` setzt den Titel der Zielart und blendet aus, was nicht passt (Zahlungsaufforderung, Zahlungsziel; beim Lieferschein alle Preise). Beim Drucken gilt zusätzlich die Belegart: Ein Lieferschein bekommt nie Preise oder Summen, auch wenn ein Text wieder eingeblendet wird. In Kopien für andere Belegarten folgt die Belegnummer dem Titel (feste Stelle nur bei Rechnungen), lange Titel werden verkleinert. Dieselben Funktionen gibt es über MCP (`invoice_duplicate_layout`, `invoice_set_default_layout` mit `document_kind`).
- **Schriften:** Die Datei nennt Schriften nur beim Namen. Im Worker-Image liegen freie Ersatzschriften (Briefkopf und Fußzeile Nunito Sans, leichte Schnitte im Text Roboto, Helvetica-Namen Liberation Sans; alle OFL oder Apache 2.0). Je Mandant lässt sich eine eigene Datei (`.ttf`, `.otf`, höchstens 5 MB) hochladen; verbietet sie das Einbetten (Kennzeichen in der Datei), wird sie abgelehnt. Die Lizenz selbst kann der Hub nicht prüfen, die Seite weist darauf hin.
- **Ausgabe:** wie jede Rechnung PDF/A-3b mit eingebetteter E-Rechnung (Abschnitt 18), Folgeseiten nach der Vorlage der Datei, Summen auf der letzten Seite.
- **Absenderdaten:** neu sind `sender_addition` (Zusatz zum Namen), `mobile` und `fax`.
- **Grenzen:** Farbraum „Generic RGB“ der Datei wird nach sRGB umgerechnet. Elemente mit Unterelementen, Hintergrundbilder und unbekannte Platzhalter werden nicht gedruckt und stehen als Hinweis am Layout.

Tests: `InvoiceRenderPositionalTests` (Maße, Umbruch), `InvoiceImportedLayoutTests` (HTTP, Rechte, Mandantentrennung), `InvoiceLayoutMCPTests`, `InvoiceEInvoiceImportedLayoutE2ETests` (echter Worker, PDF/A-3 mit E-Rechnung), `pwa/e2e-mock/invoice-layouts.spec.ts`, `pwa/e2e/invoice-layouts.spec.ts` (echtes Image).

## 23. Logo im Standardlayout (Karte 1EC875E5, 01.01.2027)

Ein eigenes Logo braucht keine Layoutdatei. Migration `invoice_058_standard_logo` (Expand-only, Revert vorhanden): `invoice_layouts.is_standard` kennzeichnet je Mandant höchstens eine Zeile, die die Versionen seines Standardlayouts hält. Sie steht in keiner Liste, und die Routen `layouts/{id}` ändern sie nicht.

| Route | Berechtigung | Verhalten |
| --- | --- | --- |
| `GET layouts/standard` | `invoice.master.read` | `logo_sha256`, `version` (0 = nie geändert), `is_default`; auch als `standard` in `GET layouts` |
| `PATCH layouts/standard` | `invoice.master.manage` | `logo_sha256` aus `POST layouts/logos`, `null` entfernt das Logo; neue Version |
| `POST layouts/standard/preview` | `invoice.master.read` | Vorschau mit erfundenen Daten, Abruf über `GET previews/{id}` |

- **Geltung:** ab dem nächsten abgeschlossenen Beleg jeder Art ohne zugeordnetes Layout. Fertige PDF ändern sich nicht.
- **Druck:** links neben dem Briefkopf, höchstens 60 mm breit und 25 mm hoch. Ohne Logo entstehen dieselben Bytes wie vorher.
- **MCP:** `invoice_update_layout` und `invoice_preview_layout` nehmen `layout_id: "standard"`; `invoice_list_layouts` liefert `standard`.
- **Grenze:** Geprüft werden Aufbau, Prüfsummen (PNG), Farbraum und Maße, das Bild wird beim Hochladen nicht dekodiert. Ein absichtlich fehlerhaft gebautes Bild fällt erst in der Vorschau auf.

Tests: `InvoiceStandardLogoTests` (HTTP, Rechte, Mandantentrennung, zwei Instanzen, MCP, Migration), `InvoiceEInvoiceStandardLogoE2ETests` (echter Worker; hoch, quer, durchsichtig; für veraPDF und KoSIT), `pwa/e2e-mock/invoice-layouts.spec.ts`, `pwa/e2e/invoice-layouts.spec.ts` (echtes Image).

## 24. Logo als Vektordatei (Karte E17CDF68, 01.01.2027)

`POST layouts/logos` nimmt auch `image/svg+xml` und `application/pdf` (eine Seite), für das Standardlayout und für Layouts aus Dateien. Im fertigen PDF stehen Pfade, nie ein Bild. Migration `invoice_060_vector_logos` (Expand-only, Revert vorhanden): `invoice_layout_assets.print_svg`, `invoice_logo_checks`. Code `Render/InvoiceVectorLogo*`.

- **Probe (Typst 0.15.1, `--pdf-standard a-3b`, erfundene Logos):** SVG mit Verlauf, Transparenz, Beschneidung, Maske und Mischmodus besteht veraPDF 3b als Pfade; nur SVG-Filter werden zu Pixeln. PDF nimmt Typst in diesem Modus nicht an. Der Worker macht daraus deshalb mit `pdftocairo` SVG-Pfade (eingebettete Schrift wird zu Umrissen, CMYK zu RGB); das Ergebnis besteht veraPDF ebenfalls.
- **Prüfung:** Ein eigener Leser prüft das SVG gegen eine Liste erlaubter Elemente und Eigenschaften, löst Stilregeln auf und schreibt die Datei neu. Werte kommen nur in Schreibweisen durch, die Browser und Druck gleich lesen (Farben als Hex, Name, `rgb()`/`hsl()` mit Kommas; Längen ohne Schriftbezug). Gedruckt und gezeigt wird nur diese neue Fassung (`print_svg`); die Originaldatei bleibt für den Export. Bei PDF prüft der Worker vorher den Aufbau mit `qpdf`. Zum Schluss druckt er jedes Logo einmal zur Probe als PDF/A-3, damit ein angenommenes Logo keine Rechnung aufhält.
- **Ablehnung (422 `logo: …`):** `script`, `external`, `entities`, `text` (Schrift nicht in Pfaden oder nicht eingebettet), `picture`, `effects`, `unsupported`, `size`, `too_complex`, `pages`, `encrypted`, `attachment`, `form`, `type_mismatch`, `invalid`. Grenzen: SVG 2 MB, PDF 4 MB, 64 Ebenen, 10 000 Elemente, 50 000 nach dem Auflösen von Verweisen, Seitenverhältnis höchstens 50 : 1.
- **Ablauf:** Die Antwort wartet auf den Worker (Job `invoice.preview`, höchstens 45 s), sonst 503 `logo_check_unavailable`; gespeichert wird erst nach bestandener Prüfung.
- **Ansehen:** `GET layouts/logos/{sha256}` (`invoice.master.read`) liefert das Logo, wie es gedruckt wird, mit `nosniff` und einer CSP ohne Rechte. Die Oberfläche zeigt es nur als `<img>`, mit gestrichelter Linie am Rand der Datei. Das Seitenverhältnis kommt aus `viewBox` bzw. der Seite.
- **Layoutdateien:** PDF-Logos kommen als Vektor herein und gehen als `pdf` wieder hinaus. Ein SVG steht im Export als `unknown`, weil das Format diese Art nicht kennt; beim Import erkennt der Hub es am Inhalt. Ein Vektorbild, das sich nicht drucken lässt, steht als Hinweis am Layout. Höchstens 3 verschiedene Vektorbilder je Datei (`too_many_pictures`).

Tests: `InvoiceVectorLogoCheckTests` (je abgelehntem Fall), `InvoiceVectorLogoToolTests` (PDF mit echten Werkzeugen), `InvoiceVectorLogoTests` (HTTP, Rechte, Mandantentrennung, Layoutdatei, MCP, Migration), `InvoiceEInvoiceVectorLogoE2ETests` (echter Worker, für veraPDF und KoSIT), `pwa/e2e-mock/invoice-layouts.spec.ts`, `pwa/e2e/invoice-layouts.spec.ts` (echtes Image).
