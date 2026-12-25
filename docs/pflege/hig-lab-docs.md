# HIG-Prüfung LAB docs, Apple-App (Karte 8E3F34FB, f-6aa4ef5e, 25.12.2026)

Urteil: Block
Ziel zuerst: Befunde nach Schwere und Ungeprüftes liegen vor: ja. Die Oberfläche besteht die strenge Prüfung: nein (2 Blocker, 4 hohe, 6 mittlere Punkte, 3 Nits).

Nur geprüft, kein Produktcode geändert, nichts am Mac gebaut oder gestartet. Die Bilder stammen aus GitHub-Läufen der echten App im Simulator (iPhone 17e, iPad Air 11 Zoll, Apple Watch 42 mm) und auf einem gehosteten Mac, nicht von echten Geräten.

## Geprüfter Stand

- App-Repo `lab-hub-apple`, `main` 33d68c88 (Hülle aus APP-M0 plus App-Symbol). Sie liegt nicht in `lab-hub`.
- Oberflächen: Verbindung (Adresse prüfen) mit den Zuständen Start, leer abgeschickt, http abgelehnt, ungültig, gültig; Seitenleiste mit drei Einträgen; Watch-Startbild; Mac-Menüleiste.
- Belege: Branch `audit/hig-f-a3082e3a` (1868f68, Lauf 51672023774, aus dem abgebrochenen Vorlauf) und `audit/hig-f-6aa4ef5e` (7da307d, Lauf 51701277283, Nachlauf, ausgewertet). Beide nur für Belege, nie zusammenführen. Die Artefakte verfallen nach 3 Tagen.
- Bilder: `hig-lab-docs-bilder/befunde-1-iphone.png` (A, B), `befunde-2-ipad-mac.png` (C bis F), `befunde-3-mittel.png` (G, H).

## Befunde nach Schwere

### Blocker

**1. iPhone: Wer einmal „Zurück“ tippt, kommt nicht mehr zur Verbindung** (Bild A1, A2; H32, H25)
Die App startet auf der Seite „Verbindung“ mit Zurück-Pfeil. In der Liste danach reagiert keine der drei Zeilen, auch „Verbindung“ nicht; Wischen hilft nicht. Es bleibt nur ein Neustart der App.
Beleg: `iphone-measure.txt` „after tapping Verbindung: … address field shown=false“; `Sources/Docs/Shared/DocsRootView.swift`: Liste aus `Label` ohne Auswahl oder Navigationsziel.

**2. Text und Meldungen werden abgeschnitten oder verdeckt, nichts lässt sich scrollen** (Bild B1, B2; H18, H3, H2, H49)
- iPhone, größte Schrift, Tastatur offen: „Verbinde die A…“, „Adresse prü…“, „Ohne Vers…“. Die Fehlermeldung ist unlesbar.
- iPhone quer: Die Fehlermeldung liegt ganz hinter der Tastatur.
- iPad, größte Schrift: Die Meldung endet mit „im eigenen Netz…“.

Beleg: die Seite ist ein `VStack` ohne Scrollfläche (`DocsRootView.swift`); Wischen ändert nichts (`iphone-xxxl-4-after-swipe.png`).

### Hoch

**3. Grüne Meldung „Adresse ist gültig“ bleibt stehen, obwohl das Feld geändert wurde** (Bild C; H50, H49)
Im Feld steht „hub.example.org x y“, darunter weiter „gültig: https://hub.example.org“. Dasselbe gilt für alte Fehlermeldungen (aus dem Code geschlossen: das Ergebnis wird beim Tippen nicht zurückgesetzt).

**4. „Eingang“ und „Klärstapel“ sehen antippbar aus und tun nichts** (Bild D; H33, H45, H50)
Kein Hinweis, dass sie noch kommen oder erst nach der Anmeldung gehen. Am iPhone sind sie nur etwas grauer als „Verbindung“, am Mac tragen alle drei dieselbe blaue Markierung.

**5. Mac: Das Fenster lässt sich auf 200 × 240 zusammenziehen, dann ist nichts mehr lesbar** (Bild E; H2, H6)
Titel, Text, Feld und Knopf werden zu „d…“, „V…“, „Ac“, „…“. Es fehlt eine Mindestgröße. Nicht Blocker, weil man das Fenster selbst wieder größer ziehen kann.

**6. Das Adressfeld ist nur durch blassen Platzhaltertext benannt** (Bild F; H43, H12)
Keine Beschriftung; nach dem ersten Zeichen ist der Name weg. Der Platzhalter hat hell nur 1,72 : 1 (am Bild gemessen, iPhone und iPad; nötig wären 4,5 : 1). Ein Beispiel wie „hub.beispiel.de“ sieht man erst in der Fehlermeldung.

### Mittel

7. **„Adresse ist gültig“ verspricht mehr als geprüft wird** (H52, H50). Es wird nur die Schreibweise geprüft, der Hub wird nicht angesprochen; auch eine nicht vorhandene Adresse gilt als gültig. „Die Anmeldung kommt mit dem nächsten Schritt“ ist Planungssprache: man sucht einen Knopf „Weiter“, den es nicht gibt. (Code `HubAddress.swift`, Bild C)
8. **Dunkel: Das leere Eingabefeld ist kaum vom Hintergrund zu unterscheiden**, am Mac (Bild G) und am iPhone (nur mit erhöhtem Kontrast gesehen: schwarzes Feld auf fast schwarzem Grund), jeweils rund 1,1 : 1 (H9, H12).
9. **Überschrift ist der App-Name** „docs“, am iPad und Mac doppelt (Leiste und Seite). Was die Seite ist („Verbindung“), steht nirgends oben (H30, H1). (Bild D)
10. **Seitenleiste markiert die aktuelle Stelle nicht** (iPad, Mac; H32). (Bild D)
11. **Mac-Menü „Darstellung“ hat keinen Befehl zum Ein- und Ausblenden der Seitenleiste**, also auch kein Tastenkürzel (H6, H32). Beleg: `mac-menus.txt`.
12. **Watch sagt „Noch nicht verbunden“, aber nicht, was man tun soll** (Bild H; H45).

### Nits

13. iPhone: Beim Antippen des leeren Felds erscheint „Automatisch ausfüllen“ über dem Knopf „Adresse prüfen“; dem Feld fehlt die Angabe, dass es eine Web-Adresse ist (H42, H43).
14. Die Eingabetaste der Tastatur sagt nicht, dass sie prüft (H43).
15. „(http) … https“ ist Fachsprache (H53).

## Apples automatische Bedienbarkeits-Prüfung (Nachlauf, iPhone und iPad, nur hell)

Sie meldet „Text abgeschnitten“ bei größerer Schrift für Einleitung, Knopf, Meldung und die drei Listeneinträge; das stützt Befund 2. Am iPad meldet sie außerdem „Kontrast“ für die Einträge der Seitenleiste; am Bild habe ich das nicht nachgemessen, es ist kein eigener Befund. Die erste Prüfung der Verbindungsseite am iPad lief in eine Zeitüberschreitung.

## Verständlichkeit für eine neue Nutzerin

| Stelle | Weiß sie, was zu tun ist? | Grund | Bild |
|---|---|---|---|
| Start „Verbindung“ | Ja | ein Satz, ein Feld, ein Knopf | A1 |
| Liste am iPhone | Nein | keine Zeile reagiert | A2 |
| Nach „gültig“ | Nein | kein nächster Schritt | C |
| Eingang, Klärstapel | Nein | keine Reaktion, keine Erklärung | D |
| Watch | Teilweise | Zustand ja, Schritt nein | H |

Bedienelemente je Ansicht: Verbindung 3 (Feld, Knopf, Zurück bzw. Seitenleiste), Liste 3. Nichts überladen.

## HIG-Prüfung

Quellen zu jeder Nummer: `~/Development/orchestrator/.claude/skills/abnahme/references/hig.md`. Verstöße mit Link:

| # | Befund | Link |
|---|---|---|
| H1 | 9 | https://developer.apple.com/design/human-interface-guidelines/layout#Visual-hierarchy |
| H2 | 2, 5 | https://developer.apple.com/design/human-interface-guidelines/layout#Adaptability |
| H3 | 2 | https://developer.apple.com/design/human-interface-guidelines/layout#Guides-and-safe-areas |
| H6 | 5, 11 | https://developer.apple.com/design/human-interface-guidelines/designing-for-macos#Best-practices |
| H9 | 8 | https://developer.apple.com/design/human-interface-guidelines/dark-mode#Best-practices |
| H12 | 6, 8 | https://developer.apple.com/design/human-interface-guidelines/accessibility#Vision |
| H18 | 2 | https://developer.apple.com/design/human-interface-guidelines/typography#Supporting-Dynamic-Type |
| H25 | 1 | https://developer.apple.com/design/human-interface-guidelines/accessibility#Speech |
| H30 | 9 | https://developer.apple.com/design/human-interface-guidelines/toolbars#Best-practices |
| H32 | 1, 10, 11 | https://developer.apple.com/design/human-interface-guidelines/sidebars#Best-practices |
| H33 | 4 | https://developer.apple.com/design/human-interface-guidelines/menus#Labels |
| H42 | 13 | https://developer.apple.com/design/human-interface-guidelines/entering-data#Best-practices |
| H43 | 6, 13, 14 | https://developer.apple.com/design/human-interface-guidelines/text-fields#Best-practices |
| H45 | 4, 12 | https://developer.apple.com/design/human-interface-guidelines/writing#Best-practices |
| H49 | 2, 3 | https://developer.apple.com/design/human-interface-guidelines/writing#Best-practices |
| H50 | 3, 4, 7 | https://developer.apple.com/design/human-interface-guidelines/feedback#Best-practices |
| H52 | 7 | https://developer.apple.com/design/human-interface-guidelines/writing#Best-practices |
| H53 | 15 | https://developer.apple.com/design/human-interface-guidelines/inclusion#Welcoming-language |

Alle Zeilen:

| Stand | Nummern |
|---|---|
| Verstoß | H1, H2, H3, H6, H9, H12, H18, H25, H30, H32, H33, H42, H43, H45, H49, H50, H52, H53 |
| erfüllt | H4 (ein Feld, ein Knopf, oben erreichbar), H7, H10 (folgt dem System, kein Schalter), H11 (Farben als hell/dunkel-Paare), H13 (Nebenbefund zu Blau an toten Einträgen in 4), H14 (Meldungen mit Zeichen und Text), H16, H17, H19, H23, H24, H54, H57 |
| nicht prüfbar | H5 (iPad: nur Hochformat/Querformat, kein geteilter Bildschirm), H21 (Trefferflächen: Knopf iPhone 140 × 34 pt, über dem Minimum 28, unter den empfohlenen 44; Mac-Maße fehlen), H22 (Gedrückt-Zustand im Standbild nicht sichtbar), H26 (nur Tab-Fokus am Mac gesehen), H27 (Zeiger), H58 (Abfrage „lokales Netzwerk“ kommt erst beim ersten Verbinden, den es noch nicht gibt) |
| N/A | H31 (keine Tab-Leiste), H8 (keine Scrollfläche, siehe 2), H15 (nur Systemmaterial), H20 (keine Bilder in der Oberfläche), H28, H29 (kein Schalter, keine Segmentleiste), H34, H35, H36 (keine Liste mit Daten, Suche, Diagramme), H37–H41 (keine Dialoge), H44 (nichts Zerstörendes), H46, H47 (nichts lädt), H48 (keine vollen Listen), H51 (keine eigene Bewegung), H55 (keine Einführung), H56 (noch keine Anmeldung) |

Geprüft ohne Befund: Textkontraste der eigenen Farben (berechnet aus Farbwerten: hell 5,2 bis 17,3 : 1, dunkel 8,3 bis 17,0 : 1; Knopf hell 6,0, dunkel 5,2 : 1); erhöhter Kontrast am iPhone hell und dunkel (angesehen); Mac: Tab setzt den Fokus sichtbar ins Feld, Eingabetaste prüft, ⌘N öffnet ein zweites Fenster.

## Gegenprobe Linos Kritiken

Zutreffend: „Willkommensbildschirm wirkt unfertig“ (viel leere Fläche, Seite heißt links „Verbindung“, oben „docs“; Befund 9) und „sieht anklickbar aus, ist es nicht“ (Befund 4). Die übrigen betreffen Funktionen, die es in der Hülle nicht gibt.

## Ungeprüft

- Echte Geräte: nichts.
- VoiceOver, Sprachsteuerung, Bedienung nur mit Tastatur am iPad: nicht ausprobiert.
- Vision Pro, Apple TV: noch keine Apps. iPhone Duo (aufgeklappt) und iPad im geteilten Bildschirm: nicht angesehen.
- iPhone hell „leer abgeschickt“: kein brauchbares Bild (das Ausfüll-Menü lag über dem Knopf); am iPad, am Mac und bei erhöhtem Kontrast vorhanden.
- **iPad dunkel: gar nicht geprüft.** Die als „dunkel“ aufgenommenen Bilder sind hell (auch im Nachlauf 51701277283): Die Umschaltung aus dem Test griff im Simulator nicht.
- **iPhone dunkel: nur mit erhöhtem Kontrast** (Verbindungsseite mit allen Zuständen). Bei normalem Kontrast nichts; die Liste dunkel weder so noch so.
- Letzter Versuch mit richtig umgestelltem Simulator: Lauf 51713214366 (5275eec), gestartet 03:57, nicht ausgewertet (GitHub-Abfragelimit). Die Bilder liegen 3 Tage am Lauf (`shots-ios`, `*-dark3-*`).
- Watch mit größter Schrift: Ein Bild liegt vor, die Schrift ist darauf aber nicht gewachsen; also ungeprüft.
- Watch: die Komplikation gibt es noch nicht.
- Mac: „ungültig“ und „Meldung nach geänderter Eingabe“ ohne Bild (hell und dunkel).
- Mac: erhöhter Kontrast, große Schrift, Hilfe-Menü („docs-Hilfe“ nicht geöffnet), Fenster-Zustand nach Neustart.
- Zustände ladend, voll, ohne Rechte, Serverfehler: gibt es in der Hülle nicht. Ab APP-M1 neu prüfen.
- App-Symbol auf dem Home-Bildschirm (hell, dunkel, getönt).
