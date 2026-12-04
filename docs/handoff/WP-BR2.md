# WP-BR2: Scan-Bridge, Bridge-Dienst mit SANE, Container, E2E

Stand 04.12.2026, auf `main` (Merge `8d1d576`, PR #18). Eigenes Swift-Paket `bridge/` (AGPL-3.0-only, keine Fremdpakete, kein Link gegen libsane), Image `bridge/Dockerfile`, E2E `scripts/e2e-scan-bridge-sane.sh`, CI `.github/workflows/bridge.yml`. **Keine Änderung am Hub** (die Bridge nutzt nur die Routen aus WP-BR1 und die bestehende Scan-API). Kein Deploy, kein Image-Push (kein Ziel festgelegt). Beschreibung der Umsetzung: `docs/SCAN-BRIDGE.md` Abschnitt 4 „Umsetzung (WP-BR2)“.

## Was gebaut ist

- **`BridgeCore`:** Konfiguration aus der Umgebung (`https` Pflicht), Hub-Client (`URLSession`, nur ausgehend), Geräteliste und Optionen aus `scanimage`, Positivliste und Argumentliste, Aufruf als `Process` mit Zeitlimit und Abbruch, eigener PDF-Schreiber (PNG → Flate-Bild mit Prädiktor, verlustfrei), Zwischenablage auf Platte, Ablauf `Bridge` (Registrieren, Abholen, Seitenrunden, Lebenszeichen, Befehle, Upload, `done`).
- **`BridgeApp`** (`lab-hub-bridge`): ohne Argument Dienst; `devices` listet die erkannten Geräte; `--version`.
- **Image:** Ubuntu 24.04 mit `sane-utils`, `libsane1`, `sane-airscan`; statisch gelinktes Swift-Binary; Nutzer 10001; `dll.conf` nur sane-airscan; Spool-Volume. Stufen `test` (Swift-Tests mit echtem SANE, qpdf, python3) und `escl-fake`.
- **eSCL-Attrappe** `bridge/test-support/escl_fake.py` (nur Standardbibliothek): Fähigkeiten, Auftrag, Seiten als PNG, Einzug leer ⇒ 404, Protokoll der Einstellungen unter `/_fake/jobs`.

## Akzeptanzkriterien und Belege

| AK | Beleg |
| --- | --- |
| BR2-1 SANE-`test`-Backend und sane-airscan im Basis-Image, Versionen und Lizenzen | `docs/LIZENZEN.md` Abschnitt „Scan-Bridge“ (1.2.1-7build4, 0.99.29-0ubuntu4, Lizenzen aus `copyright` im Image); `SANEIntegrationTests` im Test-Image (beide Architekturen in `bridge.yml`, dort darf kein SANE-Test übersprungen werden); Prüfschritt „Bridge-Image prüfen“ (`dpkg-query`) |
| BR2-2 E2E Hub + Bridge-Container + `test`-Gerät: mehrseitiger Scan wird Dokument | `scripts/e2e-scan-bridge-sane.sh`: echter Hub (`App serve`), Postgres, Bridge-Container `--read-only --cap-drop ALL`; Auftrag Einzug Grau 75 dpi ⇒ 10 Seiten ⇒ `next-page` ⇒ 20 ⇒ `finish` ⇒ `done`, heruntergeladenes PDF hat 20 Seiten; Abbrechen ergibt kein Dokument; Neustart der Bridge ⇒ gleiche Geräte, keine Doppel. Einheiten: `testMultiPageScanBecomesOneDocument` |
| BR2-3 eSCL-Attrappe über festen Eintrag | `testESCLFakeThroughFixedAirscanEntry` (`airscan.conf` `[devices]` mit `discovery = disable`, Gerät `airscan:e0:…`, 3 Seiten, Einstellungen an der Attrappe geprüft); im E2E als eigener Container: Einzug Farbe 150 dpi ⇒ Dokument mit 3 Seiten, Attrappe meldet `Feeder`/`RGB24`/150 |
| BR2-4 Parameter nur aus Positivliste, kein Shell-Aufruf | `testRejectsValuesOutsideAllowlistOrCapabilities` (nicht gemeldete Quelle, Auflösung, Farbe; Format außerhalb der Liste; `flatbed; rm -rf /`; `--device-name=x`), `testUnknownDeviceAndInvalidParamsFail`, `testNoShellInvocationInSources` (Quellen ohne `/bin/sh`, `-c`, `system(`, `popen(`), `testDeviceLabelIsCleanedForTheHub`; E2E prüft, dass weder Adresse noch SANE-Name im Hub erscheinen |
| BR2-5 Upload-Abbruch und Neustart ohne Verlust und ohne Doppel | `testUploadAbortAndRestartWithoutLossOrDuplicate` (Upload scheitert, neue `Bridge`-Instanz auf derselben Zwischenablage liefert mit demselben `Idempotency-Key` genau ein Dokument), `testLostDoneReportRetriesIdempotently`, `testRejectedUploadFailsJobAndClearsSpool`, `testExpiredSpoolEntryFails`; Idempotenz auf Hub-Seite ist aus WP-BR1 belegt (`DMSScanResultTests`). E2E: Neustart der Bridge ohne Doppel |
| BR2-6 Image amd64 und arm64 lokal gebaut, kein Push | lokal (macOS, colima) 04.12.2026: `labhub-bridge:e2e` linux/arm64 (nativ) und `labhub-bridge:e2e-amd64` linux/amd64 (emuliert), je `lab-hub-bridge 0.1.0`, im amd64-Image `sane-utils` 1.2.1-7build4, `sane-airscan` 0.99.29-0ubuntu4; CI baut beide nativ. Kein Push |

- **Rot zuerst:** Commit `246e1bb` (nur Tests, Paketbeschreibung, Fixtures, Attrappe). Lauf auf macOS gegen eine Kopie ohne Umsetzung: Build bricht ab, 22 Fehler, u. a. `cannot find type 'HubAPI' / 'BridgeConfig' / 'ClaimedJob' / 'DeviceRegistration' / 'JobReport' in scope`.
- **Grün lokal (macOS):** Stand `c1a58a6`, `swift test` in `bridge/`: 31 Tests, 0 Fehler, 2 übersprungen (SANE-Tests, nur im Linux-Test-Image). Erster Grün-Versuch scheiterte am Testcode (`await` in `XCTAssert…`), behoben in `70f6f5a`.
- **E2E lokal:** `scripts/e2e-scan-bridge-sane.sh` mit Hub-Binary (macOS) und Bridge-Container linux/arm64: alle 31 Prüfungen bestanden (drei Geräte online, test-Gerät 10 + 10 Seiten ⇒ Dokument mit 20 Seiten, Titel übernommen, eSCL 3 Seiten mit `Feeder`/`RGB24`/150, Abbruch ohne Dokument, Zwischenablage leer, Neustart ohne Doppel). Damit ist auch der Hub-Client (`URLSession`) unter Linux belegt.
- **CI (Linux, PR #18, Lauf 47397687504 auf `7d0a9e2`, grün):** `bridge.yml` amd64 und arm64 je 32 Tests, 0 Fehler, beide SANE-Integrationstests gelaufen (nicht übersprungen); E2E auf amd64 „alle Prüfungen bestanden“; `ci.yml` grün.
- **In der CI gefundene Linux-Fehler:** fehlender Import `FoundationNetworking` im Test (`c1a58a6`); der Testschritt hing (90 min, dann 20-min-Limit). Befund im hängenden Container: die eSCL-Attrappe lief nach dem Test weiter. `SIGTERM` an einen aus einem Dispatch-Thread gestarteten Prozess kam nicht an; die Attrappe hielt die Ausgabe-Pipe von `swift test` offen. Behoben in `7d0a9e2`: `ToolRunner` schickt nach `SIGTERM` nach 2 s `SIGKILL` (gilt auch für `scanimage` bei Zeitlimit und Abbruch, Test `testToolRunnerStopsChildThatIgnoresSIGTERM`), die Tests beenden die Attrappe mit `SIGKILL` und lösen ihre Ausgabe. Zwischenschritte `3856b05`, `4571a4b` (kein HTTP-Client und kein `waitUntilExit` im Test) bleiben als Vereinfachung.
- **Lokal nach den Linux-Korrekturen:** nicht erneut gelaufen (sparsam-Warteschlange voll; die lokalen Images hat zwischenzeitlich ein fremdes Aufräumen entfernt). Linux-Beleg für den Endstand ist die CI.

## Eigene Entscheidungen (auch in `docs/entscheidungen.md`)

1. PNG von `scanimage`, PDF schreibt die Bridge selbst; kein `img2pdf`, keine PDF-Ausgabe von `scanimage` (in 1.2.1 beschädigt).
2. Wartet der Nutzer nach einer Seite länger als `BRIDGE_PAGE_WAIT_SECONDS` (600 s), schließt die Bridge mit den bisherigen Seiten ab.
3. `dll.conf` im Image lädt nur sane-airscan; `test` und USB-Backends nur über eigenes `SANE_CONFIG_DIR`.
4. Image nur lokal und in der CI gebaut, kein Push.

## Offen und Grenzen

- **Kein Echtgerät:** Ein echter eSCL- oder WSD-Scanner ist nicht geprüft; die Optionsnamen echter Geräte können abweichen (Zuordnung über Teilwörter wie `ADF`, `Duplex`, `Flatbed`, `Gray`, `Lineart`). Probe macht der Nutzer.
- **BR2-5 im E2E:** Ein Abbruch genau während des Uploads ist im Container-E2E nicht deterministisch herstellbar; belegt durch den Ablauftest mit echter Zwischenablage auf Platte und durch die Hub-Idempotenz aus WP-BR1.
- **Hub-Ausfall während eines Auftrags:** Scheitert eine Zustandsmeldung zwischen den Seiten (Netz, 5xx), hört die Bridge auf zu scannen; der Hub beendet den Auftrag über die Lease mit `bridge_lost`, die Seiten dieses Auftrags sind verloren (Papier liegt noch im Gerät, der Nutzer startet neu). Erst das fertige PDF ist über die Zwischenablage gesichert.
- **PWA** (Scanner wählen, Knöpfe) folgt mit WP-BR3; das E2E steuert über die Nutzer-API mit Sitzung.
- **Betrieb, Lizenztexte im Image, SBOM, Compose-Beispiel** folgen mit WP-BR4.

Lehre: XCTest-Ausgabe unter Linux ist gepuffert; ein Hänger zeigt sich nicht am letzten gedruckten Test. Prozesse im laufenden Container ansehen (`docker top`, `/proc/<pid>/task/*/wchan`) fand die Stelle in Minuten. Testschritte in der CI brauchen ein eigenes Zeitlimit. Unter colima sind nur Pfade unter dem Home-Verzeichnis in der VM sichtbar, Dateien für Container daher über ein Volume übergeben.
