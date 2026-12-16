# WP-BR4: Bridge-Betrieb und Lizenzhinweise

Stand 16.12.2026. Umgesetzt: AK-BR4-1 und AK-BR4-2. **Nicht gebaut:** AK-BR4-3 (Ordner-Eingang), hängt an der offenen Entscheidung F-22. Kein Deploy, Release oder Image-Push.

| AK | Umsetzung | Beleg |
| --- | --- | --- |
| BR4-1 Anleitung und Compose-Beispiel (feste Geräte, Host-Netz) | `docs/ANLEITUNG-SCAN-BRIDGE.md`, `deploy/bridge/` | `scripts/bridge-image-smoke.sh`: `docker compose config`, Host-Netz, read-only Root; `compose run bridge devices` findet das fest eingetragene eSCL-Gerät (Attrappe); `compose up` läuft mit Konfiguration und Token-Datei |
| BR4-2 Lizenztexte, Quellenhinweis, SBOM im Image | `bridge/legal/`, `bridge/image-sbom.sh`, `bridge/Dockerfile` | dieselbe Prüfung am gebauten Image: Dateien vorhanden, `LICENSE` gleich der Repo-Lizenz, SBOM deckt genau die installierten Pakete ab, jeder Lizenzverweis ist eine Datei im Image |

- **Rot zuerst:** Commit `d1414f3` (nur die Prüfung) gegen das unveränderte Image: 14 Fehler zu BR4-2, dazu „deploy/bridge/compose.yaml fehlt“.
- **Grün lokal:** linux/arm64 (macOS, colima; `E2E_WORKDIR` unter `$HOME`), alle Prüfungen; 191 Pakete, 193 SBOM-Komponenten. amd64 baut und prüft `bridge.yml`.
- **Offen:** Probe mit echtem Scanner (Nutzer); vor einer Weitergabe des Images die Frage zum GPL-Quellenbezug (`docs/LIZENZEN.md`, „Scan-Bridge“).

Nachtrag nach der Abnahme (16.12.2026): Die leere PWA-Seite „Scannen“ verlinkt die Anleitung und nennt denselben Weg (Compose, Token in `secrets/hub-token`; Test `pwa/e2e-mock/dms-scan.spec.ts`, B3). Die Anleitung nennt Platz und Bauzeit; der Smoke-Test führt `docker compose build` selbst aus.
