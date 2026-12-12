# MCP-Clientlauf (Karte 7D0C2DE4, Abnahme f-d23b8dbb Befund 4)

Client: offizielles `@modelcontextprotocol/sdk` 1.32.2 (`StreamableHTTPClientTransport` mit OAuth-Provider, `client.mjs`) gegen eine frische lab-hub-Instanz
(echter Postgres, synthetische Daten, `PUBLIC_URL=http://127.0.0.1:8099`). Die Zustimmung der Person (PWA-Seite) ist im Skript durch den Aufruf der Sitzungs-API ersetzt.
Gefunden und behoben durch diesen Lauf: `scope=dms.read+dms.suggest` (Formularkodierung des SDK) wurde als unbekannter Scope abgelehnt; `dms_search` lehnte `query: ""` ab.

Hier prüfen: die Bilder `klaerstapel-*.png` (Vorschläge mit „KI-Vorschlag“, Handy und Desktop) und `token-seite-*.png` (Einleitung, Mandant, verbundener Client).

```
{"key":"dms","enabled":true,"installed":true,"effective":true}
== Upload:
{"source":"upload","status":"needs_review","files":[{"created_at":"2026-12-12T11:02:28Z","role":"original","mime":"application\/pdf","size_bytes":100,"sha256":"97e61a5b41357df6e9e5b08ba65a9e362a428c639b145fa8a684f2a0c1df30a6","id":"E2F745E9-4185-4445-A6DB-034F32CB7D31"}],"has_thumbnail":false,"id":"
== Ohne Token:
HTTP/1.1 401 Unauthorized
WWW-Authenticate: Bearer resource_metadata="http://127.0.0.1:8099/.well-known/oauth-protected-resource/mcp"
== Metadaten:
{"bearer_methods_supported":["header"],"authorization_servers":["http:\/\/127.0.0.1:8099"],"scopes_supported":["dms.read","dms.suggest"],"resource":"http:\/\/127.0.0.1:8099\/mcp"}
{'issuer': 'http://127.0.0.1:8099', 'authorization_endpoint': 'http://127.0.0.1:8099/oauth/authorize', 'token_endpoint': 'http://127.0.0.1:8099/oauth/token', 'registration_endpoint': 'http://127.0.0.1:8099/oauth/register', 'code_challenge_methods_supported': ['S256'], 'scopes_supported': ['dms.read', 'dms.suggest']}
== SDK-Client:
[dcr] client_id = E6684C4A-CDE0-4197-B432-A23C2B72996D
[authorize] http://127.0.0.1:8099/oauth/authorize code_challenge_method=S256 resource=http://127.0.0.1:8099/mcp scope=dms.read dms.suggest
[authorize] -> 302 /oauth-consent ?request=71ABC5FE-8614-4E90-B1AF-4624B78FC0BF
[consent] Client: MCP SDK Testclient | angebotene Rechte: dms.read, dms.suggest
[consent] Nutzer hat erlaubt (Mandant 1b6543c6-a9be-4cb9-8f86-3dad034889b4), Code erhalten (43 Zeichen)
[connect #1] UnauthorizedError (erwartet: Autorisierung nötig)
[token] erhalten: access=lho_…, refresh=lhr_…, expires_in=3600, scope=dms.read dms.suggest
[initialize] Server: {"name":"lab-hub","title":"LAB hub","version":"1.0.0"}
[tools/list] dms_search, dms_get_document, dms_get_document_text, dms_list_inbox, dms_suggest
[dms_search] ok "{\"items\":[{\"created_at\":\"2026-12-12T11:02:28Z\",\"score\":1797073348.416208,\"status\":\"needs_review\",\"open_suggestions\":0,\"title\":\"Dokument\",\"id\":\"8436161A-78DD-4E9A-A637-A101FABBC489\"}]}"
[dms_get_document] ok "{\"fields\":{},\"tag_ids\":[],\"files\":[{\"sha256\":\"97e61a5b41357df6e9e5b08ba65a9e362a428c639b145fa8a684f2a0c1df30a6\",\"created_at\":\"2026-12-12T11:02:28Z\",\"role\":\"original\",\"mime\":\"application\\/pdf\",\"id\":\"E2F745E9-4185-4445-A6DB-034F32CB7D31\",\"size_bytes\":100}],\"created_by\":\"433AC492-D475-419E-BBDE-5A3349E39F49\",\"created_at\":\"2026-12-12T11:02:28Z\",\"id\":\"8436161A-78DD-4E9A-A637-A101FA
[dms_get_document_text] ok "{\"truncated\":false,\"document_id\":\"8436161A-78DD-4E9A-A637-A101FABBC489\",\"text\":\"\",\"offset\":0,\"total_chars\":0}"
[dms_suggest] ok "{\"evidence\":{\"via\":\"mcp\"},\"value\":{\"body\":\"Per MCP vorgeschlagen\"},\"document_id\":\"8436161A-78DD-4E9A-A637-A101FABBC489\",\"confidence\":0.5,\"reason\":\"Clientlauf\",\"source\":\"ai\",\"id\":\"74BEDE69-54A0-4480-A6EA-7F891FC8CABF\",\"state\":\"open\",\"document_title\":\"Dokument\",\"applied_automatically\":false,\"created_at\":\"2026-12-12T11:02:28Z\",\"kind\":\"note\"}"
[dms_suggest] ok "{\"document_title\":\"Dokument\",\"id\":\"3184FA4E-DF7F-4AB6-8305-41424899789E\",\"source\":\"ai\",\"document_id\":\"8436161A-78DD-4E9A-A637-A101FABBC489\",\"state\":\"open\",\"applied_automatically\":false,\"reason\":\"Clientlauf\",\"evidence\":{\"via\":\"mcp\"},\"kind\":\"amount\",\"confidence\":0.5,\"value\":{\"amount\":\"119.00\",\"field\":\"betrag\"},\"created_at\":\"2026-12-12T11:02:28Z\"}"
[dms_list_inbox] ok "{\"items\":[{\"kind\":\"note\",\"document_title\":\"Dokument\",\"reason\":\"Clientlauf\",\"applied_automatically\":false,\"source\":\"ai\",\"confidence\":0.5,\"created_at\":\"2026-12-12T11:02:28Z\",\"state\":\"open\",\"document_id\":\"8436161A-78DD-4E9A-A637-A101FABBC489\",\"id\":\"74BEDE69-54A0-4480-A6EA-7F891FC8CABF\",\"value\":{\"body\":\"Per MCP vorgeschlagen\"},\"evidence\":{\"via\":\"mcp\"}},{\"kind\":\"amount
[ergebnis] Dokumente gefunden: 1
== Klaerstapel (DB):
note|ai|open
amount|ai|open
== Bilder:
Bild klaerstapel-handy.png ← http://127.0.0.1:8099/dms/inbox
Bild token-seite-handy.png ← http://127.0.0.1:8099/dms/tokens
Bild klaerstapel-desktop.png ← http://127.0.0.1:8099/dms/inbox
Bild token-seite-desktop.png ← http://127.0.0.1:8099/dms/tokens
```
