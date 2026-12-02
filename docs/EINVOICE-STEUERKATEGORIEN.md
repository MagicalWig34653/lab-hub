# E-Rechnung: Steuerkategorien für § 19 UStG und 0-%-Positionen (Einschätzung, F-40)

**Status:** Arbeitsgrundlage, **keine Steuerberatung im Rechtssinn.** Die Einschätzung stammt von einem KI-Modell in der Rolle Steuerberater (Auftrag des Nutzers vom 02.12.2026, Karte WP-R5, Frage 3722A4E2). Sie ist vor dem Produktivbetrieb vom Nutzer bzw. der echten Steuerberatung zu bestätigen. Im Code umgesetzt ist nur, was unter „Umsetzung im Hub“ steht; alles andere bleibt gesperrt.

## Umsetzung im Hub (WP-R5, 02.12.2026)

- **§ 19 UStG:** Standardrichtlinie `InvoiceEInvoiceTaxPolicy.current` setzt `smallBusiness` auf Kategorie **E**, Satz 0, Befreiungsgrund nur als Text (BT-120): „Steuerfrei nach § 19 Abs. 1 UStG (Kleinunternehmerregelung)“, ohne Code (BT-121). Ein Beleg mit Steuerausweis bleibt abgelehnt (`small_business_with_tax`). Voraussetzung bleibt die USt-IdNr. des Absenders (Entscheidung 29.11.2026); die Prüfung von BT-29/BT-30/BT-32 für Absender ohne USt-IdNr. ist offen.
- **0 % in der Regelbesteuerung:** unverändert ohne E-Rechnung (`tax_category_undecided`). Grund: „0 %“ ist kein Fall; es braucht ein Feld je Position mit Fallauswahl (Abschnitt 2), das es noch nicht gibt. K, G, O und Z werden nie geraten.
- **PDF-Hinweis:** Der PDF-Text „Gemäß § 19 UStG wird keine Umsatzsteuer berechnet (Kleinunternehmerregelung).“ ist unverändert. Ob er nach § 34a Nr. 5 UStDV als Hinweis auf die Steuerbefreiung genügt, ist offen (Abschnitt 3); eine Änderung erfordert neue Render-Referenzen.
- **Offen vor dem Produktivbetrieb:** Bestätigung durch die Steuerberatung, Lauf der CI-Validierung (KoSIT) mit einem § 19-Beispiel.

Der folgende Text ist die Einschätzung im Wortlaut (nur redaktionell eingerückt).

> Einschätzung eines KI-Modells in der Rolle Steuerberater, keine Steuerberatung im Rechtssinn; vor dem Produktivbetrieb von Lino bzw. dem echten Steuerberater zu bestätigen.

## Einschätzung: F-40 (WP-R5): Steuerkategorien für § 19 UStG und 0-%-Positionen in CII (EN 16931 / XRechnung 3.0)

Stand: 02.12.2026. Alle Beispiele sind erfunden. Markierungen: **[belegt]** = in dieser Sitzung an der Primärquelle geprüft, **[Kenntnis]** = Fachwissen, in dieser Sitzung nicht abgerufen, **[UNSICHER]** = offen oder strittig.

### 1. Ergebnis je Fall

Codes nach UNTDID 5305 (EN-16931-Teilmenge): S, Z, E, AE, K (innergemeinschaftlich), G (Ausfuhr), O (nicht steuerbar), L/M (Kanaren, Ceuta/Melilla, in DE ohne Bedeutung).

| Fall | BT-118/BT-151 | Satz (BT-119/BT-152) | BT-120 Text (Vorschlag) | BT-121 Code | Pflichtangaben / Validierung | Quelle |
|---|---|---|---|---|---|---|
| (a) Kleinunternehmer § 19 Abs. 1 UStG | **E** | 0 | „Steuerfrei nach § 19 Abs. 1 UStG (Kleinunternehmerregelung)“ | **keiner** (es gibt keinen VATEX-Code für die deutsche KU-Regel; VATEX-EU-132 wäre sachlich falsch, VATEX-EU-AE erst recht) | § 34a UStDV: Name und Anschrift beider Parteien, **Steuernummer, USt-IdNr. oder KU-IdNr.** des Leistenden, Ausstellungsdatum, Menge/Art, Entgelt und Steuer **in einer Summe** plus Hinweis auf die KU-Steuerbefreiung; keine fortlaufende Nummer nötig (Abschn. 14.5 Abs. 14 UStAE n. F.). EN 16931: BR-E-02 (BT-31 **oder** BT-32 Steuernummer reicht), BR-E-05 (Satz 0), BR-E-10 (BT-120 oder BT-121), BR-CO-26 (BT-29, BT-30 oder BT-31 nötig) | § 19, § 34a UStDV [belegt]; EN-16931-Regeln [belegt]; BMF 15.10.2025 [belegt] |
| (b1) Steuerfrei nach § 4 Nr. 8–29 UStG (z. B. Heilbehandlung § 4 Nr. 14) | **E** | 0 | „Steuerfrei nach § 4 Nr. 14 Buchst. a UStG“ (Nummer konkret) | optional; Zuordnung § 4 ↔ VATEX-EU-132-1x/135 nur nach Prüfung, sonst weglassen | § 14 Abs. 4 S. 1 Nr. 8 UStG: Hinweis auf die Steuerbefreiung; BR-E-02, BR-E-10 | BR-E-* [belegt]; § 14 Abs. 4 [Kenntnis] |
| (b2) Innergemeinschaftliche Lieferung § 4 Nr. 1b, § 6a UStG | **K** | 0 | „Steuerfreie innergemeinschaftliche Lieferung (§ 4 Nr. 1 Buchst. b, § 6a UStG)“ | **VATEX-EU-IC** | **USt-IdNr. Verkäufer (BT-31) und Käufer (BT-48)** (BR-IC-02, § 14a Abs. 3 UStG); Liefer- oder Leistungsdatum BT-72/BG-14 (BR-IC-11); Lieferland BT-80 (BR-IC-12); für KU gesperrt (§ 19 Abs. 1 schließt § 4 Nr. 1b, § 6a aus) | BR-IC-* [belegt]; VATEX [belegt]; § 14a [Kenntnis] |
| (b3) Ausfuhrlieferung § 4 Nr. 1a, § 6 UStG | **G** | 0 | „Steuerfreie Ausfuhrlieferung (§ 4 Nr. 1 Buchst. a, § 6 UStG)“ | **VATEX-EU-G** | Hinweis auf Befreiung (§ 14 Abs. 4 Nr. 8); **BR-G-02 verlangt USt-IdNr. des Verkäufers (BT-31) oder Steuervertreter (BT-63), Steuernummer allein genügt nicht** | BR-G-* [belegt] |
| (b4) Reverse Charge § 13b UStG (Inland, z. B. Bauleistung § 13b Abs. 2 Nr. 4) und B2B-Leistung an EU-Unternehmer (§ 3a Abs. 2, § 13b Abs. 1) | **AE** | 0 | „Steuerschuldnerschaft des Leistungsempfängers“ (Wortlaut § 14a Abs. 5 UStG) | **VATEX-EU-AE** | BR-AE-02: Verkäufer BT-31/BT-32/BT-63 **und** Käufer BT-48 (USt-IdNr.) oder BT-47; EU-Fall zusätzlich USt-IdNr. beider Parteien (§ 14a Abs. 1); Inlandsfall unterliegt der E-Rechnungspflicht (BMF 15.10.2025 Rn. 17) | BR-AE-* [belegt]; BMF 2025 Rn. 17 [belegt]; § 14a [Kenntnis] |
| (b5) Nicht steuerbar (z. B. echter Schadenersatz, Geschäftsveräußerung § 1 Abs. 1a) | **O** | **kein Satz** (BR-O-05; BR-48 Ausnahme) | „Nicht steuerbarer Umsatz (…Grund…)“ | **VATEX-EU-O** | BR-O-02: **BT-31, BT-63 und BT-48 dürfen nicht** angegeben sein; BR-O-11 bis -14: **keine anderen Kategorien auf demselben Beleg** | BR-O-* [belegt] |
| (b6) Echter Nullsatz § 12 Abs. 3 UStG (PV-Komponenten an Betreiber, ≤ 30 kWp nach MaStR als Vermutung) | **Z** | 0 | **nicht setzen** (BR-Z-10 verbietet BT-120/BT-121) | – | Angabe Steuersatz 0 % und Steuerbetrag 0; Hinweis auf § 12 Abs. 3 nur freiwillig in BT-22 (Bemerkung), nicht als Befreiungsgrund; BR-Z-02 (BT-31 oder BT-32) | BR-Z-* [belegt]; § 12 Abs. 3 Wortlaut „ermäßigt sich auf 0 Prozent“ [Kenntnis] |
| Regelsteuer | S | 19 / 7 | – | – | BR-S-* | [Kenntnis] |

### Begründung zu (a): E statt O
- Seit 01.01.2025 lautet § 19 Abs. 1 UStG: Umsätze sind **„steuerfrei“**, wenn der Gesamtumsatz im Vorjahr 25.000 € nicht überschritten hat und im laufenden Jahr 100.000 € nicht überschreitet [belegt]. KU-Umsätze sind also steuerbar, aber steuerbefreit, fachlich Kategorie **E**. O („nicht steuerbar“) trifft rechtlich nicht zu.
- O ist auch technisch ungeeignet: BR-O-02 verbietet die USt-IdNr. des Verkäufers (viele KU haben eine), und BR-O-11 bis -14 verbieten jede andere Kategorie im Beleg.
- BT-120 ist nicht nur erlaubt, sondern nötig (BR-E-10), da ein passender BT-121-Code fehlt. Der verbreitete Text „Gemäß § 19 UStG wird keine Umsatzsteuer berechnet“ ist üblich; seit der Neufassung verlangt § 34a Nr. 5 UStDV aber einen **Hinweis auf die Steuerbefreiung**. Deshalb der Vorschlag oben (Formulierung mit „steuerfrei“). Ob der alte Text weiter genügt, ist **[UNSICHER / nicht belegt]**.
- Steuernummer statt USt-IdNr.: Für E reicht BT-32 (Steuernummer, CII `SpecifiedTaxRegistration/ID schemeID="FC"`). **BR-CO-26** verlangt zusätzlich BT-29 (Verkäuferkennung), BT-30 (Registerkennung) oder BT-31. Ein KU ohne USt-IdNr. muss also **BT-29 oder BT-30** füllen (z. B. eine eigene Kennung oder HRB-Nummer). BR-CO-09 (Länderpräfix) betrifft nur USt-IdNrn. und greift bei fehlender USt-IdNr. nicht.
- Ein KU-Beleg darf **nur** Kategorie E mit diesem Grund tragen. KU dürfen weder K noch Option zur Regelbesteuerung (§ 9) noch Steuerausweis nutzen. Ein Steuerausweis führt zur Steuerschuld nach § 14c UStG [Kenntnis].
- Darstellung „Entgelt und Steuerbetrag in einer Summe“ (§ 34a Nr. 5): Im CII-Modell ist das Netto = Brutto, BT-117 = 0. Das passt.

### Fristen E-Rechnung (Stand heute, 02.12.2026)
- **Empfang:** Alle inländischen Unternehmer, **auch KU**, müssen seit 01.01.2025 E-Rechnungen empfangen können (BMF-FAQ) [belegt].
- **Ausstellung durch KU:** **dauerhaft befreit**, also keine bloße Übergangsfrist. Rechnungen von KU dürfen „immer“ als sonstige Rechnung (Papier, PDF mit Zustimmung) gehen (§ 34a UStDV letzter Satz; Abschn. 14.7a Abs. 3 UStAE i. d. F. BMF 15.10.2025). Eine E-Rechnung ist ohne Zustimmung des Empfängers immer zulässig [belegt]. Wechselt ein KU zur Regelbesteuerung, gilt ab dann die Ausstellungspflicht (BMF-FAQ) [belegt].
- **Übergang für Regelbesteuerte (§ 27 Abs. 38 UStG):** Bis **31.12.2026** ist eine sonstige Rechnung zulässig. Bis **31.12.2027** gilt das bei Vorjahresumsatz **≤ 800.000 €**, ebenso EDI-Verfahren bis 31.12.2027. Laut BMF-FAQ (Stand 30.11.2026) darf eine Rechnung, die **bis 30.06.2027** ausgestellt wird, für einen Umsatz vor dem 01.01.2027 noch als sonstige Rechnung erteilt werden [belegt, Formulierung der FAQ; Rechtsgrundlage nicht geprüft]. **Hinweis: Die erste Übergangsfrist endet in vier Wochen.**
- **Satzzählung im Gesetz [UNSICHER]:** Das BMF zitiert „§ 34a Satz 4 UStDV“, gesetze-im-internet zeigt die Regel als Satz 3. Die Fundstelle ist vor Zitat im Code oder in der Doku zu prüfen.

### Reihenfolge und Logik der Validierung (BR-E-*, BR-O-*)
Der Schematron prüft die Regeln nicht in einer fachlichen „Reihenfolge der Kategorien“. Je vorkommender Kategorie greift eine eigene Regelgruppe (BR-S, BR-Z, BR-E, BR-AE, BR-IC, BR-G, BR-O, BR-AF/AG für L/M), dazu kommen die übergreifenden Regeln BR-CO-* und die XRechnung-Regeln BR-DE-*. Für den Generator relevant sind:
1. Jede Kategorie, die in Positionen, Nachlässen oder Zuschlägen vorkommt, braucht **genau eine** BG-23-Zeile (BR-E-01, BR-O-01 usw.), bei S und Z **je Steuersatz** eine.
2. Je Kategorie gelten die Pflichtkennungen (BR-x-02) und Satz 0 bzw. kein Satz (BR-x-05/06/07).
3. Für den Befreiungsgrund gilt: **Pflicht** bei E, AE, K, G, O (BR-x-10), **verboten** bei S und Z.
4. O schließt alle anderen Kategorien aus (BR-O-11 bis -14).

Die XRechnung-spezifischen Regeln BR-DE-* zu Steuerkennungen habe ich **nicht** im Wortlaut geprüft **[UNSICHER]**. Abhilfe: im Test gegen den aktuellen KoSIT-Validator mit Konfiguration XRechnung 3.0.x laufen lassen.

### 2. Empfehlung für die Software

**Belegfeld:** Ein Feld `tax_treatment` **je Position**, dazu eine **Beleg-Vorbelegung** aus dem Verkäuferprofil (KU ja/nein) und dem Kundenprofil. Werte: `standard` (S, 19/7), `zero_rate_pv` (Z), `exempt_par4` (E, mit Pflicht-Unterfeld `exemption_ref` wie „§ 4 Nr. 14 Buchst. a UStG“), `intra_eu_supply` (K), `export` (G), `reverse_charge` (AE, Unterfeld Inland § 13b / EU-Leistung), `not_taxable` (O, mit Pflicht-Unterfeld Grund), `small_business` (E § 19). Für BG-23 werden die Positionen nach (Kategorie, Satz, Befreiungsgrund) gruppiert.

**Jetzt freischalten (geringes Risiko, Validierung eindeutig):**
- `standard` (S)
- `small_business` (E, Text ohne Code). Die Kennung des Mandanten wird bei Belegabschluss geprüft: BT-32 oder BT-31 muss vorhanden sein, und für BR-CO-26 eines von BT-29, BT-30 oder BT-31. Ein KU-Beleg wird **nur** mit Kategorie E zugelassen, kein Steuerfeld wird angezeigt und es gibt keine Mischung.
- `exempt_par4` (E), aber **nur ein Befreiungsgrund je Beleg** (siehe 3c), Text Pflicht, BT-121 leer.
- `reverse_charge` Inland § 13b (AE, VATEX-EU-AE, fester Text, Käufer-USt-IdNr. bzw. Käuferkennung Pflicht).

**Vorerst gesperrt lassen (Freigabe durch den Steuerberater):**
- `intra_eu_supply` (K): braucht USt-IdNr.-Prüfung (qualifizierte Bestätigung), Lieferadresse BT-80, Datum und Gelangensnachweis außerhalb der Rechnung.
- `export` (G): BR-G-02 verlangt die USt-IdNr. des Verkäufers. Ausfuhrnachweise liegen außerhalb des Moduls.
- `reverse_charge` EU-Leistung (§ 3a Abs. 2): Pflichtangaben nach § 14a Abs. 1 und die ZM-Meldung sind betroffen.
- `not_taxable` (O): nur als **reiner O-Beleg** möglich. Durchlaufende Posten oder Schadenersatz neben S-Positionen lassen sich wegen BR-O-11 nicht abbilden und sollten auf einen eigenen Beleg oder außerhalb der Rechnung.
- `zero_rate_pv` (Z): fachlich klar Z, aber die Voraussetzungen des § 12 Abs. 3 (Betreiber, Gebäudeart, 30 kWp) muss der Anwender bestätigen. Freischalten nur mit Pflicht-Checkbox.

**Allgemein:** Ein 0-%-Satz darf in der Oberfläche **nie** ohne Auswahl des Grundes wählbar sein. „0 %“ ist kein Fall, sondern Folge des Falls.

### 3. Unsicherheiten und offene Punkte

- **[UNSICHER] Kategorie für KU:** Fachlich spricht § 19 n. F. („steuerfrei“) für E. In dieser Sitzung habe ich **keine Primärquelle von KoSIT oder BMF** gefunden, die E für § 19 ausdrücklich vorschreibt; Anbieterratgeber nennen E. Wer vor 2025 O verwendet hat, sollte das nicht übernehmen (nicht belegt, dass O noch geduldet wird).
- **[UNSICHER] Hinweistext:** Der genaue Mindestwortlaut für § 34a Nr. 5 UStDV ist nicht belegt. Empfohlen wird ein Text mit „steuerfrei“ und „§ 19 Abs. 1 UStG“.
- **[UNSICHER] VATEX für § 4 UStG:** Die Zuordnung der deutschen Nummern zu Art. 132/135 MwStSystRL (VATEX-EU-132-1x) ist nicht geprüft. Bis zur Prüfung **nur BT-120** setzen. Hinweis aus der Codeliste: VATEX „cannot be used by itself as a basis for a tax decision“.
- **[UNSICHER] Mehrere § 4-Befreiungen in einem Beleg:** § 14 Abs. 4 Nr. 7 UStG verlangt eine Aufschlüsselung „nach einzelnen Steuerbefreiungen“ (BMF 15.10.2026 Rn. 17), EN 16931 erlaubt aber **genau eine** E-Zeile (BR-E-01) mit einem Grund. Die Abbildung mehrerer Gründe ist ungeklärt. Daher: ein Grund je Beleg.
- **[UNSICHER] AE im Inland ohne USt-IdNr. des Käufers:** BR-AE-02 akzeptiert ersatzweise BT-47 (Registerkennung). Ob eine Steuernummer des Käufers dort zulässig ist, ist nicht belegt.
- **[UNSICHER] Nicht steuerbare Leistungen an Drittland-Unternehmer** (O oder AE?): nicht geklärt, bleibt gesperrt.
- **[UNSICHER] BR-DE-* (XRechnung 3.0.x):** nicht im Wortlaut geprüft. Insbesondere offen ist, ob eine XRechnung-Regel für E die Kennung strenger fasst als BR-E-02.
- **Neu seit 15.10.2026:** Das dritte BMF-Schreiben (III C 5 - S 7287-a/00019/021/017) ändert UStAE-Details (Bruttopreisrechnungen bis 31.12.2027, Rabatthinweise, Geschäftsregelfehler ≠ Formatfehler, Rn. 22 f.). Es enthält **nichts zu Steuerkategorien oder KU**. Abgerufen habe ich es als Kopie beim ZDH, nicht beim BMF selbst.
- Wortlaute von § 12 Abs. 3, § 14 Abs. 4 und § 14a UStG habe ich in dieser Sitzung **nicht** neu abgerufen (Kenntnisstand).

### (c) Gemischte Belege, Steuerzeilen BG-23
- Für jede Kombination aus Kategorie und Satz gibt es eine BG-23-Zeile: S 19 %, S 7 % und Z je eigene Zeile; E, AE, K, G und O **je genau eine** (BR-x-01).
- BT-116 = Summe Positionsnetto minus Belegnachlässe (BT-95) plus Belegzuschläge (BT-102) **derselben Kategorie und desselben Satzes** (BR-S-08, BR-E-08 …). Belegnachlässe und -zuschläge brauchen deshalb ebenfalls eine Kategorie. Bei Mischbelegen müssen sie anteilig auf die Kategorien aufgeteilt werden.
- BT-117 = BT-116 × Satz, gerundet auf 2 Stellen **je BG-23-Zeile** (BR-CO-17), nicht je Position aufsummiert. Bei E, Z, AE, K und G ist BT-117 = 0. BT-110 = Summe BT-117.
- Ein Befreiungsgrund wird nur auf der BG-23-Zeile gesetzt (in CII `ApplicableTradeTax/ExemptionReason` bzw. `ExemptionReasonCode`), nicht je Position.
- Die Kategorie O lässt sich nicht mischen. Ein KU-Beleg wird ebenfalls nicht gemischt (Produktregel).
- Bruttopreisbelege (Rundungskonflikt): Das BMF lässt bis 31.12.2027 Summenzeilen mit eingebetteter Anlage zu (BMF 15.10.2026 Rn. 19). Für das Modul nicht empfohlen, besser netto rechnen.

### 4. Quellen (abgerufen 02.12.2026)

- § 19 UStG: https://www.gesetze-im-internet.de/ustg_1980/__19.html
- § 34a UStDV: https://www.gesetze-im-internet.de/ustdv_1980/__34a.html
- BMF-Schreiben 15.10.2025, III C 2 - S 7287-a/00019/007/243, BStBl I S. 1806 (Rn. 17, 22; Abschn. 14.5 Abs. 14, 14.7a Abs. 3 UStAE n. F.): https://www.bundesfinanzministerium.de/Content/DE/Downloads/BMF_Schreiben/Steuerarten/Umsatzsteuer/Umsatzsteuer-Anwendungserlass/2025-10-15-einfuehrung-obligatorische-e-rechnung.pdf?__blob=publicationFile
- BMF-Schreiben 15.10.2026, III C 5 - S 7287-a/00019/021/017 (Kopie ZDH): https://www.zdh.de/fileadmin/Oeffentlich/Steuern_und_Finanzen/Themen/E-Rechnung/20261015_BMF-Schreiben_E-Rechnung_final.pdf
- BMF-FAQ E-Rechnung (Stand 30.11.2026; Übergangsfristen, KU): https://www.bundesfinanzministerium.de/Content/DE/FAQ/e-rechnung.html
- BMF-Schreiben 15.10.2024 (BStBl I S. 1320, Rn. 62–65 Übergang): **in dieser Sitzung nicht selbst abgerufen**, nur über die Verweise in den Schreiben von 2025 und 2026.
- EN-16931-Geschäftsregeln BR-CO, BR-E, BR-O, BR-Z, BR-AE, BR-IC, BR-G (Peppol-Darstellung der CEN-Regeln): https://docs.peppol.eu/poacc/billing/3.0/rules/ubl-tc434/
- VATEX-Codeliste (CEF, Peppol-Release Mai 2026): https://docs.peppol.eu/poacc/billing/3.0/codelist/vatex/
- VATEX-Codeliste KoSIT (XRepository, Version 1): https://www.xrepository.de/api/xrepository/urn:xoev-de:kosit:codeliste:vatex_1:technischerBestandteilGenericode
- Sekundär, nicht als Beleg verwendet (Anbieter zu E für KU): https://github.com/alyf-de/eu_einvoice/issues/381, https://rechnungsfenster.de/wissen/steuerkategorien
- **Nicht abgerufen:** XRechnung-3.0-Spezifikation (KoSIT, BR-DE-*), ZUGFeRD-2.x/Factur-X-Spezifikation, UNTDID-5305-Originalliste, UStAE-Gesamtfassung, BMF-Schreiben zu § 12 Abs. 3 UStG (PV).
