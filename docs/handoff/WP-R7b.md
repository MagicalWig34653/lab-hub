# Handoff WP-R7b – Nicht abgebildete Steuerfälle

Stand 04.12.2026, Zweig `t3/wp-r7b-steuerfaelle` ab `cb6d229`, Pull Request #25. Abhängigkeit R7 ist erfüllt. Karte 5C6B9D47 (Todolino). Reihenfolge nach Nutzerentscheidung F-44: (1) Rückzahlungen und Erstattungen, (2) § 13b UStG an der Ausgabe, (3) AfA/GWG. Details in `MODUL-RECHNUNG.md` Abschnitt 21. Entscheidungen stehen in `entscheidungen.md` (drei Zeilen WP-R7b).

## Umgesetzt
| Schritt | Rot (nur Tests und Stubs) | Umsetzung | Migration |
| --- | --- | --- | --- |
| (1) Rückzahlung an Kunden (`direction = out`, nur auf finale Gutschriften), Erstattung des Finanzamts (`kind = tax_refund`) | `1152506` | `12fcfcf`, `e18ca48`, `7850437` | `invoice_043_payment_direction` |
| (2) § 13b UStG (`reverse_charge` an der Ausgabe) | `f75540d` | `95764a1` | `invoice_044_expense_reverse_charge` |
| (3) Anlagegut (`useful_life_years`): GWG bis 800 EUR netto, sonst lineare AfA monatsgenau | `9f4b17d` | `10894fb` | `invoice_045_expense_useful_life` |

- Alle drei Migrationen sind Expand-only: Spalten mit Standardwert bzw. nullbar, Checks, Revert. (1) ersetzt den Zuordnungs-Trigger. Der Revert stellt die Fassung aus R3 wieder her (`CreateInvoicePayments.allocationsGuard`).
- Vertrag (`contracts/openapi.yaml`) und `pwa/src/lib/api/types.ts` sind aktualisiert (`npm run check` ohne Fehler). Eine Rechnungs-UI gibt es noch nicht (F6).
- EÜR: neue Zeilen `income.tax_refunds` und `expenses.depreciation`. USt: neue Zeile `reverse_charge` (`net`, `tax`). Herkunftsposten mit den Töpfen `refund`, `tax_refund`, `reverse_charge`, `depreciation`.
- „Nicht enthalten“ nennt nur noch Sammelposten, degressive und Sonder-AfA sowie den Restbuchwert beim Abgang.

## Tests
Synthetische Vektoren in `backend/Tests/Fixtures/report-vectors/reports.json`: 19 Berichts- und 10 Ausgabenvektoren, Rechenweg je Fall in `why`.
- AK-R7b-1, 5, 8 (Rechenkern): Rechenwege der Posten, Summe der AfA über die Nutzungsdauer gleich den Anschaffungskosten, Posten im Zeitraum.
- AK-R7b-2, 6, 9 (HTTP gegen Postgres): Berichte, Grenzen, Saldo, PATCH, Audit.
- AK-R7b-3 und 10, AK-R7b-7: Datenbankgrenzen am Dienst vorbei, parallele Rückzahlungen über zwei Instanzen.
- AK-R7b-4, 7, 10: Migration Revert/Reapply.
- Angepasst: Migrationsnamen, ObjectStore-Liste, Revert-Reihenfolge in AK-R1-12, AK-R2-14 und AK-R7-9.

Belege:
- Rot zuerst, lokal: Rechenkern gegen die Vektoren mit einem Scratch-Treiber (`swiftc` auf `InvoiceCalculator.swift` und `InvoiceReportCalculator.swift`): (1) 12, (2) 13, (3) 9 Abweichungen, mit der Umsetzung jeweils 0.
- CI-Läufe am Pull Request (Workflow mit Backend-Tests gegen Postgres 17):
  - `47420519780` auf `1152506`: rot nur in den Tests zu (1), wie erwartet.
  - `47425178961` auf `f75540d`: rot, weil Migration 043 fehlschlug (siehe unten).
  - `47429152045` auf `9f4b17d`: (1) und (2) grün bis auf eine Audit-Prüfung in AK-R7b-6; rot nur in den Tests zu (3), wie erwartet. Die Audit-Prüfung verglich `jsonb::text` ohne Leerzeichen nach dem Doppelpunkt. Sie liest die Werte jetzt mit `->>` (auch in AK-R7b-9).
  - Abschlusslauf mit (3): am Pull Request #25 und an der Karte.
- Lauf `47425178961` zeigte einen Fehler in Migration 043: PL/pgSQL beendet eine `IF`-Bedingung am ersten `THEN`, auch wenn es zu einem `CASE` gehört. Der `CASE`-Ausdruck steht jetzt in Klammern (`e18ca48`). Nachgestellt gegen den lokalen Postgres-Container mit dem SQL der Migrationen 029 und 043–045: Anwenden, Grenzen des Triggers, Revert.

Abweichung von der Standardregel „volle Suite lokal“: Die lokale Build-Warteschlange (`sparsam`) hatte 41 Wartende vor dieser Session. HTTP- und Datenbanktests liefen deshalb nur in der CI (Linux amd64 und arm64, Postgres 17). Die Red-Commits wurden dafür in den Entwurfs-PR gepusht.

## Offen
- **GWG-Regel:** Umgesetzt ist Vorschlag A (§ 6 Abs. 2 EStG, 800 EUR netto, kein Sammelposten). Die Rückfrage an Lino liegt an der Karte FF6D69A3 (nicht blockierend, Empfehlung A). Ein GWG zählt im Jahr der Anschaffung (Rechnungsdatum), nicht im Zahljahr, weil § 4 Abs. 3 Satz 3 EStG Anlagegüter vom Abflussprinzip ausnimmt. Eine andere Grenze ist eine Zeile (`InvoiceReportCalculator.gwgLimit`); ein Sammelposten wäre ein eigener Fall mit Vektoren.
- Rückzahlung einer Überzahlung ohne Gutschrift: nicht abgebildet, weil eine Rückzahlung eine Gutschrift mit Steueraufteilung braucht (Entscheidung WP-R7b (1)).
- § 13b nach Rechnungsdatum: Die Steuer entsteht spätestens mit Ablauf des Folgemonats der Leistung. Abgebildet ist nur das Rechnungsdatum.
- Anschaffungsdatum = Rechnungsdatum (kein eigenes Lieferdatum an der Ausgabe).
- Fachliche Freigabe der Annahmen (keine Steuerberatung), wie in R7.
