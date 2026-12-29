# WP-F6 – Warnung vor einem PDF ohne E-Rechnung

Karte EE2A0E7B. Im vorhandenen Abschließen-Dialog steht, wenn aus der Rechnung nur ein PDF entsteht, und warum. Bei fehlender USt-IdNr. führt die Rückfrage direkt in die Absenderdaten. Mit der gespeicherten Nummer kann die Person das Abschließen erneut auslösen. Über MCP liefert dieselbe Transaktion dieselben Feldgründe, bevor die Rechnung eine Nummer bekommt.

| Prüfung | Beleg |
| --- | --- |
| Ohne USt-IdNr. und ohne Bestellnummer warnen, abbrechen, korrigieren oder bewusst abschließen | `pwa/e2e-mock/invoice-customers.spec.ts`, Regression EE2A0E7B. Vor der Umsetzung rot auf VPS7 bei `db5d5be`. |
| Nummer und Render-Auftrag bleiben beim Abbruch frei. Die vollständige Rechnung braucht keine Bestellnummer für das eingebettete Profil. | `InvoiceEInvoiceStoreTests.testEE2A0E7B_ConfirmationRollsBackAndUsesEmbeddedProfile` mit zwei Anwendungsinstanzen. |
| MCP nennt den Feldgrund und schließt erst nach Bestätigung ab. | `InvoiceWriteTests.testWholeWayThroughMCP`. |
| Echter Durchlauf mit Weboberfläche, Backend und Worker. Nach dem Speichern der USt-IdNr. ist die E-Rechnung im PDF enthalten. | `pwa/e2e/invoice-customers.spec.ts` in `scripts/e2e-invoice-stack.sh`. Bilder der Warnung für Handy und Rechner, hell und dunkel, in `review-pictures-einvoice-warning` des PR-Laufs. |
