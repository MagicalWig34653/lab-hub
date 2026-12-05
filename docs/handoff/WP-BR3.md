# Übergabe WP-BR3: PWA „Scannen“

Stand 05.12.2026. Seite `/dms/scan` (Seitenleiste docs › Scannen, Berechtigung `dms.scan.use`). Kein Deploy.

## Was gebaut ist

- `pwa/src/lib/modules-impl/dms/ScanPage.svelte`, Logik `scan.ts`, Texte `messages-scan.ts` (de/en), API `dmsScanApi` in `client.ts`.
- Gerät, Quelle, Auflösung, Farbe (nur gemeldete Werte, Vorauswahl wie im Hub); Format wählt der Hub (A4, sonst erster Wert).
- Starten, nächste Seite, fertig, abbrechen (abgesetzt, mit Rückfrage); Fortschritt mit Seitenzahl, danach „Dokument öffnen“.
- Zustände: laden, kein Scanner, Hub-Fehler mit „Erneut versuchen“, Bridge offline (Start gesperrt), Gerät belegt (laufenden Scan übernehmen), jeder Fehlercode mit eigenem Text und nächstem Schritt.
- Leerzustand mit Einrichtung der Scan-Bridge; die Token-Seite legt Bridge-Token an.
- Tastaturfokus: nach Aktionen und beim Zustandswechsel auf die Überschrift des Auftrags bzw. die Scanner-Auswahl (`refocus` in `ScanPage.svelte`; Beleg Test B6).
- Abfrage: Auftrag alle 1,5 s, Geräte alle 5 s (kein Push, die Bridge spricht nur mit dem Hub).

## Akzeptanz und Belege

| AK | Beleg |
| --- | --- |
| BR3-1 | `pwa/e2e/scan.spec.ts`: test-Gerät Einzug 10 Seiten, nächste Seite, 20, fertig, Dokument; eSCL abbrechen ohne Dokument; Neuladen behält den Auftrag; genau ein Dokument in der Datenbank. Einheiten `scan.test.ts` |
| BR3-2 | derselbe Lauf: Bridge wird während eines Scans beendet (`docker kill`): Fehlertext, danach „offline“ und Start gesperrt. Bilder `docs/screenshots/br3/` |
| BR3-3 | `E2E_PWA=1 scripts/e2e-scan-bridge-sane.sh` (echter Hub, Bridge-Container, SANE test, eSCL-Attrappe), lokal grün und in `bridge.yml` (amd64). Bilder 390/1280 hell und dunkel angesehen, axe ohne schwere Befunde |

Rot zuerst (lokal): `scan.test.ts` (Modul fehlte) und `scan.spec.ts` gegen den Stand ohne Seite (`scan-empty` nicht gefunden), für die Nachbesserung erneut (`scan-upload` nicht gefunden).

Im echten E2E sind nur zwei Antworten gestellt: leere Geräteliste und Serverfehler 500. Zustände, die sich nicht anhalten lassen (Laden, wartet, liest ein, überträgt, bricht ab, einzelne Fehlercodes), prüft `pwa/e2e-mock/dms-scan.spec.ts` mit gestellten Scan-Antworten (läuft in der CI mit dem Mock-E2E).

Nachbesserung Abnahme R1 (05.12.2026): Befunde B1 bis B11, rote Tests zuerst (`796ee4c`).

## Offen und Grenzen

- Kein Echtgerät (Probe macht der Nutzer).
- Keine Listenroute für Aufträge: ein beendeter Auftrag ist von einem anderen Browser aus nicht mehr zu sehen.
- Die Zeitangabe „10 Minuten“ ist der Standard von `BRIDGE_PAGE_WAIT_SECONDS`; die Seite kennt einen abweichenden Wert nicht.
- Zwei gleichnamige Geräte heißen weiter „(1)“, „(2)“.
- Kein Titel- oder Dokumenttyp-Feld beim Start (die API kann es); bei Bedarf eigene Karte.
- Das Mock-Backend (`dev:mock`) kennt die Scan-Routen nicht (die Mock-Tests stellen sie selbst).
- Betrieb, Lizenzhinweise, Ordner-Eingang: WP-BR4.
