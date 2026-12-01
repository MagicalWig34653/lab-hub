# WP-AB1: Geräteanmeldung für Modul-Apps

Stand 01.12.2026, direkt auf `main` ab `4c8d7a5`. Backend, Vertrag, PWA und Dokumente; kein Deploy.

## Ablauf

1. Die Modul-App öffnet im System-Browser `/app-login?module=…&code_challenge=…&code_challenge_method=S256&redirect_uri=…&device_name=…&state=…`.
2. Die angemeldete Person wählt den Mandanten und bestätigt. Die PWA ruft `POST /api/v1/auth/device-codes` (nur Sitzung) und leitet auf `redirect_uri?code=…&state=…` weiter.
3. Die App tauscht `code`, `code_verifier` und `redirect_uri` über `POST /api/v1/auth/device-tokens` (offen, rate-limitiert) gegen ein Gerätetoken `lhd_…`.
4. Die App nutzt das Token als `Authorization: Bearer` auf den Routen **ihres** Moduls im **gebundenen** Mandanten. `GET`/`DELETE /api/v1/auth/device-tokens/current` liest bzw. widerruft das eigene Token.
5. Einstellungen › Apps und Geräte listet die Tokens (`GET /api/v1/auth/devices`) und meldet ab (`DELETE /api/v1/auth/devices/{device}`).

## Umgesetzt

| AK | Ergebnis |
| --- | --- |
| AB1-1 | Einmalcode (120 s, nur SHA-256-Hash gespeichert) mit PKCE S256 (RFC 7636). `redirect_uri` nur private Schema-Form mit Punkt (z. B. `de.example.docs:/cb`) oder Loopback `http://127.0.0.1`/`[::1]` (RFC 8252). Gerätetoken 365 Tage, nur Hash gespeichert. Seite `/app-login` in der PWA. |
| AB1-2 | Token gebunden an Nutzer, Mandant und Modul. `DeviceTokenMiddleware(module:)` steht vor `RequireSession` der Modulrouten; `ModuleGuard` antwortet für einen anderen Mandanten 404. Rollenrechte im Mandanten gelten unverändert. Prüfung bei jedem Aufruf gegen die Datenbank (kein Cache), daher wirkt Widerruf sofort auf jeder Instanz. Liste und Abmelden in Einstellungen › Apps und Geräte. |
| AB1-3 | Code wird atomar verbraucht (`UPDATE … WHERE used_at IS NULL RETURNING`), erst danach werden Ablauf, Verifier und `redirect_uri` geprüft: ein falscher Verifier verbraucht den Code ebenfalls. Jeder Fehlschlag: 400 `invalid_grant`, Audit `auth.device_code.rejected` mit Grund. |
| AB1-4 | Jede Modul-App erhält ein eigenes Token für genau ein Modul. Kernrouten (z. B. `/tenants`) und Routen anderer Module antworten 401. |

Migration `024_device_logins` (Tabellen `device_auth_codes`, `device_tokens`), neuer Fehlercode `invalid_grant` mit deutscher Meldung.

## Entscheidungen

- Ein zweiter Tausch desselben Codes scheitert, das bereits ausgegebene Token bleibt aber gültig (RFC 6749 empfiehlt hier Widerruf als SHOULD). Grund: Der Code ist ohne Verifier wertlos; wer den Verifier hat, ist die App selbst. Widerruf bleibt jederzeit über die Geräteliste möglich.
- Ein Gerätetoken ist nie eine Sitzung: kein Zugriff auf Kernrouten, keine Tokenverwaltung, kein Anlegen weiterer Codes.

## Belege (lokal, macOS, eigener Postgres-17-Container)

- Rot zuerst: `DeviceLoginTests` ohne Umsetzung (nur Migration vorhanden) mit 404 statt 201/422; Mock-E2E `e2e-mock/devices.spec.ts` ohne Seiten rot (Element nicht gefunden).
- `DeviceLoginTests` 12/12 grün, darunter `testAKAB1_3_twoInstancesExchangeSameCodeConcurrently` (zwei App-Instanzen, gleichzeitiger Tausch, genau ein 201) und `testAKAB1_4_docsTokenReachesNoInvoiceRoute` (alle Rechnungsrouten 401, alle DMS-Routen nicht 401).
- `AuthPermissionTests`: Matrix um die sechs Routen und die Zugriffsart `device` ergänzt.
- PWA: `npm run check` 0 Fehler, `npm test` grün, Mock-E2E inkl. axe in hell und dunkel.
- E2E mit echtem Backend: `npm run test:e2e:devices` (eigene frische Datenbank, Backend-Prozess, Vite, Chromium): 1/1 – abgefangener Code, PKCE-Tausch, Wiederholung, docs-Route 200, Rechnungsroute 401, Kernroute 401, Liste, Abmelden, danach 401. Screenshots hell/dunkel geprüft.
- GitHub-CI: Ergebnis steht am Commit auf `main`.

## Offen

- Die native App („docs“) ist nicht Teil dieses Repositorys (APP-M1).
- Kein Ablauf-Hinweis vor dem Ende der 365 Tage; die App meldet sich nach 401 neu an.
- R4b kann die Übertragung jetzt mit einem Gerätetoken des Rechnungsmoduls bauen.
