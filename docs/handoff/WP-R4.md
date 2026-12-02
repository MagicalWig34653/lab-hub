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

## WP-R4c Teil 2 – Feed für weitere Arten, Cursor-Ablauf, Offline-Entwürfe

Stand 01.12.2026, direkt auf `main`. Vertrag: [RECHNUNGS-SYNC.md](../RECHNUNGS-SYNC.md) Abschnitt 4.

- Migration `invoice_037_change_feed_kinds` (Modulmigration, Expand-only, Revert vorhanden): `kind` erweitert um `contact`, `payment`, `link`; Spalten `invoice_changes.tx` und `invoice_change_counters.purged_seq`; aufgeschobene Constraint-Trigger auf `contacts` und den Kontakt-Unterlisten, `invoice_payments`, `invoice_payment_allocations`, `invoice_document_links`; Bestand wird nachgetragen. Revisionen dieser Arten zählen die ändernden Transaktionen (`tx` verhindert Mehrfachzählung innerhalb einer Transaktion).
- `GET sync/changes` mit `kinds`, Cursor-Ablauf (`410 cursor_expired`) und `InvoiceChangeFeed.purgeDeleteMarkers` im Worker-Sweep (`INVOICE_CHANGE_RETENTION_DAYS`, Standard 90). OpenAPI aktualisiert.
- Migration `invoice_038_client_ref`: `client_ref` am Beleg (je Mandant eindeutig), Anlegen mit vorhandener `client_ref` liefert den vorhandenen Beleg (`ON CONFLICT DO NOTHING`, gleichzeitig sicher).
- **AK-R4c-1 (Kontakte, Zahlungen, Verknüpfungen):** `InvoiceChangeFeedKindsTests`: Kontakt anlegen, ändern (auch Unterlisten), löschen (Marker); Zahlung mit Zuordnung; Verknüpfung samt Löschmarker; `kinds`-Prüfung; gemischte gleichzeitige Schreiber über zwei Instanzen ohne Lücke; Migration-Backfill und Revert.
- **Cursor-Ablauf und Aufräumen:** `testAKR4c4_*`: junge Marker bleiben, alte werden entfernt, älterer Cursor `410`, Neubeginn und Cursor am Kopf gültig, Worker-Sweep, Mandanten getrennt.
- **AK-R4c-3:** `InvoiceOfflineDraftTests`: genau ein Beleg je `client_ref` bei Wiederholung (neuer Schlüssel, andere Instanz, gleichzeitig, nach Finalisieren), Nummer erst beim Finalisieren durch den Hub in Finalisierungsreihenfolge, `client_ref` im Feed, Eindeutigkeit je Mandant, Migration.
- Tests: Rot in `2241c07` (Feed-Arten und Aufräumen: 7 Tests, 34 Fehler), Grün in `d56ca3d`; Rot für AK-R4c-3 siehe Commitverlauf.

Offen: App-Adapter und Umschaltprobe (R4b AK-R4b-4); die beiden weiteren Punkte (Zahlungsrecht je Art, Kern-Links) sind mit WP-R4c-Rest erledigt (nächster Abschnitt). Das Log serialisiert Schreibvorgänge je Mandant erst beim COMMIT (kurze Sperre); bei sehr vielen gleichzeitigen Schreibern je Mandant wäre das der Engpass.

## WP-R4c-Rest – Recht je Art, Kern-Links, Entwurf der Umschaltprobe

Stand 02.12.2026, direkt auf `main`. Vertrag: [RECHNUNGS-SYNC.md](../RECHNUNGS-SYNC.md) Abschnitt 4.

- **Recht je Art (AK-R4cRest-1):** `GET sync/changes` verlangt weiter `invoice.document.read` als Einstieg und prüft zusätzlich je Art: `document` und `link` `invoice.document.read`, `payment` `invoice.payment.read`, `contact` `contact.contact.read`, `core_link` `contact.link.read` (`InvoiceChangeFeed.readableKinds`). Ohne `kinds` liefert der Feed die lesbaren Arten; eine ausdrücklich verlangte nicht lesbare Art ergibt `403 forbidden` ohne Daten, ungültige Arten `400 invalid_kinds` (zuerst). Gerätetoken erben das Recht der Rolle. Testnaht: `InvoiceModule.roleOverrides` (intern, produktiv leer), damit der Test dem Mitglied `invoice.payment.read` abnehmen kann; die Standardrollen sind unverändert.
- **Kern-Links im Feed (AK-R4cRest-2):** neue Art `core_link` für die Tabelle `links`. Migration `invoice_039_change_feed_core_links` (Modulmigration, `schema_version` unverändert, Expand-only, Revert vorhanden): Constraint-Trigger auf `links`, Bestand wird nachgetragen (entfernte Verknüpfungen als Löschmarker). Entfernen (`removed_at`) ist ein Löschmarker, Rückgängig wieder `upsert`. Verknüpfungen zu Modulen, deren Seiten die Rolle nicht sehen darf (`linkVisibility`), fehlen samt Löschmarker (`LinkService.hiddenTypePatterns`, gleiche Regel wie die generische Verknüpfungsliste). Keine Nutzer-IDs im Feed.
- **Entwurf Umschaltprobe (Vorschlag):** [UMSCHALTPROBE-ENTWURF.md](../UMSCHALTPROBE-ENTWURF.md). Nur Dokument; App-Repo und Hub-Code dazu unverändert. Vier offene Entscheidungen U-1 bis U-4 stehen darin.
- Tests: `InvoiceChangeFeedRightsTests` (2) und `InvoiceChangeFeedCoreLinksTests` (5), vorher rot in `25ac195` (7 Tests, 36 Fehler: `core_link` als `invalid_kinds`, Zahlungsart ohne Recht sichtbar), danach grün; Migration in die Namens-, Aufräum- und Revert-Listen eingetragen.

## WP-R4 – Gerätebestätigung der Umschaltprobe

Stand 02.12.2026, direkt auf `main`. Entscheidungen U-1 bis U-4 (Lino, 02.12.2026: alle vier Empfehlungen): [UMSCHALTPROBE-ENTWURF.md](../UMSCHALTPROBE-ENTWURF.md) Abschnitt 8.

- **Route:** `PUT /api/v1/tenants/{tenant}/invoice/sync/runs/{id}/devices/{device_ref}` (Berechtigung `invoice.sync.import`, Gerätetoken, Rolle Owner oder Buchhaltung, `Access.recheck`). Body mit genau fünf Feldern: `device_name` (1 bis 100 Zeichen), `icloud_synced_at`, `last_local_write_at` (UTC-Zeitstempel), `write_stop` (bool), `store_digest` (64 Hex, klein). Antwort 204; Wiederholung mit derselben `device_ref` ersetzt den Stand. `409 sync_committed`, `410 sync_expired`, `404` (fremder oder unbekannter Lauf, ungültige Gerätekennung), `422` (Eingabe, mehr als 20 Geräte je Lauf). Code: `Import/InvoiceSyncDevices.swift`.
- **Speicher:** Tabelle `invoice_sync_devices` (Migration `invoice_040_sync_devices`, Modulmigration, `schema_version` unverändert, Expand-only, Revert vorhanden), Fremdschlüssel auf `invoice_sync_runs (tenant_id, id)` mit `ON DELETE CASCADE`. Nur Bezeichnung, Zeiten, Flag, Prüfsumme. Entfernt beim Commit, beim Aufräumen abgelaufener Läufe (`sweepExpired`) und beim erneuten Einreichen eines abgelaufenen Laufs (U-4: verfällt mit dem Lauf).
- **Bericht:** `devices[]`, `devices_confirmed`; Meldungen `device_unconfirmed` (Warnung, mit `INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION=true` blockierend), `device_write_stop_missing`, `device_store_differs` (immer blockierend). Der erwartete Digest wird aus dem Manifest berechnet (SHA-256 über die sortierten Zeilen `origin_ref:updated_at`). Gespeicherte Berichte von vor der Migration bleiben lesbar (neue Felder optional beim Lesen, der Hash ändert sich beim nächsten `check`). Der Abschlussbeleg trägt `devices_confirmed`.
- **Betreibereinstellung:** `INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION` (`1`/`true`, Standard aus), in `.env.example` dokumentiert; Testnaht: `InvoiceModule(environment:)`.
- **Offen:** Manifest v1.1 (U-3) erst nach Prüfung der App-Beispiele im App-Repo; App-Zustandsmodell und Adapter (anderes Repo).
- Tests: `InvoiceSyncDeviceTests` (9) und `InvoiceSyncDeviceRequiredTests` (2), vorher rot in `f40f833` (Route 404, Meldungen fehlen), danach grün; Migration in Namens-, Aufräum- und Revert-Listen eingetragen.
