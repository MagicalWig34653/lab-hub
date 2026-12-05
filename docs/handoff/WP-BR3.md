# Übergabe WP-BR3: PWA „Scannen“

Stand 05.12.2026. Seite `/dms/scan` (Seitenleiste docs › Scannen, Berechtigung `dms.scan.use`). Kein Deploy.

## Was gebaut ist

- `pwa/src/lib/modules-impl/dms/ScanPage.svelte`, Logik `scan.ts`, Texte `messages-scan.ts` (de/en), API `dmsScanApi` in `client.ts`.
- Gerät, Quelle, Auflösung, Farbe (nur gemeldete Werte, Vorauswahl wie im Hub); Format wählt der Hub (A4, sonst erster Wert).
- Starten, nächste Seite, fertig, abbrechen; Fortschritt mit Seitenzahl, danach „Dokument öffnen“.
- Zustände: laden, kein Scanner, Hub-Fehler mit „Erneut versuchen“, Bridge offline (Start gesperrt), Gerät belegt, jeder Fehlercode mit eigenem Text.
- Abfrage: Auftrag alle 1,5 s, Geräte alle 5 s (kein Push, die Bridge spricht nur mit dem Hub).

## Akzeptanz und Belege

| AK | Beleg |
| --- | --- |
| BR3-1 | `pwa/e2e/scan.spec.ts`: test-Gerät Einzug 10 Seiten, nächste Seite, 20, fertig, Dokument; eSCL abbrechen ohne Dokument; Neuladen behält den Auftrag; genau ein Dokument in der Datenbank. Einheiten `scan.test.ts` |
| BR3-2 | derselbe Lauf: Bridge wird während eines Scans beendet (`docker kill`): Fehlertext, danach „offline“ und Start gesperrt. Bilder `docs/screenshots/br3/` |
| BR3-3 | `E2E_PWA=1 scripts/e2e-scan-bridge-sane.sh` (echter Hub, Bridge-Container, SANE test, eSCL-Attrappe), lokal grün und in `bridge.yml` (amd64). Bilder 390/1280 hell und dunkel angesehen, axe ohne schwere Befunde |

Rot zuerst (lokal): `scan.test.ts` (Modul fehlte) und `scan.spec.ts` gegen den Stand ohne Seite (`scan-empty` nicht gefunden), für die Nachbesserung erneut (`scan-upload` nicht gefunden).

Nur zwei Antworten sind im E2E gestellt: leere Geräteliste und Serverfehler 500.

## Offen und Grenzen

- Kein Echtgerät (Probe macht der Nutzer).
- Keine Listenroute für Aufträge: Wer den Browser wechselt, sieht den laufenden Scan nur als „belegt“; die Bridge schließt nach 600 s Wartezeit selbst ab.
- Kein Titel- oder Dokumenttyp-Feld beim Start (die API kann es); bei Bedarf eigene Karte.
- Das Mock-Backend (`dev:mock`) kennt die Scan-Routen nicht.
- Betrieb, Lizenzhinweise, Ordner-Eingang: WP-BR4.
