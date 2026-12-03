# Bilder Hell/Dunkel (WP-ST4, AK-ST4-3)

Je Zustand vier Bilder: `<name>-light.png`, `<name>-dark.png` (1280 × 800 px) und `<name>-handy-light.png`, `<name>-handy-dark.png` (390 × 844 px). Erzeugt vom Mock mit der Produktions-CSP (`mock/csp.ts`, abgeglichen mit `PWAStaticMiddleware`), ohne Wahl auf der Seite „Darstellung“: Hell oder Dunkel kommt allein aus der Systemeinstellung (`prefers-color-scheme`), die Bilder zeigen also den Standard. Nur erfundene Daten.

Erzeugen (aus `pwa/`):

```
VITE_MOCK=1 npm run build
SCREENSHOT_DIR=../docs/screenshots/st4 npx playwright test -c playwright.mock.config.ts e2e-mock/theme-screenshots.spec.ts e2e-mock/theme-evidence.spec.ts
```

## Kontrast

axe-Regel `color-contrast` (WCAG AA) auf jeder Seite der Tabelle „Bilder“: 0 Befunde in allen vier Läufen, Ergebnis je Seite in `kontrast-light.json`, `kontrast-dark.json`, `kontrast-handy-light.json`, `kontrast-handy-dark.json` (Lauf vom 03.12.2026 auf dem Stand dieses Inventars). Der Lauf schlägt fehl, sobald ein Befund auftaucht. Zusätzlich prüfen `e2e-mock/appearance.spec.ts` AK-ST4-3 (1280 px, Akzent Blau und Bernstein, manuell Hell/Dunkel) und AK-ST4-3 390 px (System hell/dunkel) alle axe-Regeln der Stufen serious/critical auf sechs Kernseiten.

## Bilder

| Zustand | Bild | Pfad | Hier prüfen |
| --- | --- | --- | --- |
| Anmeldung | anmeldung-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/anmeldung-dark.png | Karte, Passkey-Knopf und Sprachwahl in beiden Farben lesbar; das Auswahlfeld „Sprache“ ist dunkel auf dunklem Grund. |
| Übersicht (Start) | uebersicht-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/uebersicht-dark.png | Seitenleiste, Kopfzeile und Kennzahlkarten folgen dem Schema; der aktive Eintrag „Start“ ist in Dunkel blau getönt, nicht hellblau. |
| Dokumente | dokumente-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/dokumente-dark.png | Filterfelder, Zeitraum-Umschalter und Tabelle (Handy: Karten statt Tabelle, „überfällig“ rot); native Auswahlfelder übernehmen das Farbschema (`color-scheme`). |
| Eingang | eingang-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/eingang-dark.png | Überfällige Fälligkeit rot und lesbar, Vorschlagsknöpfe „Annehmen/Ablehnen/Ändern“ unterscheidbar. |
| Profil | profil-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/profil-dark.png | Beschriftungen gedämpft, Werte kräftig, in beiden Farben lesbar. |
| Darstellung | darstellung-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/darstellung-dark.png | „System“ ist gewählt (kein gespeicherter Wert); die Farbfelder der Akzente haben in Dunkel einen sichtbaren Ring. |

## Belege mit Bildunterschrift (Abnahme f-b8be906a)

Jedes Bild trägt Titel, nummerierte Teilbilder und eine Zeile „Hier prüfen“ im Bild selbst; rot umrandet ist die Stelle, um die es geht (nur für das Bild aufgelegt). Erzeugt von `e2e-mock/theme-evidence.spec.ts`, der Lauf prüft dabei Klasse `.dark` und `aria-checked`.

| Zustand | Bild | Hier prüfen |
| --- | --- | --- |
| Vor dem App-Start, Gerät dunkel, 390 px | beleg-vor-app-start-handy.png | Bild 2 (erster Moment, nur `theme-init.js` gelaufen) ist schon dunkel wie Bild 3 (App fertig). Bild 1 und 2 sind nachgestellt (App-Skripte angehalten), Bild 1 zusätzlich ohne `theme-init.js`, also weiß (das Aufblitzen). Ersetzt die vier einfarbigen `vor-app-start-*.png`. |
| Vor dem App-Start, Gerät dunkel, 1280 px | beleg-vor-app-start.png | wie oben, Desktop (untereinander, volle Breite) |
| Vor dem App-Start, Gerät hell, „Dunkel“ gewählt, 390 px | beleg-vor-app-start-wahl-dunkel-handy.png | Gespeicherte Wahl gegen das System wirkt schon im ersten Moment. |
| Wahl „Hell“ bleibt, Gerät dunkel, 390 px | beleg-wahl-hell-bleibt-handy.png | 1 System, 2 „Hell“ angetippt, 3 nach Neuladen weiter „Hell“ gewählt und hell. |
| Wahl „Hell“ bleibt, Gerät dunkel, 1280 px | beleg-wahl-hell-bleibt.png | wie oben, Desktop (untereinander) |
| Wahl „Dunkel“ bleibt, Gerät hell, 390 px | beleg-wahl-dunkel-bleibt-handy.png | 1 System, 2 „Dunkel“ angetippt, 3 nach Neuladen weiter „Dunkel“ gewählt und dunkel. |
| Wahl „Dunkel“ bleibt, Gerät hell, 1280 px | beleg-wahl-dunkel-bleibt.png | wie oben, Desktop (untereinander) |
| Handy-Weg zur Darstellung, hell | beleg-handy-weg-light.png | Mit Modul „Dokumente“: ☰ → Knopf „Einstellungen“ (bleibt auf der Seite, zeigt die Liste) → „Darstellung“ → Hell/Dunkel. „Einstellungen“ steht im Menü nur einmal; früher führte der Knopf zu „Profil“ ohne Weg weiter (Abnahme f-b8be906a Runde 2, B3). Das Paletten-Symbol der Kopfzeile ist auf dem Handy ausgeblendet. |
| Handy-Weg zur Darstellung, dunkel | beleg-handy-weg-dark.png | wie oben, dunkel |

Angesehen am 03.12.2026: alle neun `beleg-*.png`, anmeldung-dark, anmeldung-handy-light, uebersicht-dark, uebersicht-handy-light, dokumente-light, dokumente-handy-dark, eingang-dark, profil-handy-dark, darstellung-handy-dark; keine Auffälligkeit.
