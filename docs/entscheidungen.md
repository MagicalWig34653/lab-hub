# Entscheidungen (kurz)

Die ausführlichen Architektur-ADRs stehen in `docs/decisions/`. Hier nur kurze Einträge: Datum, Entscheidung, Grund.

| Datum | Entscheidung | Grund |
|---|---|---|
| 2026-12-04 | `ci.yml`: `push` nur auf `main`, dazu `pull_request`; PR-Läufe brechen ihren Vorgänger ab, Läufe auf `main` nicht. `docker.yml` hatte das schon. | Doppel-Läufe schickten je rotem PR-Commit zwei Mails. Auf `main` soll jeder Commit geprüft bleiben. |
| 2026-12-04 | ReDoS-Tests (AK-H10-1): Grenze je Messung 5 s Rechenzeit statt 2 s. | 2,03 s auf dem CI-Runner ließen `main` am 2.12. rot werden. 5 s ist die Produktionsfrist (`DocumentExtractor.defaultTimeout`); ein quadratischer Rückfall kostet Minuten. |
