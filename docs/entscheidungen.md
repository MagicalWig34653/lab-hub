# Entscheidungen (kurz)

Die ausführlichen Architektur-ADRs stehen in `docs/decisions/`. Hier nur kurze Einträge: Datum, Entscheidung, Grund.

| Datum | Entscheidung | Grund |
|---|---|---|
| 2026-12-04 | `ci.yml`: `push` nur auf `main`, dazu `pull_request`; PR-Läufe brechen ihren Vorgänger ab, Läufe auf `main` nicht. `docker.yml` hatte das schon. | Doppel-Läufe schickten je rotem PR-Commit zwei Mails. Auf `main` soll jeder Commit geprüft bleiben. |
| 2026-12-04 | WP-H1: Lizenzprüfung bleibt in `scripts/generate-sbom.mjs` (keine zweite Prüfung); die Liste heißt `ALLOWED`, jede Kennung eines SPDX-Ausdrucks muss erlaubt sein (auch bei `OR`). Das Inventar in `docs/LIZENZEN.md` erzeugt dasselbe Skript zwischen Marken, `--check` meldet Abweichungen. Gebündeltes BoringSSL wird aus `hash.txt` aller SwiftPM-Checkouts gelesen statt fest eingetragen. | Ein Inventar von Hand veraltet; fest eingetragene Revisionen übersahen die zweite Kopie in `swift-crypto`. Strenges `OR` hält die Liste klein und prüfbar. |
| 2026-12-04 | WP-H1: SBOM-Prüfung läuft auch in der GitHub-CI (Job „PWA, Vertrag, Skripte“) mit `swift package resolve` statt Build. | Vorher nur in `scripts/ci.sh` lokal; Resolve holt nur die gepinnten Checkouts (lokal rund 11 s). |
| 2026-12-04 | WP-H1/F-03 (Nutzer): LICENSE/NOTICE von `swift-crypto` unverändert in `legal/third-party/swift-crypto/`; keine zweite BoringSSL-LICENSE, weil die von `0226f304` byte-gleich zur vorhandenen ist. `check-third-party-notices.sh` verlangt genau `swift-crypto` 4.5.2. | Die zweite BoringSSL-Kopie steckt in den Images. Feste Version wie beim Typst-Pin: ein Update ist erst nach Neuprüfung von `legal/` grün. |
| 2026-12-04 | ReDoS-Tests (AK-H10-1): Grenze je Messung 5 s Rechenzeit statt 2 s. | 2,03 s auf dem CI-Runner ließen `main` am 2.12. rot werden. 5 s ist die Produktionsfrist (`DocumentExtractor.defaultTimeout`); ein quadratischer Rückfall kostet Minuten. |
| 2026-12-04 | WP-R6: „Standardlayouts“ = drei wählbare Grundlayouts `standard`, `compact`, `classic` im Layoutmodell Schema 1 (Feld `base`), eine Vorlage, keine neue Tabelle. Job, Lease, Platzhalter und Seitenumbruch aus R6b–R6d bleiben, wie sie sind. | FRONTEND.md 13 V1 verlangt eine Auswahl, es gab nur eine. Ein Feld im vorhandenen Modell genügt, eine zweite Layout-Engine wäre doppelt. Das Nachbauen der App-Layouts bleibt R6e. |
