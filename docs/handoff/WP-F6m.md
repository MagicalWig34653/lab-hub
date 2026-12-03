# WP-F6m Stammdaten-UI für Belegtypen und Nummernserien (03.12.2026)

Todolino-Karte 3E3CDA78. Kein Deploy. Nutzt die Routen aus WP-R1; die Abnahme-Nachbesserung ergänzt am Backend nur das Lesefeld `numbers_issued` der Nummernserie.

## Stand

- **Seite `/invoice/masters`** („Belegtypen und Nummernserien“, Navigationspunkt „Belegtypen und Serien“, Recht `invoice.master.read`; Ändern mit `invoice.master.manage`):
  - Belegtypen: anlegen, umbenennen, Serie wechseln, aktiv/inaktiv, löschen. Die Belegart ist nach dem Anlegen fest. Ein Typ ohne Serie zeigt den Hinweis „keine Nummernserie“ sichtbar in der Zeile.
  - Nummernserien: Name, Muster mit Prüfung im Browser (gleiche Grammatik wie `InvoiceNumberFormat` im Backend, unbekannter Platzhalter wird genannt), erste Nummer, Beispielnummer und Zählweise („jedes Jahr neu“, „jeden Monat neu“, „läuft immer weiter“) live. Eine Serie mit vergebenen Nummern (`numbers_issued`: ein Beleg trägt eine Nummer der Serie) zeigt „Nummern vergeben“. Ist nur die erste Nummer über 1 gesetzt (oder per Import), steht „Erste Nummer festgelegt“. In beiden Fällen (`in_use`) sind Muster und Löschen gesperrt, der Sperrtext nennt den jeweiligen Grund.
  - Die Belegtypen-Tabelle nennt je Typ Serie und nächste Nummer; die Belegart steht nur, wenn sie vom Namen abweicht. Die Serienliste ist danach eingeklappt („Nummernserien (n)“). Ohne Belegtypen steht nur der Einrichtungskasten (Standardsatz oder „Selbst einrichten“).
  - Im Belegtyp-Formular führt „Neue Nummernserie anlegen“ zur Serie; nach dem Speichern kommt das Formular mit der neuen Serie zurück.
  - „Gespeichert.“ und „Zu den Belegen“ stehen unten fest im Bild, auch nach dem Speichern weit unten auf dem Handy.
  - Seitenleiste und Pfad: Gruppe „Rechnungen“.
  - Technische Codes werden aus dem Namen abgeleitet (`codeFromName`), der Nutzer sieht sie nicht.
  - Frischer Mandant: Leerzustand mit „Standardsatz anlegen“, also fünf Belegtypen (Angebot, Auftrag, Lieferschein, Rechnung, Gutschrift) mit je eigener Jahresserie `XX-{YYYY}-{N:4}`. Der Plan wird aus dem Serverstand berechnet; ein abgebrochener Lauf legt nichts doppelt an. Fehlen nur einzelne Belegarten, heißt der Knopf „Fehlende Belegtypen anlegen“.
  - Ohne Änderungsrecht erscheint die Seite schreibgeschützt (mit Hinweis), ohne Leserecht erscheint ein Hinweis statt der Seite.
- **Übersicht** `/invoice`: Fehlen Typen für Angebot oder Auftrag, führt der Hinweis „Noch nicht eingerichtet“ zur Seite.
- **Formular**: Ohne Typ erscheint ein Hinweis mit Knopf zur Einrichtung statt einer Sackgasse. Ohne Kunden erscheint „Noch keine Kunden“ mit dem Hinweis, dass die Seite dafür folgt. Scheitert das Abschließen an fehlenden Absenderdaten (422 `settings`), sagt der Beleg genau das. Bei mehreren aktiven Typen einer Belegart erscheint die Auswahl „Belegtyp“.
- **Mock-Backend**: Serien mit den Regeln des Backends (Zähler je Zeitraum, `in_use`, 409/422-Codes). `/api/__mock/invoice/fresh` liefert einen Mandanten ohne Stammdaten.
- **Bilder**: `docs/screenshots/invoice-masters/`, Inventar mit „Hier prüfen“ je Bild in `docs/screenshots/invoice-masters/INVENTAR.md`. `echt-*` stammen vom echten Image (Docker-Workflow, Artefakt `invoice-masters-screenshots`), die übrigen vom Mock. Hell und dunkel, 1280 und 390 px, nur erfundene Daten.

## Tests (erst rot, dann grün)

| Was | Roter Stand | Umsetzung |
| --- | --- | --- |
| `masters.test.ts` (Vitest), `e2e-mock/invoice-masters.spec.ts` AK-F6m-1…5 (6 Tests rot), `e2e/invoice-masters.spec.ts` AK-F6m-6 | `c663f52` | Folge-Commit |
| Abnahme-Nachbesserung: Backend `numbers_issued` (InvoiceMasterTests, InvoiceDocumentTests), Mock-E2E AK-F6m-1…11 (Zustände Laden/Fehler/ohne Leserecht, ein Leerhinweis, Status im Bild, Typ→Serie, Wording, Kunden/Absender), echter E2E im Docker-Workflow | `b748131` (10 von 11 Mock-E2E rot) | Folge-Commit |

AK-F6m-2 wurde nach dem roten Stand angepasst: Eine Serie mit erster Nummer 5 ist sofort „in Verwendung“ (Backend-Regel), das Löschen wird deshalb an einer zweiten Serie geprüft.

### Letzter lokaler Lauf (03.12.2026)

- `npm run check` (0 Fehler), Vitest 153/153.
- Mock-E2E gesamt: 95 bestanden, 4 übersprungen, 3 rot. Davon liefen `dms-admin` AK-F5-2 (Zeitlimit eines regulären Ausdrucks) und `dms` WP-F4b Quarantäne einzeln grün; beide sind lastabhängig. `redesign-review` „Handy-Kopfzeile“ scheitert lokal auch auf `main` (Seitenleisten-Link nach Navigation verborgen), ist also nicht von diesem Paket verursacht und in CI grün. Invoice-Specs 10/10.
- Echtes Backend (frische Datenbank, Debug-Build): `npm run test:e2e:invoice` 1/1 grün.

## Offen

- Es gibt noch keine PWA-Seiten für Kunden und für die Absenderdaten (`invoice/settings`). Die Oberfläche sagt das jetzt an beiden Stellen; die Seiten selbst sind eine eigene Folgekarte (Brain-Entscheidung zur Abnahme). Der E2E setzt beides per API.
- `redesign-review.spec.ts` „Handy-Kopfzeile“ lokal rot auf `main`: eigene Karte prüfen.
