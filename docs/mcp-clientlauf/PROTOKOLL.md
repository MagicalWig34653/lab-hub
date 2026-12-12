# MCP-Clientlauf (Karte 7D0C2DE4, Nachbesserung nach Abnahme f-d23b8dbb)

Client: **MCP Inspector 2.19.0** (Web-Oberfläche und CLI) gegen eine frische Wegwerf-Instanz: Backend und PWA aus diesem Branch, eigene leere Datenbank,
`PUBLIC_URL=http://localhost:8099`, OCR-Worker aus dem veröffentlichten Image `lab-hub:latest-worker` (Stand `main`; dieser PR ändert die OCR nicht).
Alle Daten erfunden. Zugestimmt wurde jedes Mal auf der **echten Zustimmungsseite** `/oauth-consent` mit angemeldeter Person (Passkey, virtueller
Authenticator), bedient per Playwright; kein Sitzungs-API-Ersatz. Das Dokument ist ein Scan-PDF, das nur ein Bild enthält (Text erst durch OCR).
Vor dem Lauf angelegt: Modul „docs“ an, Dezimalfeld „Betrag brutto“ (Code `betrag`), Upload über die Oberfläche.

## 1. Inspector (Web), beide Rechte: suchen, OCR-Text lesen, vorschlagen

```
[web] Zustimmungsseite: /oauth-consent | „MCP Inspector“ möchte sich mit deinem Konto im LAB hub verbinden. Nach der Zustimmung öffnet sich die Seite localhost:6274 wieder.
[web] verbunden; Werkzeuge: dms_get_document, dms_get_document_text, dms_list_inbox, dms_suggest, dms_search
[web] dms_search: "items": [ { "score": 1797084630.1911, "created_at": "2026-12-12T14:10:30Z", "title": "rechnung-musterwerke", "status": "needs_review", "id": "99934555-5EED-4D07-AA2F-7FE765068EDA", "open_suggestions": 1 } ] }
[web] dms_get_document_text: "text": "Musterwerke GmbH\nRechnung Nr. 2026-0042\nWasserzaehler Wartung\nGesamtbetrag 119,00 EUR\nAlle Angaben sind erfunden.", "truncated": false, "total_chars": 113, "offset": 0 }
[web] dms_suggest: "source": "ai", "state": "open", "document_title": "rechnung-musterwerke", "evidence": { "via": "mcp" }, "created_at": "2026-12-12T14:11:15Z", "id": "5784B5E2-DABC-4BAD-9087-0F8FEB6735B9", "confidence": 0.5 }
```

## 2. Scope-Verletzung: nur `dms.read`, Aufruf von `dms_suggest`

Die Inspector-CLI meldet sich selbst per OAuth an; auf der Zustimmungsseite ist `dms.suggest` abgehakt. Der Inspector schickt ein Werkzeug, das der Hub nicht
anbietet, grundsätzlich nicht ab (CLI: `tool_not_found`; Web „Edit and replay“: „no longer available“). Damit die Abweisung **durch den Hub** belegt ist, ging der
Aufruf zusätzlich mit genau dem Zugriffstoken, das der Inspector gerade bekommen hatte, direkt an `POST /mcp`.

```
[cli] Zustimmungsseite: „MCP Inspector“ möchte sich mit deinem Konto im LAB hub verbinden. Nach der Zustimmung öffnet sich die Seite 127.0.0.1:6276 wieder.
[cli] angehakt: dms.read = true | dms.suggest = false
[cli] $ mcp-inspector --cli … --method tools/list → Exit 0
[cli] Werkzeuge: dms_search, dms_get_document, dms_get_document_text, dms_list_inbox
[cli] $ mcp-inspector --cli … --method tools/call --tool-name dms_suggest → Exit 5 | {"error":{"code":"tool_not_found","message":"Tool 'dms_suggest' not found on server."}}
[direkt] POST /mcp tools/call dms_suggest mit dem Inspector-Token (lho_…): 200 {"result":{"content":[{"text":"{\"error\":{\"message\":\"This token lacks the scope 'dms.suggest' required by this tool.\",\"code\":\"insufficient_scope\"}}","type":"text"}],"structuredContent":{"error":{"message":"This token lacks the scope 'dms.suggest' required by this tool.","code":"insufficient_scope"}},"isError":true},"jsonrpc":"2.0","id":1}
```

## 3. Was danach im Hub steht

Zugriffsprotokoll `mcp_audit` (Werkzeug oder Methode | ok | Fehlercode); `http … unauthorized` ist die erste, erwartete 401 mit `resource_metadata`:

```
http|f|unauthorized
initialize|t|
tools/list|t|
dms_search|t|
dms_get_document_text|t|
dms_suggest|t|
http|f|unauthorized
initialize|t|
tools/list|t|
initialize|t|
tools/list|t|
dms_suggest|f|insufficient_scope
```

`dms_suggestions` (Art | Quelle | Stand); der erste Vorschlag stammt von der vorhandenen Erkennung, der zweite vom Inspector. Die Notiz aus Abschnitt 2 fehlt:

```
title|extraction|open
amount|ai|open
```

Token-Seite: Adresse `http://localhost:8099/mcp`, verbundene Clients: „MCP Inspector · Mandant Hauptmandant · dms.read · zuletzt benutzt: 12.12.2026, 15:11“; „MCP Inspector · Mandant Hauptmandant · dms.read, dms.suggest · zuletzt benutzt: 12.12.2026, 15:11“.

## Bilder („Hier prüfen“ steht über dem Bild und verdeckt nichts)

| Bild | Inhalt |
|---|---|
| `einwilligung-light.png`, `einwilligung-dark.png` | Zustimmungsseite, beide Rechte |
| `einwilligung-nur-lesen.png` | Zustimmungsseite, `dms.suggest` abgehakt |
| `inspector-ocr-text.png`, `inspector-vorschlag.png` | OCR-Text und Vorschlag im Inspector (englisches Fremdwerkzeug) |
| `klaerstapel-{desktop,handy}-{light,dark}.png` | Eingang mit dem KI-Vorschlag |
| `token-seite-{desktop,handy}-{light,dark}.png` | Adresse und verbundene Clients |
| `token-formular-mcp.png` | Token-Formular mit Berechtigung „KI-Client über MCP“ |
