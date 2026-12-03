# WP-ST4: PWA Hell/Dunkel (Nachtrag)

Stand 03.12.2026, Branch `t3/pwa-system-theme-toggle` ab `df8e907`. Kein Deploy.

## Ausgangslage

Die Kartenbeschreibung („`.dark` definiert, kein Code setzt die Klasse“) stammt aus dem Abgleich vom 25.11.2026 (`docs/ARCHITEKTUR-ABGLEICH-TIMETRACK.md`). Seit WP-ST7 (488f6f6) setzen `static/theme-init.js` und `lib/theme/theme.svelte.ts` die Klasse; Standard System, Wahl je Gerät unter `/settings/appearance`. Offen waren drei Lücken:

1. Die Mock-E2E liefen ohne CSP; „CSP-verträglich“ (AK-ST4-2) war nicht getestet.
2. `meta[name=theme-color]` blieb bis zum App-Start weiß: auf dunklen Handys blitzte die Statusleiste hell.
3. Bilder nur in 1440 px (Redesign), keine Kontrastprüfung je Bild bei 390 px.

## Umgesetzt

- `pwa/mock/csp.ts`: dieselbe CSP wie `PWAStaticMiddleware` (Hash des Inline-Start-Skripts, kein `unsafe-inline` für Skripte); `mock/server.ts` sendet sie an alle PWA-Antworten. `mock/csp.test.ts` vergleicht die Direktiven mit der Swift-Quelle.
- `static/theme-init.js` setzt zusätzlich `theme-color` (#09090b / #ffffff, wie `ThemeStore.apply`).
- `e2e-mock/theme-screenshots.spec.ts`: Bilder 1280/390, hell/dunkel nach Systemeinstellung, axe `color-contrast` je Bild; Inventar `docs/screenshots/st4/INVENTAR.md`.
- `e2e-mock/theme-evidence.spec.ts` (Nachforderung Abnahme f-b8be906a): Belegbilder mit Titel und „Hier prüfen“ im Bild: vor App-Start als Vergleich mit/ohne `theme-init.js`, Wahl Hell/Dunkel gegen das System vor und nach Neuladen (1280/390), Handy-Weg ☰ → Einstellungen → Darstellung.
- Handy-Menü (Abnahme Runde 2, B3): Der Knopf „Einstellungen“ unten im Menü führte zu „Profil“, von dort gab es auf dem Handy keinen Weg zu „Darstellung“, und daneben stand ein gleichnamiger Abschnittskopf. Jetzt ist die Einstellungsliste auf dem Handy immer offen, ihr Kopf ist dort ausgeblendet, und der Knopf scrollt die Liste ins Bild, statt zu navigieren (`(app)/+layout.svelte`). Zuerst rot: E2E `AK-ST4-1 on a 390 px phone the menu leads to "Darstellung" …` (Link „Einstellungen“ gefunden). `redesign-review.spec.ts` prüfte vorher nur `toBeVisible` im geschlossenen Menü und hat den toten Weg deshalb nicht bemerkt; jetzt `toBeInViewport`.

## Tests

Zuerst rot (Commit 8017a91): `theme-init.test.ts` 2/4 rot (`theme-color` blieb `#ffffff`), `mock/csp.test.ts` rot (Modul fehlt), E2E `AK-ST4-2 under the production CSP …` rot (kein CSP-Header). Neu, sofort grün (reine Abdeckung): `AK-ST4-3 on a 390 px phone …`.
Gegenprobe: Mit falschem Hash im Mock startet die App nicht (E2E rot); die Mock-CSP wird also durchgesetzt.

Grün (493962a): `npm run check` 0 Fehler, 159 Unit-Tests, Mock-E2E 105 bestanden, 4 übersprungen (nur mit `SCREENSHOT_DIR`).

## Offen

- Eine eigene Akzentfarbe wirkt vor dem App-Start nur auf `--ui-accent`; Tinte und weiche Fläche im Dunkelmodus kommen erst mit der App (ein Bild lang Standardtöne). Nicht Teil von AK-ST4-2 (Schema, nicht Akzent).
