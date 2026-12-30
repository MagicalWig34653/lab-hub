# Karte 32A6A6AE – Sichtbare Listengrenze

Die betroffenen Listen für Rechnung und DMS-Stammdaten lesen höchstens eine zusätzliche Zeile. Damit gilt `has_more` genau dann, wenn nach Mandant und Filtern mehr Treffer vorliegen als angezeigt werden. Die Belegliste und die offenen Posten zeigen in diesem Fall einen Hinweis über der Tabelle. MCP meldet dasselbe Feld für die Belegliste und die offenen Rechnungen mit seinem jeweiligen Anfragelimit.

Der PostgreSQL-Grenztest schlug vor der Umsetzung in Commit `7dd9279` fehl, weil bei 1000 und 1001 Treffern das Feld fehlte. Danach liefen 79 ausgewählte Swift-Tests grün, darunter der Grenztest und die Tests für MCP, Stammdaten und OpenAPI. Die YAML-Prüfung, PWA-Typprüfung und 240 PWA-Einheitstests liefen ebenfalls grün.

Die Browser-Prüfung in `scripts/e2e-invoice-stack.sh` verwendet PostgreSQL 17 und synthetische Rechnungen. Sie prüft beide Listen mit mehr als 1000 passenden Belegen sowie die offenen Posten mit genau 1000 Treffern. Die Bilder zeigen Handy, Tablet und Rechner in beiden Farbschemata.
