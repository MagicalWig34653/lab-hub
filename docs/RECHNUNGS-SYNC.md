# Rechnungsabgleich zwischen App und Hub

WP-R4 Teil 1 beschreibt den Vertragsentwurf `invoice-sync/v1`. F-09 und F-10 legen den Ablauf fest. Die App verbindet sich nach Eingabe der Hub-Adresse und Anmeldung direkt mit dem Hub. Nach der geprüften Übernahme gleicht allein der Hub diese Daten ab. Dieser Vertrag ist die Grundlage für die folgenden Arbeitspakete. Die Nachrichten sind noch nicht über die Hub-API verfügbar.

## 1. Version, Anmeldung und Mandant

- Das Manifest trägt `protocol: "invoice-sync/v1"`. Die App fragt die unterstützten Versionen vor dem Übertragen ab. Ohne gemeinsame Version gibt es einen Abbruch ohne Schreibzugriff. Unbekannte Felder und Werte im v1-Manifest werden abgelehnt. Neue Felder benötigen einen zuvor ausgehandelten Vertrag. Die Hauptversion der Hub-HTTP-API ist davon unabhängig.
- AB1 liefert einen widerrufbaren, auf das Rechnungsmodul begrenzten Gerätezugang. Die Anmeldung und die serverseitige Berechtigungsprüfung bestimmen den Zielmandanten. `tenant_id` im Manifest ist die vom Hub gelieferte Ziel-ID und muss dazu passen. Der Wert verleiht keinen Zugriff. Alle Lauf-IDs, Quelldatensätze, Anhänge, Serien und Cursor sind an den berechtigten Mandanten gebunden. Der Hub bestätigt für fremde IDs auch bei gleichem Hash keinen Bestand.
- Die v1-Nachrichten verwenden JSON in UTF-8. UUIDs stehen in kanonischer Form mit Kleinbuchstaben. Optionale Werte werden weggelassen. Geld und Mengen werden als Dezimal-Strings mit Punkt und bis zu vier Nachkommastellen übertragen, ohne Exponent oder Tausendertrennzeichen. Belegdaten sind Kalendertage (`YYYY-MM-DD`), Zeitstempel UTC (`YYYY-MM-DDTHH:mm:ss[.ffffff]Z`). Der Server prüft auch tatsächlich gültige Kalendertage und Zeitstempel.

## 2. Manifest der Erstübertragung

Das [JSON-Schema](../contracts/invoice-sync/v1/manifest.schema.json) beschreibt das Manifest pro Mandant. Die [synthetischen Beispiele](../contracts/invoice-sync/v1/examples/) verwenden dieselbe Quell-ID, Nummer und Serie in zwei verschiedenen Zielmandanten.

| Feld | Bedeutung |
| --- | --- |
| `snapshot_id` | UUID eines eingefrorenen App-Bestands. Dieselbe UUID bezeichnet bei Wiederholung exakt dasselbe Manifest. Bei Änderungen erzeugt die App einen neuen Stand. |
| `series[]` | Serien mit stabiler `source_id`, Name, Nummernformat, Zählerbereich und Liste der zuletzt vergebenen Werte pro Zeitraum. Die Quell-ID kann einer vorhandenen Hub-Serie fachlich zugeordnet oder mit einer neuen Hub-Serie verbunden werden. Die Zuordnung darf bei Wiederholung nicht wechseln. |
| `documents[]` | Belege mit `origin_ref = legacy:<uuid>`, Art, Status, Belegdatum, Währung, Preis- und Rundungsmodus, Positionen, Zusatzkosten, gespeicherten Summen und Anhangsverweisen. Positionen und Zusatzkosten stehen in Dokumentreihenfolge. Textpositionen haben keine Mengen oder Preise. |
| `documents[].totals` | Netto, Steuer, Brutto, Belegrabatt und Summen je Steuersatz in aufsteigender numerischer Reihenfolge. Die Werte eines finalen oder stornierten Belegs sind der gespeicherte Stand aus der App. |
| `documents[].attachments[]` | Rolle (`attachment` oder `final_pdf`), SHA-256 der Originalbytes als 64 kleine Hex-Zeichen, Bytezahl, Medientyp und ursprünglicher Dateiname zur Anzeige. Die App überträgt die Bytes getrennt vom Manifest. |

Für finale und stornierte Belege sind die Quellserie, die ausgegebene Nummer, der tatsächlich verwendete Zählerwert, die Finalisierungszeit und die eingefrorenen Absender- und Empfängerdaten erforderlich. Der Hub übernimmt diesen fachlichen Stand samt Summen, Zeitstempeln und vorhandenen Original-PDFs unverändert. Er ruft dafür weder den normalen Finalisieren- noch den Render-Weg auf. Je Beleg kann höchstens ein Anhang die Rolle `final_pdf` tragen. Für einen historischen Beleg ohne vorhandenes Original-PDF weist der Bericht die Lücke ausdrücklich aus. Ein deklariertes PDF muss bytegetreu vorliegen. Ein Entwurf hat keine amtliche Nummer oder Finalisierungszeit und kann nach der Übernahme im Hub normal bearbeitet werden.

Für Zähler ist `last_value` eine nichtnegative Ganzzahl als String im Int64-Bereich. Ein Beleg mit Nummer hat einen positiven `counter_value`. Bei `continuous` lautet `period` auf `all`, bei `per_year` auf `YYYY` und bei `per_month` auf `YYYY-MM`. Es gibt pro Serie und Zeitraum genau einen angegebenen Zählerstand. Die übertragene Untergrenze ist das Maximum aus dem App-Zählerstand und den Zählerwerten aller zugeordneten historischen Belege dieses Zeitraums. Der Hub ermittelt den Zeitraum nach dem Belegdatum (WP-R2). Widerspricht das dem Quellzeitraum oder passt ein Format nicht zum Hub-Zählerbereich, meldet der Probelauf einen blockierenden Konflikt. Die Nummer wird nie aus dem Zählerstand rekonstruiert.

Für Anhänge prüft der Hub Größe und SHA-256 der vollständig empfangenen Bytes. `final_pdf` verlangt zusätzlich einen PDF-Medientyp und eine Prüfung des Formats. Der Dateiname ist reine Anzeige und weder Speicherpfad noch Deduplizierungsschlüssel. Die Übernahme verweist je Mandant auf die vorhandenen bzw. registrierten `files`-Einträge. Optional kann im späteren Import-WP auch ein DMS-Dokument verknüpft werden. Layoutdaten sind ein Erweiterungspunkt für R6e. Der Vertrag legt hierfür noch keine Datenform fest.

Das Schema prüft die Struktur. Der Server prüft zusätzlich die Eindeutigkeit von Serien, Perioden und `origin_ref`, gültige Datumswerte und Größen, die Zugehörigkeit referenzierter IDs, Zählergrenzen, Format und Zählerbereich einer Serie sowie die tatsächlichen Anhangsbytes. Unbekannte oder nicht verlustfrei abbildbare Felder der App werden beim späteren Adapter-Abgleich sichtbar gemacht.

## 3. Probelauf, Übernahme und Beleg

Die folgenden Nachrichten beschreiben den Ablauf. Konkrete HTTP-Pfade, Größenlimits, Zwischenspeicherung und Fehlercodes werden mit der Implementierung in OpenAPI festgeschrieben.

| Schritt | App → Hub | Hub → App |
| --- | --- | --- |
| Probelauf | Versionskennung und Manifest | Lauf-ID, Manifest-Prüfsumme, Ablaufzeit, Liste fehlender Blobs, geplante Zuordnungen und vorläufiger Bericht |
| Anhänge | Lauf-ID, SHA-256 und Originalbytes für benötigte Blobs | Bestätigung nach Hash- und Größenprüfung, sonst Fehler; gleiche gültige Bytes dürfen erneut gesendet werden |
| Prüfung | Lauf-ID | Vollständiger Bericht mit Bestätigungsvoraussetzungen |
| Übernahme | Lauf-ID, Manifest-Prüfsumme und Idempotenzschlüssel | Dauerhafter Abschlussbeleg oder Konflikt mit neuem Prüfbedarf |
| Wiederaufnahme | Lauf-ID bzw. Snapshot-ID im eigenen Mandanten | Stand des Laufs oder derselbe Abschlussbeleg bei bereits bestätigter Übernahme |

Der Prüfbericht ist an eine `run_id` und `snapshot_id` gebunden. Er enthält `can_commit` (wahr erst nach Prüfung aller deklarierten Anhänge und ohne blockierende Meldung), die Zählungen `new`, `unchanged` und `blocked`, geplante `series_mappings` von Quell- zu Hub-Serie und die Liste `issues`. Jede Meldung enthält `severity` (`warning` oder `blocking`), `code` und, wo vorhanden, `origin_ref` und `field`. Die Gegenüberstellung `counter_plan` enthält je zugeordnetem Schlüssel Quellserie, Hub-Serie, Zeitraum, aktuellen Hub-Stand, Quelluntergrenze und neuen Stand.

Der Probelauf schreibt keine fachlichen Belege, Zähler, Archiveinträge oder fachlichen Datei-Verweise. Ein temporärer Anhang ist nur im berechtigten Lauf verwendbar. Ablaufzeiten richten sich nach der Datenbankuhr. Fehlende deklarierte Bytes, falsche Prüfsummen, inkompatible Serien und kollidierende Belegnummern blockieren die Übernahme. Eine Summenabweichung eines historischen Belegs erscheint als `totals_mismatch` samt gespeichertem und errechnetem Wert. Sie verändert die gespeicherten Werte nicht. Bei fehlendem Original-PDF weist der Bericht auf die Lücke hin, damit die App die automatische Umschaltung anhalten kann. Betriebslogs enthalten weder Belegdaten noch Anhänge.

Zum Bestätigen bindet der Hub den Bericht an Mandant und unverändertes Manifest, über SHA-256 der exakt empfangenen Manifest-Bytes. Der Hub prüft Berechtigung und fachliche Bedingungen beim Schreiben erneut. Hat sich ein relevanter Stand seit der Prüfung geändert, fordert er eine erneute Prüfung mit aktualisiertem Bericht. Belege, fachliche Dateiverweise, Zuordnungen und Zählerübernahme werden je Mandant atomar sichtbar. Der Hub hebt Zähler je Schlüssel auf `max(Hub, Untergrenze)` an und protokolliert die tatsächlichen Anhebungen im selben Commit. Gleichzeitige Finalisierungen müssen mit der Zählerübernahme serialisiert werden. Der Abschlussbeleg enthält Snapshot-ID, Manifest-Prüfsumme, Anzahl und Zuordnung der übernommenen Belege, gesicherte Anhangs-Hashes, den bestätigten Zählerstand und offene Warnungen. Erst der dauerhafte Beleg bestätigt den Commit.

## 4. Wiederholung, Konflikte und Löschung

- Die fachliche Identität ist `(tenant_id, origin_ref)`. Eine Wiederholung desselben Quellbelegs mit denselben fachlichen Feldern und Anhangs-Hashes liefert dieselbe Hub-ID. Der Vergleich bezieht sich auf den übernommenen Quellstand, damit spätere Änderungen eines Hub-Entwurfs unangetastet bleiben. Unterschiede in JSON-Feldreihenfolge zählen dabei nicht. Positionen und Zusatzkosten werden in ihrer Reihenfolge verglichen. Ein erneuter Versuch mit neuem Lauf oder Idempotenzschlüssel bleibt fachlich idempotent.
- Eine bereits verwendete Snapshot-ID mit verändertem Manifest wird als Konflikt zurückgewiesen. Weicht der neue Quellstand vom bereits übernommenen Quellstand ab oder ist dieselbe Nummer in der zugeordneten Serie durch eine andere Herkunft belegt, wird der Fall im Bericht angezeigt. Der Hub überschreibt keinen Beleg und vergibt keine Ersatznummer. Vorhandene Belege ohne zugeordnete Herkunft bleiben eigenständig. Ein Konflikt blockiert die Übernahme des betroffenen Mandanten.
- Beim späteren laufenden Abgleich verwendet der Hub pro Objekt eine Revision. Auf einen Änderungswunsch sendet die App die zuletzt gelesene Revision mit `If-Match`. Bei Konflikt erhält sie `412` und lädt den Hub-Stand nach. Bei Entwürfen entscheidet die Person über die Auflösung, insbesondere bei Beträgen. Für finale Belege bleiben nur die fachlichen Korrekturwege wie Gutschriften verfügbar.
- Ein späterer Änderungs-Feed liefert pro Mandant geordnete Einträge und einen opaken Cursor. Ein Eintrag trägt Art, Hub-ID, Revision und Operation (`upsert` mit Nutzdaten oder `delete` als Löschmarker). Zeitstempel dienen der Anzeige, der Cursor der lückenlosen Fortsetzung. Die App speichert Daten und nächsten Cursor gemeinsam und verarbeitet wiederholte Einträge anhand der Revision. Ist der Cursor abgelaufen, braucht es einen neuen Ausgangsstand. Löschmarker gelten nur für löschbare Objekte. Fehlende Einträge in einem Snapshot lösen keine Löschung aus.

## 5. Wechsel von iCloud zum Hub

1. App sichern, Zielmandant und Hub-Verbindung prüfen. Vor dem Einfrieren des Bestands iCloud vollständig abgleichen. Schreibzugriffe auf den Rechnungsbestand aller beteiligten Geräte während des Wechsels anhalten.
2. Manifest und Anhänge direkt an den Hub übertragen. Die App wertet den Bericht aus und hält den Wechsel bei fehlenden Kopien oder ungelösten Konflikten an. Der Wechsel wartet auf die bestätigte vollständige Übernahme.
3. Abschlussbeleg aus dem Hub lesen und mit dem eingefrorenen Bestand abgleichen. Zu prüfen sind Belegzuordnungen, Original-PDF-Hashes, Zählerstände und offene Warnungen. Bei Verbindungsverlust den Status wieder abfragen. Bis zur Klärung bleibt der Bestand für den Wechsel eingefroren.
4. Erst danach iCloud für diese Rechnungsdaten auf allen beteiligten Geräten abschalten und die App im Hub-Modus freigeben. Falls ein Gerät noch über iCloud schreiben kann, bleibt der Wechsel stehen. Im Hub-Modus erfolgt Finalisieren nur online mit zentraler Nummernvergabe. Ein Rückwechsel ist eine eigene geprüfte Migration; iCloud-Schreibzugriff wird nach einem Hub-Commit nie automatisch wieder eingeschaltet.

## Annahmen vor der App-Anbindung

- V1 nimmt stabile Quell-UUIDs je App-Bestand sowie die oben beschriebenen Hub-kompatiblen Arten, Zeitstempel, Zahlen und Nummernkreise an. Die Adapter-Zuordnung für reale Altstände und nicht abbildbare Belegdaten ist mit synthetischen Beispielen der App zu bestätigen. Fällt ein erforderlicher Wert im Altbestand aus, braucht es einen sichtbaren Konflikt oder eine dokumentierte Vertragserweiterung.
- Kontaktdaten finaler Belege werden als Momentaufnahme übergeben. Live-Kontakte, Artikelstamm, Zahlungen und Verknüpfungen brauchen vor einem vollständigen Bestandswechsel einen abgestimmten Vertrag. Das Beispiel prüft den Belegkern und belegt noch keine Übernahme aller App-Daten.
- Die App muss an der sicheren Umschaltreihenfolge mitwirken. Wie alle Geräte einen vollständigen iCloud-Abgleich und den Schreibstopp bestätigen, ist ohne App-Abgleich offen. Bis das geprüft ist, darf ein bestandserhaltender Wechsel weder behauptet noch automatisch freigegeben werden.
