# Inventar: Entwurf Artikelseite (Karte 3749F9ED, f-0587b39b)

## Wie die Bilder entstanden sind

Wegwerf-Prototyp aus den echten Bausteinen der PWA gegen das Mock-Backend (kein Server, erfundene Daten), außerhalb des Repos. Ein Playwright-Durchlauf je Gerät (390, 820, 1280 px) und Farbschema hat in der Oberfläche gesucht, angelegt, geändert, gelöscht, Artikel (einen davon zweimal) in ein Angebot eingefügt, das Angebot gespeichert und aus dem Einfügen-Fenster heraus einen neuen Artikel angelegt und eingefügt: 6 von 6 grün, 0 ernste Befunde von axe, kein seitliches Überlaufen (Stand 30.12.2026). Das ist **kein** Test des späteren Baus und lief nicht gegen das echte Backend. Die Artikel außer „Lektorat“ wurden als Testdaten direkt über die Mock-Schnittstelle angelegt.

## Zustand | Bild

`<S>` = `hell` oder `dunkel`.

| Zustand | Handy | Tablet | Rechner |
|---|---|---|---|
| Liste, Suche | A-handy-`<S>` (1, 2) | B-tablet-`<S>` (1, 2) | C-rechner-`<S>` (1, 2) |
| Anlegen, ändern, löschen | A (3 bis 5) | B (3 bis 5) | C (3 bis 5) |
| Im Beleg einfügen, im Angebot | A (6, 7) | B (6, 7) | C (6, 7) |
| Leer (Liste, Einfügen) | D | E | F |
| Ladend (Liste, Artikel, Einfügen) | D | E | F |
| Fehler (Liste, Artikel, Einfügen, Eingabe fehlt, Nummer vergeben, Speichern scheitert) | D | E | F |
| Einfügen: leer mit und ohne Recht, alle abgeschaltet, neuer Artikel im Fenster | D | E | F |
| Mehrere Artikel eingefügt („2× im Beleg“) | A (6) | B (6) | C (6) |
| Kein Treffer, Löschen nicht möglich, ohne Recht, gelöscht, gespeichert | D | E | F |

## Kartenpunkte: Soll und Stand im Entwurf

| Kriterium | Beleg |
|---|---|
| Artikel beim Schreiben in einen Beleg einfügen | A/B/C, Bild 6 und 7 |
| Übernommene Artikel stehen in der Liste | Die Liste zeigt alle Artikel der Firma; die Übernahme schreibt in dieselbe Liste. Mit einer echten Übernahme erst im Bau geprüft |
| Andere Firma sieht die Artikel nicht | Bau: Test (der Server filtert je Firma) |
| Anlegen, ändern, löschen in Oberfläche und über MCP | Oberfläche: A/B/C, Bild 3 bis 5. MCP fehlt heute; geplant: `invoice_list_items`, `invoice_get_item`, `invoice_create_item`, `invoice_update_item`, `invoice_delete_item` |
| Hinweise „noch keine Seite“ entfernen | Bau: Übernahme-Seite und `docs/ANLEITUNG-SWARM-START.md` |

## Für den Bau (nicht im Entwurf gelöst)

- Server-Suche deckt Name und Artikelnummer ab, nicht die Beschreibung; die Liste ist begrenzt und braucht den vorhandenen Hinweis „Es gibt weitere“.
- Vor dem Verlassen eines geänderten Formulars nachfragen (`LeaveGuard`), Speichern mit Fortschritt im Knopf, Feldfehler des Servers am Feld (z. B. Nummer schon vergeben).
- Umrechnung brutto nach netto mit dezimaler Rechnung (der Prototyp rechnet mit Gleitkomma); Rundung auf 4 Stellen kann in Einzelfällen 1 Cent Abweichung zum Bruttopreis ergeben.
- „Zurück zur Auswahl“ fragt bei getippten Eingaben nach.
- Lagerfelder werden nicht angezeigt und beim Speichern nicht verändert (Lagerführung kommt später). Fremde Einheiten aus der Übernahme bleiben wählbar.
- Die Zählung „n× im Beleg“ zählt Positionen mit Verweis auf den Artikel, nicht die Menge.
- Gutschrift- und Lieferschein-Editor sowie Englisch prüfen.

## HIG-Selbstprüfung des Entwurfs (nicht die unabhängige Abnahme)

| Punkte | Stand |
|---|---|
| H1, H2, H4, H6, H7, H9, H11, H13, H14, H16, H17, H19, H23, H24, H30, H32, H34, H35, H38, H39, H42, H43, H45, H46, H48, H49, H50, H52, H53 | erfüllt (Bilder A bis F; Kontrast H12 über axe) |
| H12, H21 | erfüllt: axe ohne ernste Befunde; Knöpfe 40 px hoch, Zeilen am Handy 56 px |
| H3, H5 | Vorhandene Hülle übernommen; Tablet zeigt das Menü hinter „Menü“, sichere Bereiche erst am Gerät prüfbar |
| H8, H18, H20, H22, H25, H26, H27, H51 | N/A (Standbild), an der gebauten Oberfläche prüfen |
| H37 | offen für den Bau: Rückfrage beim Verlassen der Artikelseite; auch „Zurück zur Auswahl“ im Einfügen-Fenster verwirft im Prototyp Getipptes ohne Rückfrage |
| H42, H45, H50 im Einzelnen | USt ist Pflichtfeld mit Meldung am Feld; leeres Einfügen-Fenster führt weiter (neuer Artikel oder selbst schreiben); je Artikel „n× im Beleg“, „Nummer vergeben“ und „Nicht gespeichert“ mit Meldung (D bis F) |
| H44 | Löschen ist nicht rückgängig zu machen und wird vorher so angekündigt |
| H10, H15, H28, H29, H31, H33, H36, H40, H41, H47, H54 bis H58 | N/A: auf diesen Seiten gibt es das nicht (kein eigener Schalter für Hell/Dunkel, kein Glas, keine Tabs, Diagramme, Menüs, langen Vorgänge, Einstieg oder Berechtigungsabfrage) |
