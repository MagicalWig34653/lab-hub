# Bilder Hell/Dunkel (WP-ST4, AK-ST4-3)

Je Zustand vier Bilder: `<name>-light.png`, `<name>-dark.png` (1280 × 800 px) und `<name>-handy-light.png`, `<name>-handy-dark.png` (390 × 844 px). Erzeugt vom Mock mit der Produktions-CSP (`mock/csp.ts`, abgeglichen mit `PWAStaticMiddleware`), ohne Wahl auf der Seite „Darstellung“: Hell oder Dunkel kommt allein aus der Systemeinstellung (`prefers-color-scheme`), die Bilder zeigen also den Standard. Nur erfundene Daten.

Erzeugen (aus `pwa/`):

```
VITE_MOCK=1 npm run build
SCREENSHOT_DIR=../docs/screenshots/st4 npx playwright test -c playwright.mock.config.ts e2e-mock/theme-screenshots.spec.ts
```

## Kontrast

axe-Regel `color-contrast` (WCAG AA) auf jedem Bild außer „vor App-Start“: 0 Befunde in allen vier Läufen, Ergebnis je Seite in `kontrast-light.json`, `kontrast-dark.json`, `kontrast-handy-light.json`, `kontrast-handy-dark.json` (Lauf vom 03.12.2026 auf dem Stand dieses Inventars). Der Lauf schlägt fehl, sobald ein Befund auftaucht. Zusätzlich prüfen `e2e-mock/appearance.spec.ts` AK-ST4-3 (1280 px, Akzent Blau und Bernstein, manuell Hell/Dunkel) und AK-ST4-3 390 px (System hell/dunkel) alle axe-Regeln der Stufen serious/critical auf sechs Kernseiten.

## Bilder

| Zustand | Bild | Pfad | Hier prüfen |
| --- | --- | --- | --- |
| Vor dem App-Start | vor-app-start-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/vor-app-start-dark.png | Nur `theme-init.js` und die Styles sind geladen, die App-Skripte sind gesperrt. Dunkel ist die Fläche schon dunkel (#09090b), hell weiß: kein Aufblitzen der falschen Farbe (AK-ST4-2). |
| Anmeldung | anmeldung-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/anmeldung-dark.png | Karte, Passkey-Knopf und Sprachwahl in beiden Farben lesbar; das Auswahlfeld „Sprache“ ist dunkel auf dunklem Grund. |
| Übersicht (Start) | uebersicht-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/uebersicht-dark.png | Seitenleiste, Kopfzeile und Kennzahlkarten folgen dem Schema; der aktive Eintrag „Start“ ist in Dunkel blau getönt, nicht hellblau. |
| Dokumente | dokumente-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/dokumente-dark.png | Filterfelder, Zeitraum-Umschalter und Tabelle (Handy: Karten statt Tabelle, „überfällig“ rot); native Auswahlfelder übernehmen das Farbschema (`color-scheme`). |
| Eingang | eingang-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/eingang-dark.png | Überfällige Fälligkeit rot und lesbar, Vorschlagsknöpfe „Annehmen/Ablehnen/Ändern“ unterscheidbar. |
| Profil | profil-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/profil-dark.png | Beschriftungen gedämpft, Werte kräftig, in beiden Farben lesbar. |
| Darstellung | darstellung-light.png (dazu -dark, -handy-light, -handy-dark) | docs/screenshots/st4/darstellung-dark.png | „System“ ist gewählt (kein gespeicherter Wert); die Farbfelder der Akzente haben in Dunkel einen sichtbaren Ring. |

Angesehen am 03.12.2026: vor-app-start-dark, anmeldung-dark, anmeldung-handy-light, uebersicht-dark, uebersicht-handy-light, dokumente-light, dokumente-handy-dark, eingang-dark, profil-handy-dark, darstellung-handy-dark; keine Auffälligkeit.
