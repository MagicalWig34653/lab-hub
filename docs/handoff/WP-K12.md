# WP-K12 Nutzerverwaltung (Karte 093FA4B6)

Stand 2027-01-01. Server und MCP: PR #152. Oberfläche: PR #155.

## Was es gibt

- Betreiber: Nutzer hinzufügen (Einmal-Link, ohne Firma), umbenennen, neuer Anmelde-Link, überall abmelden, eigene Firma erlauben, sperren, Betreiberrecht, löschen.
- Jede Person: ohne Firma eine eigene anlegen, Einladungen annehmen oder ablehnen, eine Firma verlassen, sehen, was der Betreiber am eigenen Konto geändert hat.
- Inhaber: vorhandene Konten per Kennung einladen, offene Einladungen sehen und zurückziehen.
- Einstieg im Code: `HubCore/Users/UserManagement.swift`, `HubCore/Tenancy/CompanyInvitations.swift`, `HubCore/MCP/UserMCPTools.swift`; Migration `032_user_management`.

## Sicherheitsprüfung

Zweimal gelesen: von der bauenden Session und unabhängig davon ohne deren Ergebnis. Umfang: Anmeldung, Rechte, fremde Firmen, gleichzeitige Anfragen, MCP. Jeder Befund hat einen Test, der vor der Behebung rot war (`AccountReviewTests`, `CompanyInvitationTests`).

| Nr. | Befund | Behoben durch |
|---|---|---|
| 1 | Über MCP ließ sich für einen Betreiber ein Anmelde-Link erstellen; damit ginge das Betreiberrecht weiter | MCP lehnt Links für Betreiber ab; das Erteilen des Rechts macht offene Links ungültig |
| 2 | Über MCP ließ sich ein gesperrter Betreiber entsperren und hatte das Recht zurück | Entsperren von Betreibern nur in der Oberfläche |
| 3 | Webhooks einer gesperrten Person sendeten weiter | Ein Webhook ruht, solange die Person gesperrt ist |
| 4 | Ein Token, Gerätecode oder KI-Zugang, gleichzeitig mit „Überall abmelden“ oder Sperren angelegt, überlebte | Sitzung und Konto werden in der Transaktion noch einmal geprüft (`holdSession`) |
| 5 | Viele andere Änderungen verdrängten den Hinweis auf einen Anmelde-Link im eigenen Konto | Höchstens fünf Einträge je Art; Unverändertes wird nicht protokolliert |
| 6 | Eine zurückgezogene Einladung war einlösbar, wenn die Annahme schon wartete | Ablauf gegen die Uhrzeit statt gegen den Beginn der Transaktion |
| 7 | Mit vielen eigenen Links ließen sich bis zu 600 Kennungen je Stunde prüfen | Grenze je einladender Person: 60 je Stunde |
| 8 | Sperren und gleichzeitiger Beitritt zu einer weiteren Firma konnten diese ohne Inhaber lassen (Zeitfenster von Millisekunden) | Die Mitgliedschaften werden unter der Sperre erneut geprüft |

Bewusst so: Ein Betreiber kann für eine Person einen Anmelde-Link erstellen und ihn selbst öffnen. Das beendet deren Sitzungen, steht im Protokoll und in ihrem Konto. Wer über MCP einen Link erstellt und benutzt hat, behält den Passkey auch dann, wenn die Person später Betreiber wird; vor dem Erteilen des Rechts zeigt ihr Konto den Vorgang.

## Nachtrag aus der Abnahme

- Nach „Überall abmelden“ und nach einem neuen Anmelde-Link sagt die Zeile „abgemeldet, zuletzt heute“. Der Server liefert dafür `signed_in`.
- Geht beim Hinzufügen die Antwort verloren, trifft der zweite Versuch dasselbe Konto (`id` vom Aufrufer) und liefert einen frischen Link. Das gilt nur, solange die Person noch keine Anmeldung eingerichtet hat und Name und Firmenrecht gleich sind, sonst 409.
