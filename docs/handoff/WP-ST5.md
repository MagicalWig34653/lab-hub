# WP-ST5: PWA Grundbausteine (Fehler, API-Stand, Betreiber-Module)

Stand 04.12.2026, Branch `k1/st5-grundbausteine`. Vorgabe: `docs/ARCHITEKTUR-ABGLEICH-TIMETRACK.md` (Timetrack nur Strukturidee, kein Code kopiert).

## Umgesetzt

- **AK-ST5-1 Fehler:** `errorMessage` bleibt der einzige Weg; 5xx nennt die Anfrage-ID. Vertrag und Texte um `cursor_expired`, `invalid_kinds`, `order_not_final` ergänzt, `internal` → `internal_error`. `i18n.test.ts` prüft Backend-Codes gegen den Vertrag.
- **AK-ST5-2 API-Stand:** `lib/api/api-version.ts`, Hinweis `ApiVersionNotice` mit „Neu laden“ (Start und Rückkehr in den Tab, auch auf der Anmeldeseite). `X-Client-Api` wird nicht gesendet (Backend wertet ihn nicht aus).
- **AK-ST5-3 Betreiber:** zweite Karte „Module der Installation“ unter Einstellungen > Module; Menüeintrag auch für den Betreiber ohne Mandantenrecht. Keine neue Route, `PUT /api/v1/modules/{module}` gab es schon.

## Tests

- Unit: `api-version.test.ts`, `core-nav.test.ts`, `i18n.test.ts`.
- Mock-E2E: `e2e-mock/operator-version.spec.ts`.
- Echtes E2E: `e2e/auth.spec.ts` (Betreiber erlaubt, Gast 403, kein Versionshinweis); Bilder mit `E2E_SCREENSHOT_DIR`.

## Offen

- Nächster Schritt laut Roadmap Phase 7: Abnahme ST7 durch den Nutzer.
