# Konzept: Fremdaufträge mit Verlauf und Fälligkeit

Status: Entwurf zur Abnahme. Nichts davon ist gebaut. Alle Beispieldaten sind erfunden.

## Kurzfassung

- Ein Fremdauftrag ist ein Auftrag, den der Nutzer an eine externe Firma weitergibt (z. B. Druck) und der zu einem Kundenauftrag gehört.
- Jeder Fremdauftrag hat Lieferant, Beschreibung, Zusage-Datum, Kosten (nur Information) und einen Status; Änderungen landen im Verlauf.
- Die Übersicht ist ein Kanban-Brett (angefragt, bestellt, in Arbeit, geliefert, geprüft/abgerechnet) mit Fälligkeits-Ampel.
- Mails der Lieferanten (Versand, Tracking, Rechnung) kommen über den vorhandenen DMS-Mail-Ingest; Zuordnungen sind nur Vorschläge zur Bestätigung.
- Bewusst klein: kein ERP. Stufe 1 ist ohne Mail-Anbindung nutzbar; Statusabfragen bei Versanddiensten sind optional und aus.

## 1. Ziel und Abgrenzung

**Ziel.** Der Nutzer sieht auf einen Blick, welche Teile eines Kundenauftrags bei fremden Firmen liegen, in welchem Stand sie sind und wann sie fällig werden. Jede Änderung ist nachvollziehbar (Verlauf). Es entsteht ein Modul-Teil im Rechnungsmodul `invoice`, am Kundenauftrag (Beleg „Auftragsbestätigung“).

**Bewusst nicht ERP:**

- keine Lagerhaltung, keine Bestände
- keine Einkaufsbuchhaltung; Kosten sind nur Information am Fremdauftrag, die Buchung bleibt Eingangsrechnung im DMS bzw. Ausgaben
- keine Bestellvorschläge, Stücklisten oder Mehrstufigkeit (Fremdauftrag unter Fremdauftrag)
- keine Lieferantenbewertung
- keine Kostenstellenrechnung
- keine automatischen Bestellungen; der Hub bestellt nie selbst

## 2. Struktur

Ein Fremdauftrag hängt an genau einem Kundenauftrag. Dazu entsteht parallel die Funktion „Auftrag ohne vorheriges Angebot“ (Karte E8C85C33); sie ist Voraussetzung für den Einstieg. Alles ist mandantengetrennt (`tenant_id`, fremde ID liefert 404). Zeitpunkte setzt die Datenbank-Uhr (`now()`), nie die Instanz.

| Objekt | Felder (Kern) | Hinweis |
| --- | --- | --- |
| Fremdauftrag | Kundenauftrag, Lieferant, Was (Text), bestellt am, zugesagt bis, Kosten (Dezimal) + Währung, Status, Revision | Kosten nie Gleitkomma; nur Information |
| Lieferant | vorhandener Kern-Kontakt mit Rolle „Lieferant“ | keine eigene Lieferantentabelle |
| Verlaufseintrag | Fremdauftrag, wer, wann, Statuswechsel (von, nach), Notiz, Quelle (Hand, Mail, Tracking) | nur anhängen, nie ändern |
| Tracking | Fremdauftrag, Dienst, Nummer, bestätigt (ja/nein), Link | Stufe 2 |
| Anhang | Verknüpfung Fremdauftrag zu DMS-Dokument (Mail, Lieferschein, Eingangsrechnung) | kein Dateiduplikat |

Die Einbettung zeigt Bild 1 (Kundenauftrag, Fremdaufträge, Lieferanten, DMS).

## 3. Status als Kanban-Spalten

Spalten: angefragt, bestellt, in Arbeit, geliefert, geprüft/abgerechnet. Nebenpfad: storniert (aus jeder Spalte erreichbar, Notiz Pflicht).

**Bedienung.** Karten sind ziehbar (Drag und Drop) und gleichwertig per Tastatur und Menü „Verschieben nach …“ bedienbar. Jeder Statuswechsel schreibt einen Verlaufseintrag.

| Wechsel | Regel |
| --- | --- |
| vorwärts (auch Spalten überspringen) | frei, Notiz optional |
| rückwärts | erlaubt, Notiz Pflicht |
| nach storniert | erlaubt, Notiz Pflicht |
| aus storniert | nur zurück nach „angefragt“, Notiz Pflicht |
| gleichzeitige Änderung | Revisionsprüfung; die zweite Änderung bekommt einen Konflikthinweis |

Bild 2 zeigt den Statusfluss.

## 4. Fälligkeit

Maßgeblich ist „zugesagt bis“. Ampel an der Karte:

| Farbe | Bedeutung |
| --- | --- |
| grün | mehr als 3 Tage bis zur Zusage |
| gelb | innerhalb von 3 Tagen |
| rot | Zusage überschritten |

Die Schwelle (3 Tage) ist je Mandant einstellbar. Erledigte Karten (geliefert, geprüft/abgerechnet, storniert) zeigen keine Ampel. Ohne Zusage-Datum gibt es keine Ampel, nur den Hinweis „Zusage fehlt“.

**Hinweis bei Überschreitung:** Badge an der Karte und Zähler „überfällig“ im Dashboard. Keine E-Mail je Ereignis. Vorschlag: höchstens eine tägliche Zusammenfassung, nur auf ausdrücklichen Wunsch (offene Entscheidung 6).

## 5. Pakettracking aus Mails

Grundlage ist der vorhandene DMS-Mail-Ingest (WP-D4: IMAP-Polling mit Lease, Idempotenz über Message-ID) und die Dokumenterkennung (WP-D7, Detektor „invoice“). Es gibt keinen zweiten IMAP-Client. Neu ist nur die Zuordnung zum Fremdauftrag.

**(a) Zuordnung Mail zu Fremdauftrag.** Hinweise: Absender gehört zu einem Kontakt mit Rolle „Lieferant“, und Bestell- oder Auftragsnummer steht in Betreff oder Text. Treffen beide zu, entsteht ein Vorschlag in der Prüf-Warteschlange; mit nur einem Hinweis ein schwächerer Vorschlag. Es wird nie still zugeordnet. Nach Bestätigung hängt die Mail als Anhang am Fremdauftrag und schreibt einen Verlaufseintrag.

**(b) Trackingnummern erkennen.** Je Versanddienst (DHL, DPD, UPS, GLS, Hermes, weitere) eine reine, testbare Funktion „Text rein, Kandidaten raus“ mit dem Muster des Dienstes (Länge, Präfix, ggf. Prüfziffer). Beispiele: UPS beginnt mit „1Z“; DHL-Paket und DPD haben reine Ziffernfolgen. Die Muster sind nicht eindeutig: eine 12- bis 14-stellige Zahl kann auch eine Rechnungs- oder Kundennummer sein. Deshalb werden Treffer nur als Vorschlag mit Warnhinweis „kann ein Fehltreffer sein“ gezeigt und erst nach Bestätigung gespeichert. Die Muster sind vor dem Bau gegen die Dokumentation der Dienste zu prüfen und mit erfundenen Fixtures zu testen.

**(c) Sendungsstatus.** Stufe 1: nur ein Link zum Versanddienst (öffentliche Verfolgungsseite). Keine Zugangsdaten, keine Kosten, kein Abruf durch den Hub. Stufe 2 (optional): Statusabfrage über die APIs der Dienste. Sie bräuchte Zugangsdaten je Dienst, kann Kosten und Abruflimits haben und wäre ein Abruf nach außen. Nach Projektregel nur mit ausdrücklicher Freigabe je Mandant (Opt-in, protokolliert, abschaltbar), standardmäßig aus, keine Telemetrie. Zugangsdaten nur verschlüsselt wie die Mail-Passwörter.

**(d) Statuswechsel aus Tracking.** „Versendet“ und „zugestellt“ füllen den Verlauf. Empfehlung: Bei „zugestellt“ wird das Verschieben nach „geliefert“ vorgeschlagen und vom Nutzer bestätigt; automatisch entsteht nur der Verlaufseintrag. Das Verschieben selbst bleibt Handarbeit (offene Entscheidung 2).

**(e) Eingangsrechnung.** Mails mit Rechnung des Lieferanten laufen in den DMS-Eingang und werden vom Detektor „invoice“ erkannt. Mit der Zuordnung (a) hängt das Dokument am Fremdauftrag. Die allgemeine Verknüpfung Dokument und Rechnungsmodul gehört zu WP-X1 (offen, Abhängigkeiten D5 und R3). Bis dahin genügt die vorhandene generische Link-Funktion des Kerns für „Dokument hängt am Fremdauftrag“; die Buchung als Eingangsrechnung bleibt Sache von X1 bzw. der Ausgaben. Die Kosten am Fremdauftrag bleiben reine Information; ein Abgleich mit der erkannten Rechnungssumme ist als Hinweis denkbar (offene Entscheidung 5).

Bild 3 zeigt den Ablauf von der Mail bis zum Verlauf.

## 6. Bildschirme

Drei Skizzen (Wireframes, keine Gestaltungsvorgabe):

- **Kanban-Ansicht:** alle Fremdaufträge in Spalten; Karte mit Lieferant, Was, Kundenauftrag-Nr., Fälligkeit mit Ampel und Tracking-Symbol; Filter nach Lieferant und überfällig.
- **Detail eines Fremdauftrags:** Zeitleiste des Verlaufs, Fälligkeit, Kosten, Tracking, angehängte Mails und Dokumente und, falls vorhanden, der Vorschlag „Mail zuordnen?“.
- **Block im Kundenauftrag:** „Fremdaufträge (2)“ mit Ampeln, Sprung zum Detail.

## 7. Aufwand und Schnitt

| Paket | Inhalt | Größe | Abhängig von |
| --- | --- | --- | --- |
| WP-FA1 (MVP, Stufe 1) | Fremdauftrag, Lieferantenrolle am Kontakt, Kanban mit Tastatur, Verlauf, Ampel, Block im Kundenauftrag, Dashboard-Zähler; Backend, Vertrag, UI, Tests (Mandant, zwei Instanzen) | M bis L | Kundenauftrag-Funktion (E8C85C33), F6 Rechnungs-UI |
| WP-FA2 (Stufe 2) | Mail-Zuordnung mit Vorschlägen, Trackingnummern je Dienst, Link zum Dienst, Anhänge und Eingangsrechnung am Fremdauftrag | M | FA1, D4 und D7 (fertig), X1 (Verknüpfung, teils offen) |
| WP-FA3 (Stufe 3, optional) | Statusabfrage über APIs, Opt-in je Mandant, Abrufintervall, Zugangsdaten | S bis M | FA2, Entscheidung 3 |

Größen sind grobe Schätzungen (S/M/L wie in der Roadmap), kein Termin. FA1 ist ohne Mail und ohne X1 nutzbar.

## 8. Offene Entscheidungen für den Nutzer

Jeweils zuerst die Empfehlung.

1. **Ampel-Schwelle.** Empfehlung: 3 Tage, je Mandant einstellbar. Alternative: feste 3 Tage.
2. **Verschieben bei Tracking.** Empfehlung: bei „zugestellt“ nur Vorschlag, sonst nur Verlaufseintrag. Alternative: automatisch verschieben.
3. **Statusabfrage über Versanddienst-APIs.** Empfehlung: vorerst nein; Stufe 1 (Link) genügt, FA3 zurückstellen. Alternative: ja, mit Opt-in.
4. **Lieferant.** Empfehlung: Rolle „Lieferant“ am Kontakt. Alternative: eigene Liste.
5. **Kosten mit Eingangsrechnung abgleichen.** Empfehlung: ja, nur als Hinweis bei Abweichung (FA2), ohne Buchung. Alternative: nein.
6. **Benachrichtigung bei überfällig.** Empfehlung: nur Badge und Dashboard-Zähler. Alternative: zusätzlich tägliche Zusammenfassung per Mail.
