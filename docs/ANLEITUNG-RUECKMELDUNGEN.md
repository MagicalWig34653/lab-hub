# Anleitung: Rückmeldungen als Karten in Todolino

Angemeldete Personen schreiben dem Betreiber aus dem Hub heraus, auf Wunsch mit markiertem Bild der Seite. Jede Rückmeldung wird eine Karte in deinem Todolino. Ohne Verbindung gibt es im Hub keinen Knopf.

## Verbinden (nur Betreiber, etwa zwei Minuten)

1. Einmalig auf dem Server: `SECRET_KEY` muss gesetzt sein. Bei den mitgelieferten Installationen ist er es schon.
2. In Todolino ein eigenes Projekt anlegen, zum Beispiel „LAB hub Rückmeldungen“. So mischen sich die Karten nicht mit deinen Aufgaben, und du entscheidest für dieses Projekt getrennt, wer und welche KI-Programme es sehen.
3. Im Hub **Einstellungen > Rückmeldungen** öffnen.
4. Die Adresse deines Todolino eintragen, genau so, wie du es im Browser öffnest, zum Beispiel `https://todolino.example.org`. Ein zweiter Name oder die Adresse im eigenen Netz klappt nicht, wenn Todolino sich unter einer anderen öffentlichen Adresse kennt.
5. **Mit Todolino verbinden** drücken und dort den Zugriff erlauben. Der Hub fragt nur nach drei Rechten: Projekte sehen, Karten anlegen, Bilder anhängen.
6. Zurück im Hub das Projekt aus Schritt 2 wählen und **Projekt speichern**. Gibt es nur eines, ist es schon gewählt.

Ab jetzt steht oben auf jeder Seite **Rückmeldung geben** (am Handy als Sprechblase oben rechts).

## Was auf der Karte steht

- Text, Name, Seite (nur ein fester Seitenname wie „Mitglieder“) und Version. Gerät und Bildschirm nur, wenn die Person es nicht abschaltet.
- Das Bild, wenn die Person es nicht weglässt: genau das, was sie vor dem Senden sieht. Abgeschnittenes und Unkenntliches steht nicht in der Datei.
- Nie von selbst: Kunden, Beträge, Belegnummern, Titel, Dateinamen, Suchtexte, Firmenname, Adresse der Seite. **Auf dem Bild können Kundendaten trotzdem zu sehen sein.** Der Hub weist die Person darauf hin.

Der Hub speichert das Bild nicht. Wer eine Karte samt Bild loswerden will, löscht sie in Todolino.

## Wenn etwas nicht geht

| Anzeige unter Einstellungen > Rückmeldungen | Was zu tun ist |
|---|---|
| Die Verbindung ist abgelaufen | Neu verbinden; das Projekt bleibt gewählt, wenn es noch freigegeben ist |
| Todolino antwortet gerade nicht | Prüfen, ob Todolino läuft, dann **Erneut versuchen** |
| Todolino hat kein Projekt freigegeben | Projekt anlegen oder freigeben, Verbindung trennen, neu verbinden |
| „Unter dieser Adresse antwortet kein Todolino“ | Adresse prüfen (Schritt 4) |

Jede Person kann 10 Rückmeldungen und 30 Bilder je Stunde senden.

**Verbindung trennen** löscht die Schlüssel im Hub. Den Zugang selbst entfernst du zusätzlich in Todolino bei den verbundenen Programmen. Karten bleiben.

## Bilder in den Browsern

Der Hub zeichnet das Bild aus der Seite selbst. Der Browser fragt dafür nicht nach einer Erlaubnis. Die PDF-Vorschau eines Dokuments lässt sich so nicht abbilden; auf dem Bild steht dann ein beschriftetes Feld, und die Person kann ein eigenes Bildschirmfoto wählen oder einfügen.

Stand der Probe (02.01.2027): Chromium, Firefox und WebKit am Rechner (Testfassungen der Browser) sowie Safari im iPhone-Simulator (iOS 27.3) zeichnen die Seite richtig. Kleine Abweichungen: Firefox ohne Pfeile in Auswahlfeldern, Safari ohne Schatten. Nicht geprüft: Safari am Mac, ein echtes iPhone und die ausgelieferten Fassungen von Chrome und Edge.
