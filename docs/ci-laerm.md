# CI-Lärm: rote Läufe 4./5.12. (Karte 19549773)

Anlass: Lino 5.12. ~07:55, etwa 100 Mails über rote Actions-Läufe; lab-hub hatte 16 rote Läufe in 24 h.
Quelle: `gh run list --status failure` ab 2026-12-04 09:00 UTC, Ursache aus `gh run view <id> --log-failed`.

Ergebnis: 15 von 16 Läufen stammen aus Pull Requests. Mit einem Lauf auf `main` (Gruppe F) war `main` nur einmal rot, und zwar wegen der Infrastruktur, nicht wegen des Codes.

## Gruppen

| Gruppe | Läufe | Ursache | Abhilfe |
|---|---|---|---|
| A Kompilierfehler gepusht | 4: 47472993632, 47472993696 (WP-F6b), 47347022327 (WP-R6, Test), 47368796629 (Bridge, `URLSession.shared` unter Linux) | Push, bevor das Backend lokal gebaut wurde. Bei der Bridge fehlte unter Linux `FoundationNetworking`, auf macOS fiel das nicht auf. | Vor dem Push `swift build --build-tests` lokal. Linux-Teile über `scripts/ci-backend.sh` bzw. den Bridge-Container lokal bauen, nicht per Push. |
| B Rote Unit-Tests gepusht | 6: 47470281088 (F6b `InvoiceCalculateTests`), 47453206035 (`DMSImportSourceParityTests`), 47429152045, 47420519780, 47425178961 (R7b `InvoiceReportCalculatorTests`, dazu `PSQLError` in `ApiPostgresTests`), 47419804250 (`DMSOCRPreflightTests`, Verhalten unter Root im Container) | Die CI wurde als Testläufer benutzt; die betroffene Suite lief vor dem Push nicht lokal. Allein R7b brauchte drei Iterationen. | Betroffene Tests lokal grün, bevor gepusht wird (Regel 5.12.). Postgres-Tests gegen den lokalen Container. Linux-abhängiges Verhalten über `scripts/ci-backend.sh` lokal prüfen. |
| C E2E im Docker-Smoke rot | 2: 47473829441, 47470281171 (`e2e-invoice-stack.sh`, Belegeditor „view and download PDF“) | Playwright-Test des neuen Editors lief vor dem Push nicht lokal gegen den Stack. | `scripts/e2e-invoice-stack.sh` lokal über `sparsam` vor dem Push. |
| D Bridge-Tests nach 20 min abgebrochen | 2: 47392478021, 47387952907 (amd64 und arm64) | Der Test-Schritt hing (SANE/eSCL-Ablauf ohne eigene Zeitgrenze), bis der Runner nach 20 min abbrach. Jede Iteration kostete 2 × 20 Runner-Minuten. | Hänger zuerst lokal im Bridge-Container nachstellen. Im Test eigene kurze Zeitgrenzen setzen, damit er rot wird statt zu hängen. |
| E Roter Beleg per Push | 1: 47402297977 („red evidence … do not merge“) | Ein Revert wurde gepusht, nur um den roten Test in der CI zu zeigen. | Roten Test lokal belegen (Regel 5.12.); der Beleg ist die lokale Ausgabe, kein PR-Lauf. |
| F Infrastruktur (main) | 1: 47402754063 (Docker, `buildx`: „cache entry no longer exists“) | GitHub-Actions-Cache während des Builds verdrängt; kein Codefehler. | Einmal neu starten. Häuft es sich, den Cache-Umfang für `docker.yml` verkleinern. |

## Was der Workflow jetzt verhindert

- `concurrency` mit `cancel-in-progress` für PR-Läufe gab es schon (Entscheidung 4.12., `ci.yml`, `docker.yml`, `bridge.yml`).
- Neu: Entwurfs-PRs (draft) starten keinen Job in `ci.yml`, `docker.yml` und `bridge.yml`. „Ready for review“ startet den vollen Lauf, Push auf `main` läuft unverändert voll. Das ist dieselbe Form wie bei Todolino (Karte 57A7D9C0).
- Es gibt keine Zeitpläne (`schedule`) und keine macOS-Runner. `scripts/test-ci-gates.sh` prüft beides und die Entwurfs-Bedingung je Job.

Die Gruppen A bis E (14 Läufe) verhindert kein Workflow. Dagegen hilft nur die Regel „vor jedem Push lokal grün“. Agenten sollten an einem PR als Entwurf arbeiten und ihn erst bei lokal grüner Suite auf „Ready“ stellen.
