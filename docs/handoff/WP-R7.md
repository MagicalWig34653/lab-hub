# Handoff WP-R7 – Ausgaben, EÜR- und USt-Bericht (Teil 1: Backend)

Stand 04.12.2026, Zweig `t3/wp-r7-ausgaben-backend` ab `3014b33`. Abhängigkeit R3 ist erfüllt. Karte 3D863791 (Todolino).

## Umgesetzt
- Die Migration `invoice_042_expenses` (`Reports/InvoiceExpenseMigration.swift`, Expand-only, mit Revert) legt die Tabelle `invoice_expenses` an. Die Datenbank prüft: Brutto > 0, Steuer zwischen 0 und Brutto, bei 0 % keine Steuer, Kategorie aus fester Liste.
- `Reports/InvoiceExpenses.swift`: Ausgaben CRUD (Idempotency-Key, Audit-Ereignisse, Revision). Netto und die fehlende Steuer berechnet der Server.
- `Reports/InvoiceReportCalculator.swift`: Rechenkern ohne Datenbank. Er enthält Zeiträume, Steuerableitung, EÜR, USt Soll/Ist und Herkunftsposten.
- `Reports/InvoiceReportRoutes.swift`: `reports/euer` und `reports/vat`. Sie laden Zuordnungen, finale Belege und Ausgaben des Zeitraums und rechnen dann mit dem Kern.
- Berechtigungen `invoice.expense.read|write` und `invoice.report.read`; 7 Routen; Vertrag und `pwa/src/lib/api/types.ts` sind aktualisiert.
- Details, Routen und Annahmen stehen in `MODUL-RECHNUNG.md` Abschnitt 20.

## Tests
Zuerst rot (Commit `e381ee4`):
- `InvoiceReportCalculatorTests`: 4 Tests, 23 Fehler.
- `InvoiceReportTests` gegen Postgres: 404 auf `expenses`.

Danach grün:
- `InvoiceReportCalculatorTests`:
  - AK-R7-1 Zeiträume und Grenzen (Quartal, Monat, Schaltjahr, ungültige Eingaben)
  - AK-R7-2 Steuerableitung
  - AK-R7-3/4 alle Berichtsvektoren aus `backend/Tests/Fixtures/report-vectors/reports.json`: Regelbesteuerung, Jahresgrenze, § 19, Teilzahlung mit 19 %/7 %/0 %, Gutschrift, Soll im Quartal, Ist im Monat
  - Beleg mit Brutto 0
- `InvoiceReportTests` (HTTP gegen Postgres):
  - AK-R7-5 CRUD, Prüfungen, Mandantentrennung, Rechte
  - AK-R7-6 EÜR
  - AK-R7-7 USt mit Steuerzeitraum § 19 und Leistungsdatum
  - AK-R7-8 zwei Instanzen
  - AK-R7-9 Migration Revert/Reapply
- Angepasst: Revert-Listen in AK-R1-12 und AK-R2-14, Tabellenliste der Testdatenbank, Migrationsnamen, ObjectStore-Migrationsliste.

## Annahmen (zur Bestätigung durch den Nutzer)
Siehe `MODUL-RECHNUNG.md` Abschnitt 20, Punkte 1 bis 7. Die Fragen stehen auf der Karte und in `OFFENE-FRAGEN.md` (Abschnitt „Entschieden“):
- F-41 (Frage F7C1124F), entschieden 06.12.2026: Soll/Ist je Mandant in den Einstellungen, Standard Soll
- F-42 (Frage EED5FDF2), entschieden 06.12.2026: Feld „Zuordnung zum Jahr“ an der Ausgabe, von Hand, mit Hinweis im Bericht
- F-43: Referenzwerte, Frage C7DFDFC5, entschieden 04.12.2026: synthetische Vektoren, Nachrechnung durch den Nutzer

## Nachforderung der Abnahme (04.12.2026)
- Skonto im Soll: Korrektur im Zeitraum der Zahlung (§ 17 UStG), Vektoren für Soll (Folgequartal, Jahr), Ist und EÜR.
- „Nicht enthalten“ in `notes` und in den Annahmen: Rückzahlungen, Erstattungen des Finanzamts, § 13b bei Eingangsleistungen, AfA/GWG (F-44, Frage F99686F6).
- Ausgabeposten mit Lieferant, Belegnummer und Revision; Audit mit Beträgen vorher/nachher.
- Leerer Zeitraum getestet; Kommentare verweisen auf Abschnitt 20.
- Kriterium 2 der Karte (Abgleich mit dem Referenzwerkzeug): vom Nutzer am 04.12.2026 als erfüllt bewertet (Frage 42826A2B).

## Offen
- Oberfläche (F6), Export CSV/PDF, Steuerberater-Export.
- Nicht abgebildete Steuerfälle (Rückzahlungen, Erstattungen, § 13b, AfA/GWG): eigenes WP-R7b vor den Berichten in F6 (F-44).
- Ausgaben ohne Belegdatei. Die Verknüpfung mit dem DMS kommt später.
- Listen ohne Cursor (höchstens 1000).
- Fremdwährung: Es zählt nur die Währung der Einstellungen. Andere Währungen fehlen im Bericht (`notes` weist darauf hin), eine Umrechnung gibt es nicht.

## Abgleich mit dem Referenzwerkzeug (04.12.2026)
- Die Eingaben der 10 Vektoren liefen durch den Berichtscode des Referenzwerkzeugs des Nutzers (nur synthetische Daten, Werkzeug unverändert). Das Ergebnis steht im Nachweis-PDF Runde 4 an der Karte.
- 7 Fälle sind vergleichbar, 6 davon stimmen in allen Kennzahlen auf den Cent (Skonto, Teilzahlung 19 %/7 %, § 19, Jahresgrenze).
- Abweichung `vat-cash-month`: Die Vorsteuer einer im März erhaltenen und im April bezahlten Rechnung zählt im Hub im März (Rechnungsdatum, Abschnitt 20 Punkt 4), im Referenzwerkzeug im April (Zahldatum).
- Nicht vergleichbar sind die 3 Soll-Fälle, weil das Referenzwerkzeug nur Ist rechnet.
- Bewertung des Nutzers (04.12.2026, Frage 42826A2B): Kriterium 2 erfüllt; der Hub bleibt bei Vorsteuer nach Rechnungsdatum (§ 15 UStG, auch bei Ist-Versteuerung). Die Zahldatum-Logik prüft der Nutzer gesondert im Referenzwerkzeug.

## Rechenweg je Kennzahl (07.12.2026)
- `calculation` in `reports/euer` und `reports/vat`, `category` an den Ausgabeposten (`MODUL-RECHNUNG.md` Abschnitt 20). Der Rechenkern rechnet die Zahlen nur noch über diese Schritte.
- Test zuerst rot: `testAKR7_16_EveryFigureHasACalculationPathOverHttp` (HTTP gegen Postgres, erfundener Referenzfall von Hand gerechnet), 57 Fehler ohne `calculation`; danach alle 26 Berichtstests grün.
- Der Rest steht unten als Karte „WP-R7 Rest“.
- Gemergt als PR #47 (`772ddb6`) auf `main`; PR-Prüfungen (Backend Postgres 17, PWA/Vertrag, beide Images) grün. Der erste `main`-Lauf zu diesem Merge blieb bei GitHub ohne Jobs in der Warteschlange.

## Karte „WP-R7 Rest“
Umsetzen (entschieden von Lino am 06.12.2026, nicht erneut fragen):
- F-41: Soll- oder Ist-Versteuerung je Mandant in den Einstellungen, Standard Soll. Bis dahin gilt der Parameter `basis` mit Standard Soll.
- F-42: optionales Feld „Zuordnung zum Jahr“ an der Ausgabe, von Hand gesetzt, mit Hinweis im Bericht; nichts automatisch.

Vor dem Abschluss (Lino, Kommentar 2096E71C):
- Beide Punkte (Soll/Ist, 10-Tage-Regel) von Opus rechtlich prüfen lassen und das Ergebnis auf die Karte schreiben. Was je Unternehmen verschieden ist, soll einstellbar sein; Rechtliches mit Opus klären oder offen lassen.

Außerdem:
- Export CSV/PDF samt Steuerberater-Export
- Verknüpfung Ausgabe ↔ DMS-Beleg
- Cursor für die Listen
- Oberfläche in F6

## Rechtsprüfung 08.12.2026 (Karte WP-R7b Opus-Prüfung)
- Bericht: `docs/RECHTSPRUEFUNG-R7B.md` (je Annahme bestätigt/abweichend/offen mit Fundstelle und Code-Stelle).
- Behoben: Anzahlungen bei Soll (§ 13 Abs. 1 Nr. 1 Buchst. a Satz 4 UStG) und GWG-Grenze vor 2018 (410 EUR).
- Nachforderungen N1–N4 (GWG-Obergrenze je Mandant, Sammelposten je Wirtschaftsjahr, Grenzen für „Zuordnung zum Jahr“, Soll/Ist mit Gültigkeit) gehören zur Karte „WP-R7 Rest“.
