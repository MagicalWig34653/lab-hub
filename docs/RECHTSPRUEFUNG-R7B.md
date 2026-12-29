# Rechtsprüfung WP-R7b: GWG, 10-Tage-Regel, Soll/Ist (08.12.2026)

**Status:** Einschätzung eines KI-Modells (Opus) in der Rolle Steuerberater, **keine Steuerberatung im Rechtssinn**. Vor dem produktiven Betrieb bestätigt die Steuerberatung. Steuerfragen gehen nicht an Lino (REGELN § 11): Was je Unternehmen verschieden ist, wird einstellbar; Unklares bleibt hier offen benannt.

**Quellen:** Gesetzeswortlaut am 08.12.2026 von gesetze-im-internet.de abgerufen (§ 4 Abs. 3, § 6 Abs. 2 und 2a, § 7 Abs. 1 und 2, § 11 EStG; § 13 Abs. 1 Nr. 1, § 20 UStG). Verwaltungsanweisungen und Urteile (EStR/EStH, UStAE, BMF, BFH) sind aus dem Wissen des Modells zitiert (Stand Mitte 2026) und **nicht online nachgelesen**; sie sind mit „(Fundstelle prüfen)“ markiert, wo die genaue Randnummer unsicher ist.

**Geprüfter Code:** `backend/Sources/HubModuleInvoice/Reports/InvoiceReportCalculator.swift` (Rechenkern EÜR und USt), Annahmen in `MODUL-RECHNUNG.md` Abschnitt 20, Entscheidungen in `entscheidungen.md` (WP-R7b (3), F-41/F-42 vom 06.12.2026).

## Ergebnis auf einen Blick

| Nr. | Annahme | Ergebnis | Code |
|---|---|---|---|
| G1 | GWG bis 800 EUR netto voll im Anschaffungsjahr | bestätigt für Anschaffungen ab 2018 | `asset(_:years:period:into:)` |
| G2 | Grenze netto, auch unter § 19 UStG | bestätigt | `asset`, `net = gross - tax` |
| G3 | Eine Grenze für alle Jahre | **abweichend, behoben**: vor 2018 galten 410 EUR | `gwgLimit(on:)` |
| G4 | GWG ist Pflicht | abweichend (Wahlrecht), als Nachforderung N1 | `asset` |
| G5 | Kein Sammelposten | zulässig als Standard (Wahlrecht nicht ausgeübt); Schalter als Nachforderung N2 | `notes` „Nicht enthalten“ |
| G6 | Lineare AfA monatsgenau ab Anschaffungsmonat | bestätigt | `asset`, `elapsed` |
| G7 | Anschaffungszeitpunkt = Rechnungsdatum | Näherung, offen (O1) | `asset`, `expenseDate` |
| Z1 | EÜR nach Zahlungsdatum | bestätigt | `euer` |
| Z2 | 10-Tage-Regel nicht abgebildet | **abweichend** (Regel ist zwingend); Lösung F-42 tragfähig mit Nachforderung N3 | `euer`, `notes` |
| S1 | Soll ist Standard, Ist auf Antrag | bestätigt; je Mandant einstellbar (F-41) richtig | `vat(_:period:basis:)` |
| S2 | Soll: Steuer nach Leistungsdatum, sonst Belegdatum | bestätigt, Belegdatum als Näherung (O2) | `vat`, `.accrual` |
| S3 | Soll: Anzahlungen vor der Leistung | **abweichend, behoben** | `vat`, `.accrual`, `early` |
| S4 | Soll: Skonto im Zeitraum der Zahlung | bestätigt | `vat`, `.accrual` |
| S5 | Ist: Steuer bei Zahlung, Rückzahlung mindert | bestätigt | `vat`, `.cash` |
| S6 | Vorsteuer nach Rechnungsdatum, auch bei Ist | bestätigt, beobachten (O3) | `vat` |

## 1. Geringwertige Wirtschaftsgüter (GWG)

**G1 – 800 EUR, voll im Anschaffungsjahr: bestätigt.** § 6 Abs. 2 Satz 1 EStG: Anschaffungskosten „können … in voller Höhe als Betriebsausgaben abgezogen werden“, wenn sie „für das einzelne Wirtschaftsgut 800 Euro nicht übersteigen“. Für die EÜR gilt das über § 4 Abs. 3 Satz 3 EStG („sind zu befolgen“). `net <= limit` bildet „nicht übersteigen“ richtig ab (800,00 ist GWG, Test `testAKR7b_8`). Der Abzug hängt nicht von der Zahlung ab (Abschreibungsregeln statt § 11) – so im Code. Die Vorsteuer ist Betriebsausgabe im Zahljahr (§ 11 Abs. 2 EStG; H 9b EStH, Fundstelle prüfen) – so im Code.

**G2 – Grenze netto, auch für Kleinunternehmer: bestätigt.** § 6 Abs. 2 Satz 1 EStG rechnet die Kosten „vermindert um einen darin enthaltenen Vorsteuerbetrag“. Nach R 6.13 Abs. 1 EStR (Fundstelle prüfen) zählt für die Grenze immer der Nettowert, auch wenn die Vorsteuer nicht abziehbar ist. Der Code prüft die Grenze mit `gross - tax` (bei § 13b mit dem gezahlten Netto) und schreibt unter § 19 UStG den Bruttobetrag ab (Steuer = Anschaffungskosten, § 9b Abs. 1 EStG). Richtig.

**G3 – Grenze nach Anschaffungsjahr: abweichend, behoben.** Die 800 EUR gelten für Anschaffungen nach dem 31.12.2017 (§ 52 Abs. 12 EStG, Fundstelle prüfen); davor 410 EUR. Der Code nahm 800 EUR für jedes Jahr. Folge: ein 2017 für 500 EUR netto angeschafftes Anlagegut wäre 2017 voll abgezogen worden, die AfA der Folgejahre bis 2022 hätte gefehlt. Behoben: `InvoiceReportCalculator.gwgLimit(on:)` (410 EUR vor dem 01.01.2018, sonst 800 EUR), Rechenweg nennt die Grenze. Tests unten.

**G4 – GWG ist ein Wahlrecht: Nachforderung N1.** § 6 Abs. 2 EStG sagt „können“; der Unternehmer darf auch ein GWG normal abschreiben (je Wirtschaftsgut). Der Hub zieht jedes Anlagegut bis zur Grenze sofort ab. Das ist die übliche und zulässige Wahl, aber nicht die einzige. Die vorgesehene Einstellung „GWG-Grenze je Mandant“ (Standard 800 EUR) ist rechtlich nur als **Obergrenze** zulässig: ein niedrigerer Wert bedeutet „Wahlrecht oberhalb davon nicht ausgeübt“, ein höherer Wert wäre falsch. Siehe N1.

**G5 – Sammelposten: Standard „aus“ ist zulässig; Schalter als Nachforderung N2.** § 6 Abs. 2a EStG: Statt GWG darf für Wirtschaftsgüter über 250 EUR bis 1 000 EUR ein Sammelposten gebildet werden, „mit jeweils einem Fünftel gewinnmindernd aufzulösen“ (Bildungsjahr und vier Folgejahre, ohne Monatszwölftel; Abgang mindert den Posten nicht). Wer den Sammelposten wählt, zieht sofort nur bis 250 EUR ab (Satz 4). Die Wahl gilt „für alle in einem Wirtschaftsjahr angeschafften … Wirtschaftsgüter einheitlich“ (Satz 5). Ohne Schalter rechnet der Hub die gesetzlich zulässige Variante ohne Sammelposten; das `notes`-Feld nennt den Sammelposten unter „Nicht enthalten“. Kein Rechenfehler.

**G6 – Lineare AfA monatsgenau: bestätigt.** § 7 Abs. 1 Satz 4 EStG: im Anschaffungsjahr vermindert sich die AfA „um jeweils ein Zwölftel für jeden vollen Monat, der dem Monat der Anschaffung … vorangeht“. Der Anschaffungsmonat zählt also voll; `elapsed(index) = index - start + 1` tut genau das. Kumuliert gerundet bleibt die Summe gleich den Anschaffungskosten (`testAKR7b_8`). Die degressive AfA (§ 7 Abs. 2 EStG, Anschaffung nach dem 30.06.2025 und vor dem 01.01.2028) und § 7g EStG sind Wahlrechte; linear ist immer zulässig. Die BMF-Regel zur Nutzungsdauer von einem Jahr für Computerhardware und Software (BMF 22.02.2022, Fundstelle prüfen) ist ebenfalls ein Wahlrecht; mit `useful_life_years = 1` rechnet der Hub die gesetzliche Monatsaufteilung, das ist zulässig.

**G7 – Anschaffungszeitpunkt: offen (O1).** Maßgeblich ist die Lieferung (Verschaffung der Verfügungsmacht, § 9a EStDV), nicht die Rechnung. Der Code nimmt das Rechnungsdatum (`expenseDate`). Bei Rechnung im Dezember und Lieferung im Januar verschieben sich GWG-Abzug und AfA-Beginn um ein Jahr. Siehe O1.

## 2. Zufluss/Abfluss und 10-Tage-Regel

**Z1 – EÜR nach Zahlungsdatum: bestätigt.** § 11 Abs. 1 Satz 1 EStG: „Einnahmen sind innerhalb des Kalenderjahres bezogen, in dem sie … zugeflossen sind“; Abs. 2 Satz 1 für Ausgaben „in dem sie geleistet worden sind“. Der Code zählt Zuordnungen und Ausgaben nach `paidOn`.

**Z2 – 10-Tage-Regel: abweichend; F-42-Lösung tragfähig mit Nachforderung N3.** § 11 Abs. 1 Satz 2 EStG: „Regelmäßig wiederkehrende Einnahmen, die … kurze Zeit vor Beginn oder kurze Zeit nach Beendigung des Kalenderjahres“ zufließen, zu dem sie wirtschaftlich gehören, „gelten als in diesem Kalenderjahr bezogen“; Abs. 2 Satz 2 gilt für Ausgaben entsprechend. Die Regel ist **zwingend** („gelten“), kein Wahlrecht und nicht je Unternehmen verschieden. „Kurze Zeit“ sind bis zu 10 Tage (H 11 EStH; BFH-Rechtsprechung), also Zahlungen vom 22.12. bis 10.01. Nach dem BFH muss auch die **Fälligkeit** in diesem Zeitraum liegen (BFH 27.06.2018 X R 44/16, Fundstelle prüfen). Häufigster Fall: Umsatzsteuer-Vorauszahlungen (BFH 01.08.2007 XI R 48/05): die Dezember-Vorauszahlung, fällig am 10.01. und bis 10.01. gezahlt, gehört ins alte Jahr; mit Dauerfristverlängerung (fällig 10.02.) nicht. Weitere: Miete, Leasing, Versicherungsbeiträge, Kfz-Steuer – und auf der Einnahmenseite z. B. monatliche Wartungs- oder Mietentgelte.

Der Code wendet die Regel nicht an; die Notiz im Bericht sagt das. Das ist ein Fehler der Zahl, wenn ein solcher Fall vorliegt. Die automatische Erkennung ist schwer (Fälligkeit und „regelmäßig wiederkehrend“ kennt der Hub nicht); das von Lino entschiedene Handfeld „Zuordnung zum Jahr“ (F-42) ist daher rechtlich der richtige Weg, braucht aber die Grenzen aus N3.

## 3. Soll- und Ist-Versteuerung

**S1 – Soll Standard, Ist auf Antrag: bestätigt.** Regelfall sind vereinbarte Entgelte (§ 16 Abs. 1 Satz 1 UStG; § 13 Abs. 1 Nr. 1 Buchst. a). Ist (§ 13 Abs. 1 Nr. 1 Buchst. b, § 20 UStG) nur, wenn das Finanzamt es „auf Antrag gestattet“: Gesamtumsatz im Vorjahr „nicht mehr als 800 000 Euro“ (Nr. 1), Befreiung von der Buchführungspflicht (Nr. 2), freiberufliche Umsätze (Nr. 3) oder juristische Person des öffentlichen Rechts (Nr. 4). Das ist je Unternehmen verschieden: die Einstellung je Mandant mit Standard Soll (F-41) ist richtig. Ergänzung in N4.

**S2 – Soll nach Leistungsdatum: bestätigt.** § 13 Abs. 1 Nr. 1 Buchst. a Satz 1: Steuer entsteht „mit Ablauf des Voranmeldungszeitraums, in dem die Leistungen ausgeführt worden sind“. Der Code nimmt `deliveryDate`, sonst das Belegdatum. Das Belegdatum ist nur richtig, wenn Leistung und Rechnung im selben Zeitraum liegen (O2).

**S3 – Anzahlungen bei Soll: abweichend, behoben.** § 13 Abs. 1 Nr. 1 Buchst. a Satz 4: „Wird das Entgelt oder ein Teil des Entgelts vereinnahmt …, bevor die Leistung … ausgeführt worden ist, so entsteht insoweit die Steuer … mit Ablauf des Voranmeldungszeitraums, in dem das Entgelt oder das Teilentgelt vereinnahmt worden ist“ (Mindest-Istversteuerung). Der Code zählte bei Soll nur den Beleg zum Leistungsdatum; eine vorher eingegangene Zahlung blieb bis zur Leistung unversteuert (zu späte Voranmeldung). Behoben: Eine Zuordnung (Richtung „ein“) mit Zahldatum vor dem Leistungsdatum (sonst Belegdatum) zählt bei Soll im Zeitraum der Zahlung, und mit der Leistung zählt nur noch der Rest. Über das Jahr bleibt die Steuer gleich. Dazu lädt `InvoiceReportRoutes.load` auch Zuordnungen vor dem Zeitraum, wenn der Beleg seine Leistung im Zeitraum hat (sonst fehlte der Abzug im Leistungszeitraum, gefunden vom HTTP-Test). Tests unten.

**S4 – Skonto bei Soll: bestätigt.** Die Berichtigung nach § 17 Abs. 1 UStG gehört in den Zeitraum, in dem die Änderung eintritt (Zahlung mit Skonto). So im Code. Mit S3 zusammen bleibt die Summe richtig (Anzahlung mit Skonto: Anzahlung versteuert, Rest bei Leistung, Skonto mindert im Zahlzeitraum).

**S5 – Ist: bestätigt.** § 13 Abs. 1 Nr. 1 Buchst. b: Steuer entsteht mit Ablauf des Zeitraums, „in dem die Entgelte vereinnahmt worden sind“. Teilzahlungen werden je Steuersatz anteilig herausgerechnet, Rückzahlungen mindern im Zeitraum der Rückzahlung (§ 17 UStG). So im Code.

**S6 – Vorsteuer nach Rechnungsdatum, auch bei Ist: bestätigt, beobachten (O3).** § 15 Abs. 1 Satz 1 Nr. 1 UStG verlangt ausgeführte Leistung und Rechnung, keine Zahlung (außer bei Anzahlungen: Vorsteuer erst mit Zahlung). Die Ist-Versteuerung betrifft nur die eigene Umsatzsteuer. Linos Entscheidung vom 04.12.2026 (Abgleich mit dem Referenzwerkzeug) bleibt richtig.

## Behobene Abweichungen (Tests)

- Vektoren `vat-accrual-prepayment-q1`, `vat-accrual-prepayment-q2`, `euer-gwg-before-2018` in `backend/Tests/Fixtures/report-vectors/reports.json`, geprüft von `InvoiceReportCalculatorTests/testAKR7_3_4_ReportsMatchVectors` (Rechenkern).
- `InvoiceReportTests/testAKR7b_11_PrepaymentAndGwgLimitByYearOverHttp` (HTTP gegen Postgres, zwei Instanzen): Anzahlung 595 EUR im März, Leistung im April, Q1 und Q2 je 95 EUR USt, Jahr 190 EUR; Anlagegüter 2017: 410 EUR GWG, 500 EUR mit AfA 58,33 EUR (2017) und 100 EUR (2021).
- Rot vor der Änderung (08.12.2026, `swift test --filter InvoiceReportCalculatorTests`: 12 Fehler in den drei neuen Vektoren; `--filter InvoiceReportTests/testAKR7b_11`: rot, u. a. „0 ≠ 95 Anzahlung im Zeitraum der Zahlung“), grün danach (`--filter Invoice` gegen Postgres 17: 225 Tests, 0 Fehler, 20 übersprungen mangels Render-Werkzeugen).

## Nachforderungen (für die Karte „WP-R7 Rest“)

- **N1 GWG-Einstellung je Mandant:** Feld „GWG sofort abziehen bis“ (Standard 800 EUR netto), erlaubt 0 bis zur gesetzlichen Grenze am Anschaffungsdatum (`gwgLimit(on:)`), nie darüber. 0 = GWG-Wahlrecht nicht ausgeübt (alles linear). Optional je Anlagegut „normal abschreiben“ statt GWG.
- **N2 Sammelposten-Schalter:** je Mandant **und Wirtschaftsjahr** (z. B. Liste der Jahre mit Sammelposten), Standard aus. Wenn an: bis 250 EUR netto sofort, über 250 bis 1 000 EUR in den Sammelposten des Anschaffungsjahres, je ein Fünftel im Bildungsjahr und den vier Folgejahren (kein Monatszwölftel, Abgang ändert nichts), über 1 000 EUR AfA. Ein Schalter ohne Jahresbezug würde beim Umschalten alte Jahre umrechnen und widerspräche § 6 Abs. 2a Satz 5. Vor 2018 lagen die Grenzen bei 150 und 1 000 EUR. GWG über 250 EUR brauchen ein Verzeichnis mit Anschaffungstag und Kosten (§ 6 Abs. 2 Satz 4 EStG); der Bericht kann es liefern (Export).
- **N3 „Zuordnung zum Jahr“ (F-42):** an Ausgaben **und** an Zahlungen/Zuordnungen auf der Einnahmenseite (§ 11 Abs. 1 Satz 2 gilt für beide), ausdrücklich auch für die Kategorie `vat_payment`. Nur erlaubt, wenn das Zahldatum zwischen 22.12. und 10.01. liegt und das Zieljahr das Nachbarjahr ist (sonst 422). Hinweistext: „nur für regelmäßig wiederkehrende Zahlungen, die auch in diesen Tagen fällig waren; USt-Vorauszahlung mit Dauerfristverlängerung nicht“. Das Feld wirkt nur auf die EÜR, **nie auf die Umsatzsteuer-Voranmeldung**. Bericht nennt jede umgeordnete Zahlung im Rechenweg.
- **N4 Soll/Ist je Mandant (F-41):** Einstellung mit Gültigkeit ab einem Datum (Wechsel nur zum Jahreswechsel üblich und nur mit Gestattung des Finanzamts). Beim Wechsel Soll → Ist dürfen Entgelte aus Soll-Zeiten nicht noch einmal bei Zahlung versteuert werden, beim Wechsel Ist → Soll keine Leistungen doppelt (Abschn. 13.6 UStAE, Fundstelle prüfen). Bis zur Umsetzung genügt eine Gültigkeit ohne Wechsel.

## Offen (keine Annahme im Code, vor Produktivbetrieb klären)

- **O1** Lieferdatum am Anlagegut: optionales Feld „Anschaffung (Lieferung) am“; ohne Angabe gilt das Rechnungsdatum (heute).
- **O2** Soll ohne Leistungsdatum: die Rechnung muss den Leistungszeitpunkt nennen (§ 14 Abs. 4 Satz 1 Nr. 6 UStG); fehlt `delivery_date`, gilt im Hub das Belegdatum. **Erledigt für neue Rechnungen (Karte 694E14F5, 29.12.2026):** ohne Leistungsdatum (Tag oder Monat) lässt sich keine Rechnung mehr abschließen.
- **O3** Vorsteuer aus Rechnungen von Ist-Versteuerern: Die EU erlaubt den Mitgliedstaaten, den Abzug bis zur Zahlung aufzuschieben (Art. 167a MwStSystRL); Deutschland hatte eine solche Regel geplant, nach Wissen des Modells aber nicht in Kraft gesetzt. Vor Produktivbetrieb Gesetzesstand prüfen.
- **O4** Uneinbringliche Forderungen bei Soll (§ 17 Abs. 2 Nr. 1 UStG) bildet der Hub nicht ab; eine Gutschrift ist kein Ersatz. Bis dahin außerhalb des Hubs berichtigen.
- **O5** § 19 UStG mit § 13b bei einem Anlagegut: die nicht abziehbare § 13b-Steuer gehört zu den Anschaffungskosten; der Hub zählt sie über `vat_payment` sofort als Ausgabe. Kleiner, seltener Fall.
- **O6** Gesetzesstand nach Mitte 2026 (z. B. Anhebung der GWG-Grenze) ist nicht geprüft; die Grenze steht an einer Stelle (`gwgLimit(on:)`).
