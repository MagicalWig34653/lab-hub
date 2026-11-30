# Übergabe WP-R4a – Sync-Vertrag

Stand 30.11.2026. Teil 1 beschreibt den Abgleich nach F-09 und F-10. Die Karte WP-R4 bleibt für die Implementierung der Übernahme und des laufenden Abgleichs offen.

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

## Nächster Schritt

AB1 liefert den widerrufbaren, modul- und mandantengebundenen Gerätezugang. Vor der Bestandsübernahme muss der App-Adapter die Annahmen im Vertrag mit synthetischen App-Beispielen bestätigen. Dazu zählen stabile IDs, Abbildung von Nummernkreisen und zusätzlichen Belegdaten sowie die Bestätigung des Schreibstopps für iCloud auf allen Geräten. R4b implementiert danach Probelauf und Erstübertragung, R4c den laufenden Abgleich. Unveränderte Original-PDFs werden in R4b per E2E belegt. Layoutdaten kommen in R6e.
