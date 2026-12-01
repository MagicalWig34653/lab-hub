# Übergabe WP-R4 – Sync-Vertrag und Erstübertragung

## WP-R4a – Sync-Vertrag

Stand 30.11.2026. Teil 1 beschreibt den Abgleich nach F-09 und F-10.

## Lieferumfang

- [Sync-Vertrag](../RECHNUNGS-SYNC.md) mit authentifiziertem Mandantenkontext, Versionierung, Belegen und Zählern, Anhangsdigests, Probelauf und Übernahme, Konflikten, Löschmarkern und sicherem Wechsel in den Hub-Modus.
- [Manifest-Schema](../../contracts/invoice-sync/v1/manifest.schema.json) und [synthetische Beispiele](../../contracts/invoice-sync/v1/examples/) für zwei Mandanten mit überlappender Quell-ID, Belegnummer und Serie.
- [Roadmap](../ROADMAP.md) mit Teilpaketen und Kriterien für Vertrag (R4a), Erstübertragung (R4b) und laufenden Abgleich (R4c).

## Testbelege

- Rot vor Umsetzung. `npm --prefix pwa test -- src/lib/api/invoice-sync-contract.test.ts` scheiterte mit Exit 1 am fehlenden Manifest-Schema. `swift test --filter InvoiceSyncContractTests` scheiterte am noch fehlenden Mandantenbeispiel.
- AK-R4a-1. Drei Vitest-Prüfungen bestehen. Sie validieren beide Beispiele, vergleichen Bytezahl und SHA-256 der Anhangsdatei und weisen falsche Version, Dezimalzahl als JSON-Zahl, unvollständigen finalen Beleg, ungültige Herkunft, ungültigen Hash und falschen Zählerzeitraum zurück.
- AK-R4a-2. Zwei Swift-Tests bestehen. Der Hub-Rechenkern trifft in Mandant A die gespeicherten Beträge samt Summen je Steuersatz. In Mandant B zeigt er die absichtliche Abweichung von einem Cent in Netto und Brutto. Die Testdaten behalten den historischen Betrag.
- Lokale Gesamtprüfung mit `scripts/ci.sh` gegen PostgreSQL 17.11, mit Typst, qpdf und den referenzierten Inter-Schriften. Swift meldete 599 bestanden, 14 übersprungen (vor allem OCR-Tests mit fehlenden Werkzeugen auf dem Mac und der optionale Suchlasttest), 0 Fehler. PWA meldete 131 bestandene Unit-Tests, Typen- und Vertragsprüfung bestanden. Backup/Restore und SBOM-Prüfung bestanden.
- PWA-Mock-E2E. `npm --prefix pwa run test:e2e:mock` meldete 82 bestanden und 4 übersprungen.

## Abhängigkeit vor dem App-Wechsel

AB1 liefert den widerrufbaren, modul- und mandantengebundenen Gerätezugang. Vor der Bestandsübernahme muss der App-Adapter die Annahmen im Vertrag mit synthetischen App-Beispielen bestätigen. Dazu zählen stabile IDs, Abbildung von Nummernkreisen und zusätzlichen Belegdaten sowie die Bestätigung des Schreibstopps für iCloud auf allen Geräten. R4b liefert die Erstübertragung im Hub, R4c folgt für den laufenden Abgleich. Layoutdaten kommen in R6e.

## WP-R4b – Erstübertragung im Hub

Stand 01.12.2026. Auf Basis von `invoice-sync/v1` und WP-AB1. Der [API-Ablauf](../RECHNUNGS-SYNC.md#3-probelauf-übernahme-und-beleg) enthält Pfade, Rollen, Größenlimits, Prüfsummen und Wiederaufnahme.

- **AK-R4b-1.** Der Probelauf prüft das Manifest und erstellt einen Bericht mit neuen, gleichen und blockierten Belegen, Summenabweichungen, fehlenden Originalen und Zählerplan. Manifest und Uploads liegen befristet in Staging-Tabellen. Der Probelauf schreibt keine fachlichen Belege, Zähler oder Dateireferenzen.
- **AK-R4b-2.** Der Hub übernimmt je Mandant in einer PostgreSQL-Transaktion. Quellidentität und Quellfingerabdruck verhindern Doppel und schützen inzwischen bearbeitete Hub-Entwürfe. Der Abschlussbeleg ist über Lauf- und Snapshot-ID wieder lesbar. Historische Nummern, Summen und Zeitstempel werden exakt gespeichert. Ein deklariertes Original-PDF ist am Beleg abrufbar. Beim Import wird kein Renderauftrag angelegt.
- **AK-R4b-3.** Der Zähler verwendet je Mandant, Serie und Zeitraum das Maximum aus dem Hub-Wert, dem deklarierten Zähler und den tatsächlich verwendeten historischen Zählerwerten. Übernahme und normale Finalisierung sind serialisiert. Rollen- und Mandantenprüfung gelten bei jedem Zugriff.
- **AK-R4b-4.** Die App-Seite steht noch aus. Der Adapter muss mit synthetischen App-Daten die Zuordnung, Wiederaufnahme nach einem Verbindungsabbruch und den Schreibstopp auf allen iCloud-Geräten belegen. Erst dann kann die App den Wechsel in den Hub-Modus freigeben. Danach folgt R4c für den laufenden Abgleich.

Die Erweiterungsmigration `invoice_035_sync_import` ist eine Modulmigration und lässt `schema_version` unverändert (Stand in `_fluent_migrations`, wie bei den übrigen Modulmigrationen). Sie lässt sich vor der ersten abgeschlossenen Übernahme zurückbauen. Danach schützt sie Herkunft, Abschlussbelege und Verweise auf Originaldateien vor dem Rückbau.

### Testbelege R4b

- Rot vor Umsetzung auf `9ee8077`. `swift test --filter InvoiceImportTests` gegen PostgreSQL führte beide Tests aus und meldete Exit 1 am fehlenden Probelauf (`404` statt `201`).
- Der gezielte API-Lauf nutzt zwei Anwendungen mit gemeinsamen PostgreSQL-Daten und echte AB1-Gerätetokens. Er prüft identische und konkurrierende Wiederholungen, PDF-Original und Prüfsumme, Summen- und Nummernkonflikte, den Rollback beim zweiten Beleg, Zähleranhebung und Serienzuordnung, den Wettlauf mit der Finalisierung sowie Rollen, Widerruf, Ablauf und Mandantentrennung.
- Lokal lief `scripts/ci.sh` mit PostgreSQL 17, Typst, qpdf und den referenzierten Inter-Schriften grün. Swift meldete 618 bestandene Tests und 14 übersprungene Tests. PWA meldete 131 bestandene Unit-Tests, Typen- und Vertragsprüfung bestanden. Backup/Restore und SBOM-Prüfung bestanden. Der PWA-Mocklauf meldete 84 bestanden und 4 übersprungen.

### Gegenlesen R4b

Gegenleser war Claude (Codex pausiert), PR #2. Gefunden und behoben:

- Die Mandantensperre beim Übernehmen und Finalisieren war `FOR UPDATE` und blockierte damit jedes Einfügen mit Fremdschlüssel auf `tenants` (Entwürfe, Zahlungen, Gerätetokens) für die Dauer der Übernahme. Jetzt `FOR NO KEY UPDATE`: gleiche Reihenfolge zwischen Übernahme und Finalisierung, Einfügungen laufen weiter.
- Eine historische Nummer, die das Serienformat für einen höheren Zähler als den deklarierten erzeugt (z. B. `RE-2026-0050` mit Zähler 42), hob den Zähler nicht an; spätere Finalisierungen wären an der eindeutigen Nummer gescheitert. Der Zählerplan nimmt jetzt auch den Zähler aus der Nummer (`InvoiceNumberFormat.counter(in:)`). Test `testAKR4b3_HistoricNumberAboveItsCounterRaisesTheFloor`, vorher rot (42 statt 50).
- Die Modulmigration änderte `schema_version` (17 → 18). Modulmigrationen lassen den Stand unverändert; korrigiert.

Offen: Abgelaufene Staging-Daten räumt der Aufräumlauf des Render-Workers ab. Läuft kein Render-Worker, bleiben sie bis zur nächsten Vorschau desselben Snapshots liegen (höchstens 128 MiB je Lauf).

## WP-R4c Teil 1 – Änderungs-Feed der Belege

Stand 01.12.2026, direkt auf `main`. Basis für den laufenden Abgleich nach R4b. Vertrag und Verhalten: [RECHNUNGS-SYNC.md](../RECHNUNGS-SYNC.md) Abschnitt 4.

- Migration `invoice_036_change_feed` (Modulmigration, `schema_version` unverändert, Expand-only, Revert vorhanden): Tabellen `invoice_changes` (je Objekt nur der neueste Eintrag) und `invoice_change_counters`, aufgeschobener Constraint-Trigger auf `invoice_documents`, Bestand wird beim Anlegen eingetragen.
- `GET sync/changes` (`InvoiceChangeFeed.swift`), `If-Match` und 412 für `PATCH` und `DELETE` eines Entwurfs (`InvoiceDocuments.lockDraft`). OpenAPI aktualisiert.
- **AK-R4c-1:** `InvoiceChangeFeedTests`: Wiederholung und Fortsetzung am selben Cursor (auch über die zweite Instanz), Neubeginn ohne Cursor, vier gleichzeitige Schreiber über zwei Instanzen bei fortlaufendem Leser ohne Lücke, Gerätetoken liest den Feed und ein widerrufenes Token ist sofort wirkungslos.
- **AK-R4c-2 (Belege):** veraltete Revision gibt 412 ohne Änderung, Löschmarker nur für gelöschte Entwürfe, finale Belege nicht löschbar und ohne Marker; Mandantentrennung (fremder Cursor 400), Rechte (ohne Leserecht 403), ungültiger Cursor und Limit.
- Tests: Rot in `8bd71e3` („Executed 4 tests, with 31 failures“), danach grün.

Offen für R4c: Feed für Kontakte, Zahlungen, Verknüpfungen; Ablauf alter Cursor und Aufräumen alter Löschmarker; AK-R4c-3 (offline vorgemerkte Entwürfe); App-Adapter. Das Log serialisiert Schreibvorgänge am Beleg je Mandant erst beim COMMIT (kurze Sperre); bei sehr vielen gleichzeitigen Schreibern je Mandant wäre das der Engpass.
