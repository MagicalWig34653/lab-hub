# Handoff WP-R2b – Auftrag ohne vorheriges Angebot (mit Schnitt F6a der PWA)

Stand 01.12.2026, direkt auf `main`. Karte E8C85C33 (Todolino). Keine Migration, kein Deploy.

## Umgesetzt
- Backend: `order_origin` (`direct`/`quote`) und `order_state` (`open`/`delivered`/`invoiced`) in `InvoiceDocuments.metaPairs`, abgeleitet per SQL aus den Verknüpfungen, nicht gespeichert, nicht im Inhaltshash. Vertrag: `contracts/openapi.yaml` (`InvoiceDocument`), Typen mit `npm run gen:api` erzeugt.
- Nummernserie, Finalisieren, Umwandeln (Lieferschein, Rechnung) und der Weg über das Angebot waren in R2/R3 vorhanden und sind jetzt für den direkten Auftrag getestet.
- PWA (kleiner Schnitt von F6, vorher gab es keine Rechnungs-UI): Modul `invoice` mit Belegliste, Schaltflächen „Neues Angebot“ und „Neuer Auftrag“, Formular (Kunde, Datum, Liefertermin, Positionen, Notiz), Detail mit Positionen, Summen, Finalisieren und Umwandeln in Lieferschein oder Rechnung. Mock-Backend `pwa/mock/invoice.ts`.

## Tests
- Zuerst rot: `0c0e5b0` (3 Tests, „Executed 3 tests, with 15 failures“), danach grün mit der Umsetzung (`InvoiceOrderTests`, 4 Tests).
- PWA: vitest `documents.test.ts`, Mock-E2E `e2e-mock/invoice-order.spec.ts` (Auftrag ohne Angebot bis Rechnung, Angebotsweg, hell/dunkel mit axe und Handybreite).

## Offen und Grenzen
- Das Formular braucht je Belegart einen vorhandenen Belegtyp samt Serie. Es gibt noch keine Oberfläche für Stammdaten und keine Vorbelegung für echte Mandanten; ohne Belegtyp zeigt das Formular einen Hinweis. Bis F6 bleibt das Anlegen der Belegtypen über die API.
- Die PWA-Tests sind nach der Oberfläche entstanden (keine rote Phase für die PWA); die rote Phase gilt für das Backend. Kein echter E2E gegen das Backend, nur Mock-E2E.
- Das Konzept für Fremdaufträge (`docs/KONZEPT-FREMDAUFTRAEGE.md`, Karte DCEDEA0D) wartet auf die Abnahme; gebaut wird davon nichts.
- Linux-Lauf der Backend-Tests über CI (lokal reicht der Docker-Speicher nicht).
