# Übergabe WP-K7 · Bedienung verbundener Dienste

Stand 29.12.2026, Karte B970F69A, Zweig `brain/webhooks-b970f69a`.

- `3d16f12` enthält die zuerst rot ausgeführten Mock-E2E-, MCP- und OAuth-Tests. Der Browser fand die Seite nicht. MCP und OAuth erkannten die neuen Scopes noch nicht.
- `d6f1674` implementiert `webhook_list`, `webhook_deliveries`, `webhook_create` und `webhook_delete`. Die vier HTTP-Routen und die Werkzeuge verwenden denselben mandantengefilterten Dienst. Bei MCP braucht jeder Aufruf zusätzlich den gewählten Scope. Das Geheimnis erscheint beim Anlegen einmalig. Die Datenbank braucht keine neue Migration.
- Die gezielten Swift-Tests für MCP, OAuth und Webhooks waren mit einer eigenen PostgreSQL-Datenbank grün (44 Tests). Die Swift-Vertragstests waren grün (13 Tests). Vertrags-YAML, PWA-Typen und die Texte zur OAuth-Freigabe wurden geprüft.
- Die bestehende Freigabeliste ist für Mandanteninhaber ohne Dokumentenmodul und Betreiberrolle unter „Apps und Geräte“ erreichbar. Der zuerst rote Widerruf-Test (`011ceee`) und die sechs bisherigen Browserfälle zur OAuth-Einwilligung sind grün.
- Die Seite „Verbundene Dienste“ folgt der Freigabe F252CA6B. Sie lädt Zustellungen beim Öffnen, zeigt das Geheimnis einmal zum Kopieren und fragt beim Löschen nach. Die neue Seite speichert das Geheimnis nur im geöffneten Dialog.
- Lokal grün: zehn gezielte Browserfälle mit Mock-Backend, davon drei für Webhooks, sowie 13 PWA-Unit-Tests und die Typprüfung. Der Axe-Lauf der Zustellansicht meldete keine schweren oder kritischen Verstöße.
- Ein Playwright-Lauf gegen die Anwendung mit frischem PostgreSQL, eigenem Worker und lokalem Empfänger war grün. Er belegt Browser und MCP am selben Dienst und den Wechsel vom vorübergehenden Fehler zur erfolgreichen Zustellung. Die CI ruft diesen Test in der vollen Stufe auf. `scripts/test-ci-gates.sh` prüft den Aufruf.
- Der Browser prüfte den horizontalen Umbruch bei 390, 820 und 1280 Pixeln und erfasste die Zustände jeweils hell und dunkel. Die Testbilder des Geheimnisdialogs verdecken den Testwert. Die Mock-Antworten ergänzen die Bildnachweise für endgültige Zustellfehler, Ladefehler und fehlende Rechte.
- Die Breitenprüfung verwendet die tatsächlich verfügbare Breite des Inhalts. Unter Linux kann die senkrechte Scrollleiste einen Teil des Browserfensters beanspruchen. Der Fall mit einer 15 Pixel breiten Scrollleiste wurde in Chromium nachgestellt, ebenso ein tatsächlicher horizontaler Überlauf.
- Die gemeinsame Liste übernimmt den Status aus der Firmenverwaltung. Scheidet die Person aus, die den Dienst verbunden hat, zeigen PWA und MCP die inaktive Verbindung. Die PWA erklärt den Grund auch bei betroffenen Zustellversuchen.
