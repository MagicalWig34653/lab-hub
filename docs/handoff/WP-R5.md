# Handoff WP-R5 – E-Rechnung (CII, XRechnung)

Stand 29.11.2026. Status: **umgesetzt und getestet**; kein Deploy, keine Image-Veröffentlichung. Grundlage: `docs/ROADMAP.md` WP-R5, `docs/MODUL-RECHNUNG.md` Abschnitte 6 und 18, ADR 0008, `docs/OFFENE-FRAGEN.md` F-26, F-37, F-40.

## Umgesetzt
- `EInvoice/InvoiceEInvoice.swift`: CII (D16B) aus den eingefrorenen Belegdaten, rein und deterministisch, Profile EN 16931 und XRechnung 3.0. Fehlt etwas oder ist eine Steuerfrage offen, entsteht keine Datei, sondern eine Liste der Gründe (Regeln und Abbildung: Abschnitt 18).
- Render-Job `invoice.render`: beim ersten Rendern beide Profile erzeugen, das EN-16931-XML über den vorhandenen Factur-X-Schritt als `factur-x.xml` ins PDF einbetten, beide Dateien inhaltsadressiert speichern und in derselben Transaktion wie die PDF-Zustandszeile in `invoice_einvoices` festhalten. Ein fertiges PDF wird dafür nie neu erzeugt (F-37).
- `GET …/invoice/documents/{id}/e-invoice?format=facturx|xrechnung` (`invoice.document.read`), Fehlercode `xml_unavailable` mit Gründen.
- Migration `invoice_033_einvoice` (Expand-only, Revert vorhanden): Spalte `invoice_documents.buyer_reference` (BT-10, wird bei Gutschrift übernommen, „Ihre Referenz“ im PDF) und unveränderliche Tabelle `invoice_einvoices`. Der eingefrorene Empfänger enthält zusätzlich die erste E-Mail-Adresse des Kontakts (BT-49). Hashes bereits finalisierter Belege bleiben nachrechenbar.
- `scripts/einvoice-validate.sh` (F-26, nur Tests und CI): KoSIT-Validator 1.6.3 mit Konfiguration `v2026-08-31`, Prüfsummen und Image-Digest gepinnt, Prüflauf ohne Netz. `scripts/ci-backend.sh` ruft ihn nach den Tests mit mindestens 42 Dateien auf; der arm64-Job filtert zusätzlich `InvoiceEInvoice`.
- Vertrag, `pwa/src/lib/api/types.ts`, Fehlertexte de/en, `docs/LIZENZEN.md`, `deploy/README.md`.

## Akzeptanz
| AK | Test | Inhalt |
| --- | --- | --- |
| R5-1 | `InvoiceEInvoiceTests.testAKR5_1_*` | Summen und Steuersätze aller Rechenvektoren, Rechenregeln je Beispiel, leerer Beleg |
| R5-2 | `…testAKR5_2_*` | Rabatte, Rundungsdifferenz, Skonto, Gutschrift (381, Bezug) |
| R5-3 | `…testAKR5_3_*` | Parteien und Zahlung, gleiche Eingabe = gleiche Bytes, Referenzdatei `Tests/Fixtures/invoice-einvoice/skonto.en16931.xml` |
| R5-4 | `…testAKR5_4_*` | fehlende Angaben und offene Steuerkategorien: Gründe statt Datei |
| R5-5 bis R5-10 | `InvoiceEInvoiceJobTests` | Speicherung und Einbettung, Gutschrift, unvollständige Daten, Zustände, Mandanten und Rechte, Unveränderlichkeit, Migration |
| R5-11 | `InvoiceEInvoiceE2ETests` | Beleg über HTTP anlegen und finalisieren, zwei echte `App worker`, PDF und E-Rechnung abrufen, eingebettetes XML = ausgeliefertes XML |

## Belege (29.11.2026)
Rot vor Grün (lokal, macOS, Postgres 17 in eigenem Container):
- Erzeugung: 12 Tests, 25 Fehler vor der Umsetzung; danach 12 Tests, 0 Fehler.
- Speicherung, HTTP, E2E: 9 Tests, 24 Fehler; danach 9 Tests, 0 Fehler.
- Nachprüfung (BR-CO-25, BR-CO-09): 13 Tests, 5 Fehler; danach alle E-Rechnungs-, Render- und Architekturtests (75) grün. BR-CO-09 lehnt der Validator ab (Gegenprobe), BR-CO-25 prüfen seine CII-Regeln nicht, der Server schon.

E2E (`InvoiceEInvoiceE2ETests`, Typst und qpdf aus Homebrew):
```
E2E R5: RE-0001 PDF 43238 Bytes sha256 6fe663d7a51ad49bca008048badfba7eb5dc4b7190e30254cbdc2ce3094c0d75, factur-x.xml 6187 Bytes sha256 5e12e4470c964695e1c3e381000e0fe3fac244400b6480e360a137d5db2486ad (im PDF identisch), XRechnung 6419 Bytes sha256 ef81f445ce761f61c43fac09dfd763f62746937794078547245fdd5a0f8b87cd
E2E R5: RE-0002 PDF 43366 Bytes sha256 438825c4021a4b6bb76f53183cc5c259ff696bfd5be7167b5115823b428c4149, factur-x.xml 6187 Bytes sha256 87ae61dd87a01e3240897aa021f4bfc74ae83d03905f061423ce8a02abccface (im PDF identisch), XRechnung 6419 Bytes sha256 ed9d203de0e9354acbd7fb74f5d8c9e1026d9166e3bb1962682846997bb0d656
```

KoSIT: lokal 42 von 42 Dateien angenommen (40 Beispiele, 2 aus dem E2E; je 21 in den Szenarien „EN16931 (CII)“ und „EN16931 XRechnung (CII)“), 0 Warnungen und Hinweise. veraPDF 3b lokal 11 von 11 PDF, darunter die mit eingebettetem XML. Gegenprobe: ohne Käuferreferenz abgelehnt (BR-DE-15), falsche Summe abgelehnt (BR-CO-15, BR-CO-16), ohne Lieferdatum angenommen mit Hinweis BR-DE-TMP-32.

Volle Suite lokal (macOS, Postgres 17, Typst 0.15.1, qpdf): 609 Tests, 14 übersprungen (Linux-/OCR-Werkzeugtests), 0 Fehler. PWA: `npm run check` ohne Fehler, 128 Unit-Tests grün. Ein erster voller Lauf war an `testAKST3_2_coreTextNamesNoModule` rot: der Fehlercode enthielt einen Modulnamen im Kern, er heißt deshalb `xml_unavailable`.

CI (GitHub, 29.11.2026), jeweils alle drei Jobs grün:
- Lauf 46254514853 (`c84c651`): amd64 609 Tests, 2 übersprungen, 0 Fehler; KoSIT 42 von 42, 0 Warnungen auf amd64 und arm64.
- Lauf 46254753952 (`1a26598`, letzter Code-Stand): amd64 608 bestanden, 2 übersprungen; arm64 (Filter Render, E-Rechnung, Postgres) 85 bestanden, 0 übersprungen.

Validator-Ausgabe aus Lauf 46254753952, auf amd64 und arm64 gleich:
```
Szenario „EN16931 (CII)“: 21
Szenario „EN16931 XRechnung (CII)“: 21
einvoice-validate: ok (42 von 42 Dateien angenommen, 0 verschiedene Warnungen/Hinweise)
```
veraPDF in demselben Lauf: amd64 11 PDF, arm64 9 PDF, alle PDF/A-3b. E2E `testAKR5_11` bestanden (amd64 0,888 s, arm64 1,456 s). Das `factur-x.xml` von RE-0001 hat auf macOS, Linux amd64 und arm64 dieselbe Prüfsumme wie oben (`5e12e447…`).

## Grenzen und offen
- **F-40 (neu, vor produktivem Betrieb):** Kleinunternehmer, 0-%-Positionen und Absender ohne USt-IdNr. bekommen keine E-Rechnung; das PDF entsteht trotzdem und bleibt ohne XML. Je Mandant lässt sich das Finalisieren in diesen Fällen ablehnen (Einstellung `require_einvoice`, Standard aus; Entscheidung des Nutzers 29.11.2026, Nachtrag unten). Die USt-IdNr. des Absenders bleibt Voraussetzung; die Bestätigung durch die Steuerberatung ist offen. Steuerkategorie für § 19 und 0 % (Frage 3722A4E2) ist unbeantwortet.
- **Kein Nachreichen:** Vor R5 gerenderte oder unvollständig finalisierte Belege erhalten nie eine E-Rechnung (F-37, F-39).
- **Rollout:** vor der ersten produktiven Rechnung alle Worker auf diesen Stand.
- Annahmen (Dokumentart 381, `C62` für unbekannte Einheiten, Kontaktstelle = Absendername, Zahlungsart 58/30): Abschnitt 18.
- Validiert sind synthetische Fälle. Keine Aussage zur steuerrechtlichen Richtigkeit oder zur Annahme durch ein bestimmtes Empfängerportal; ZUGFeRD-Prüfung der PDF-Hülle über veraPDF (PDF/A-3b) und XMP aus R6b.
- Die Oberfläche kennt `buyer_reference` und den Download noch nicht; der Server prüft vor dem Finalisieren nicht, ob eine E-Rechnung möglich ist.
- Schlägt der Prüflauf fehl, weil GitHub die Werkzeuge nicht ausliefert, ist der Job rot; ein Zwischenspeicher ist nicht eingerichtet.

## Nächster Schritt
F-40 (a), (b) und die Bestätigung zur USt-IdNr. mit der echten Steuerberatung bestätigen lassen (Einschätzung 02.12.2026, siehe Nachtrag), danach das Positionsfeld für die 0-%-Fälle bauen; `require_einvoice` vor dem ersten produktiven Beleg einschalten; Oberfläche für Käuferreferenz und Download.

## Nachtrag 29.11.2026: Entscheidungen des Nutzers (Karte WP-R5)
- Frage FF788844 (Kennung ohne USt-IdNr.): USt-IdNr. voraussetzen, mit Steuerberatung bestätigen. Code unverändert (`sender.vat_id required`); die Bestätigung steht als offener Punkt in F-40 und in Abschnitt 18.
- Frage 03804E05 (Finalisieren ablehnen): je Mandant einschaltbar. Umgesetzt: Migration `invoice_034_einvoice_policy` (Spalte `invoice_settings.require_einvoice`, Standard `false`), Feld in den Einstellungen (Vertrag, `types.ts`), Prüfung in `InvoiceDocuments.finalize` mit demselben Generator; 409 `xml_unavailable`, Beleg bleibt Entwurf, keine Nummer, kein Job. Test `InvoiceEInvoiceJobTests.testAKR5_12_*` (rot mit 8 Fehlern, dann grün; mit Standard aus, Ablehnung, Nummer nicht verbraucht, Angebot frei, wieder aus). Die Oberfläche kennt den Schalter noch nicht.
- Frage 3722A4E2 (Steuerkategorie § 19 und 0 %): am 02.12.2026 beantwortet mit „Frag Opus als Steuerberater“; siehe den Nachtrag unten.

## Nachtrag 02.12.2026: Steuerkategorie nach Einschätzung „Opus als Steuerberater“
Die Einschätzung ist **keine Steuerberatung im Rechtssinn** und vor dem Produktivbetrieb vom Nutzer bzw. der echten Steuerberatung zu bestätigen (Volltext, Quellen und offene Unsicherheiten: [EINVOICE-STEUERKATEGORIEN.md](../EINVOICE-STEUERKATEGORIEN.md)).
- **Gesetzt:** `InvoiceEInvoiceTaxPolicy.current` (Standard von `InvoiceEInvoice.build` und damit von Render-Job und Finalisieren): `smallBusiness` = Kategorie E, Satz 0, Text „Steuerfrei nach § 19 Abs. 1 UStG (Kleinunternehmerregelung)“ in BT-120, kein BT-121. Die Prüfung `small_business_with_tax` bleibt.
- **Nicht gesetzt:** `zeroRate` bleibt leer (0 % in der Regelbesteuerung ohne E-Rechnung, `tax_category_undecided`); K, G, O, Z gesperrt. Voraussetzung für die Freigabe weiterer Fälle: ein Positionsfeld `tax_treatment` mit Fallauswahl, Vorbelegung aus Verkäufer- und Kundenprofil, ein Befreiungsgrund je Beleg.
- **Tests:** `InvoiceEInvoiceTaxPolicyTests` (3), vorher rot (§ 19 ohne E-Rechnung), danach grün; `.undecided` bleibt für die Tests des Stands vom 29.11.2026.
- **Hinweis zur Frist:** Die Übergangsfrist für sonstige Rechnungen bei Regelbesteuerten endet am 31.12.2026 (bis 31.12.2027 bei Vorjahresumsatz bis 800.000 €); Kleinunternehmer sind dauerhaft von der Ausstellungspflicht befreit, müssen aber empfangen können.
