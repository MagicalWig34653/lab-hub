# Handoff WP-F6b – Belegeditor mit Live-Summen und PDF

Stand 05.12.2026, Branch `k8/rechnungs-ui`, PR #30. Karte E53B54DD. Keine Migration, kein Deploy.

## Umgesetzt
- Backend: `POST /invoice/documents/{id}/calculate` (`invoice.document.update`): Netto, USt je Satz, Brutto, Rabatt eines Entwurfs mit den übergebenen Positionen; Preisart, Rundung, Belegrabatt und Zusatzkosten aus dem Entwurf. Rechnet über dieselbe Funktion wie Speichern und Finalisieren, schreibt nichts.
- PWA: „Entwurf bearbeiten“ im Detail öffnet `/invoice/{id}/edit` (Kunde, Datum, Liefertermin, Positionen, Notiz) mit Summenvorschau; Speichern mit `If-Match`.
- PWA: Detail zeigt Summen je Steuersatz und Beträge in deutscher Schreibweise; finale Belege haben den Block „PDF“ (wartet auf den Render-Auftrag, ansehen, herunterladen, bei Fehlschlag neu erzeugen).

## Tests
- `InvoiceCalculateTests` (AK-F6b-1/-2).
- E2E gegen echtes Backend und Render-Worker: `pwa/e2e/invoice-editor.spec.ts`, Aufruf `scripts/e2e-invoice-stack.sh <image> <bilder> <worker-image>` (Docker-Workflow, amd64; Bilder im Artefakt `invoice-masters-screenshots`).
- vitest `documents.test.ts` (Entwurf im Formular, erhaltene Felder, unvollständige Zeile).

## Grenze dieses Schnitts (offen für spätere Schnitte von F6)
- Zahlungen, E-Rechnung (Download, Prüfhinweise), Berichte (EÜR, USt).
- Kontakte und Artikel in der PWA; Absenderdaten.
- Editor ändert nicht: Preisart, Belegrabatt, Zusatzkosten, Positionsrabatt, Einheit, Kopf- und Fußtext, Belegtyp; neue Textzeilen lassen sich nicht anlegen. Vorhandene Werte bleiben erhalten und sind in den Summen eingerechnet.
- Das Anlage-Formular (`/invoice/new`) hat keine Summenvorschau; sie gibt es ab dem gespeicherten Entwurf.
- Layoutvorschau eines Entwurfs als PDF (`POST documents/{id}/preview`) hat noch keine Oberfläche (F7).

## Nachforderung aus der Abnahme (05.12.2026, PR #31)

- Speicherkonflikt: Meldung mit nächstem Schritt, Eingaben bleiben im Formular; „Gespeicherten Stand ansehen“ (neuer Tab) und „Gespeicherten Stand laden“. Kein Überschreiben.
- Ladefehler und Vorschaufehler mit „Erneut versuchen“; Rückfrage vor dem Verwerfen ungespeicherter Eingaben; Summenleiste auf dem Handy.
- PDF ohne Recht zum Erzeugen: Erklärung und „Erneut prüfen“. Direktaufruf des Editors ohne Recht zeigt nur den Hinweis (war schon so, jetzt getestet).
- Tests und Zustandsbilder: `pwa/e2e-mock/invoice-states.spec.ts` (Mock-Backend; CI-Artefakt `invoice-state-screenshots`).

## Abnahme Runde 2 (05.12.2026)

- Speicherkonflikt: Übernahme der eigenen Änderungen auf den neuen Stand (`mergeForm` in `documents.ts`), kein toter Speichern-Knopf; siehe `docs/entscheidungen.md`.
- Editor ohne Bearbeitungsrecht: Überschrift, richtiger Grund, wer darf, Rückwege.
- Nits: Prüfmeldung wird fokussiert, „Weiter bearbeiten“ im Verwerfen-Dialog, „Änderungen gespeichert.“, Kunde im Editortitel, kein Umbruch in den Zahlenspalten, deutsches Datum im Stack-E2E.
