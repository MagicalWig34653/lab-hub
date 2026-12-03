# WP-F6m Stammdaten-UI für Belegtypen und Nummernserien (03.12.2026)

Todolino-Karte 3E3CDA78. Kein Deploy, keine Backend-Änderung (nutzt die Routen aus WP-R1).

## Stand

- **Seite `/invoice/masters`** („Belegtypen und Nummernserien“, Navigationspunkt „Belegtypen und Serien“, Recht `invoice.master.read`; Ändern mit `invoice.master.manage`):
  - Belegtypen: anlegen, umbenennen, Serie wechseln, aktiv/inaktiv, löschen. Die Belegart ist nach dem Anlegen fest. Ein Typ ohne Serie zeigt den Hinweis „keine Nummernserie“ sichtbar in der Zeile.
  - Nummernserien: Name, Muster mit Prüfung im Browser (gleiche Grammatik wie `InvoiceNumberFormat` im Backend, unbekannter Platzhalter wird genannt), erste Nummer, Beispielnummer und Zählweise („jedes Jahr neu“, „jeden Monat neu“, „läuft immer weiter“) live. Eine Serie mit vergebenen Nummern zeigt „Nummern vergeben“; dann sind Muster und Löschen gesperrt. Die Sperre gilt auch schon ab einer ersten Nummer über 1, wie im Backend.
  - Technische Codes werden aus dem Namen abgeleitet (`codeFromName`), der Nutzer sieht sie nicht.
  - Frischer Mandant: Leerzustand mit „Standardsatz anlegen“, also fünf Belegtypen (Angebot, Auftrag, Lieferschein, Rechnung, Gutschrift) mit je eigener Jahresserie `XX-{YYYY}-{N:4}`. Der Plan wird aus dem Serverstand berechnet; ein abgebrochener Lauf legt nichts doppelt an. Fehlen nur einzelne Belegarten, heißt der Knopf „Fehlende Belegtypen anlegen“.
  - Ohne Änderungsrecht erscheint die Seite schreibgeschützt (mit Hinweis), ohne Leserecht erscheint ein Hinweis statt der Seite.
- **Übersicht** `/invoice`: Fehlen Typen für Angebot oder Auftrag, führt der Hinweis „Noch nicht eingerichtet“ zur Seite.
- **Formular**: Ohne Typ erscheint ein Hinweis mit Knopf zur Einrichtung statt einer Sackgasse. Bei mehreren aktiven Typen einer Belegart erscheint die Auswahl „Belegtyp“.
- **Mock-Backend**: Serien mit den Regeln des Backends (Zähler je Zeitraum, `in_use`, 409/422-Codes). `/api/__mock/invoice/fresh` liefert einen Mandanten ohne Stammdaten.
- **Bilder**: `docs/screenshots/invoice-masters/`. `echt-*` stammen vom echten Backend (Desktop 1280 px, Handy 390 px), `stammdaten-serie-neu-*` vom Mock. Alle zeigen hell und dunkel und nur erfundene Daten.

## Tests (erst rot, dann grün)

| Was | Roter Stand | Umsetzung |
| --- | --- | --- |
| `masters.test.ts` (Vitest), `e2e-mock/invoice-masters.spec.ts` AK-F6m-1…5 (6 Tests rot), `e2e/invoice-masters.spec.ts` AK-F6m-6 | `c663f52` | Folge-Commit |

AK-F6m-2 wurde nach dem roten Stand angepasst: Eine Serie mit erster Nummer 5 ist sofort „in Verwendung“ (Backend-Regel), das Löschen wird deshalb an einer zweiten Serie geprüft.

### Letzter lokaler Lauf (03.12.2026)

- `npm run check` (0 Fehler), Vitest 153/153.
- Mock-E2E gesamt: 95 bestanden, 4 übersprungen, 3 rot. Davon liefen `dms-admin` AK-F5-2 (Zeitlimit eines regulären Ausdrucks) und `dms` WP-F4b Quarantäne einzeln grün; beide sind lastabhängig. `redesign-review` „Handy-Kopfzeile“ scheitert lokal auch auf `main` (Seitenleisten-Link nach Navigation verborgen), ist also nicht von diesem Paket verursacht und in CI grün. Invoice-Specs 10/10.
- Echtes Backend (frische Datenbank, Debug-Build): `npm run test:e2e:invoice` 1/1 grün.

## Offen

- Es gibt noch keine PWA-Seite für die Absenderdaten (`invoice/settings`), die das Finalisieren voraussetzt. Der E2E setzt sie per API.
- `redesign-review.spec.ts` „Handy-Kopfzeile“ lokal rot auf `main`: eigene Karte prüfen.
