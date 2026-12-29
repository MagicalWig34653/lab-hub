# Übergabe WP-K7 · Bedienung verbundener Dienste

Stand 29.12.2026, Karte B970F69A, Zweig `brain/webhooks-b970f69a`.

- `3d16f12` enthält die zuerst rot ausgeführten Mock-E2E-, MCP- und OAuth-Tests. Der Browser fand die Seite nicht. MCP und OAuth erkannten die neuen Scopes noch nicht.
- `d6f1674` implementiert `webhook_list`, `webhook_deliveries`, `webhook_create` und `webhook_delete`. Die vier HTTP-Routen und die Werkzeuge verwenden denselben mandantengefilterten Dienst. Bei MCP braucht jeder Aufruf zusätzlich den gewählten Scope. Das Geheimnis erscheint beim Anlegen einmalig. Die Datenbank braucht keine neue Migration.
- Die gezielten Swift-Tests für MCP, OAuth und Webhooks waren mit einer eigenen PostgreSQL-Datenbank grün (44 Tests). Die Swift-Vertragstests waren grün (13 Tests). Vertrags-YAML, PWA-Typen und die Texte zur OAuth-Freigabe wurden geprüft.
- Die bestehende Freigabeliste ist für Mandanteninhaber ohne Dokumentenmodul und Betreiberrolle unter „Apps und Geräte“ erreichbar. Der zuerst rote Widerruf-Test (`011ceee`) und die sechs bisherigen Browserfälle zur OAuth-Einwilligung sind grün.
- Die Bildentwürfe für die neue Seite liegen an der Karte. Die Freigabe zur obersten Aktion, der Liste und den Dialogen ist offen (Frage F252CA6B).
- Ein weiterer Playwright-Lauf startet die Anwendung mit einer frischen Datenbank, verwendet einen lokalen Empfänger und prüft Fehler und Wiederholung anhand derselben Zustellung. Die Testumgebung startete und der Lauf scheiterte erwartungsgemäß an der fehlenden Einstellungsseite. Die CI ruft den Test in der vollen Stufe auf. `scripts/test-ci-gates.sh` prüft den Aufruf.

Nach der Freigabe die Seite nach dem Entwurf bauen. Danach den Mock-E2E und den echten Ablauf samt Worker wiederholen und die fertige Oberfläche in beiden Farbschemata ansehen. Anschließend den Zweig pushen und den PR in der vollen CI-Stufe prüfen.
