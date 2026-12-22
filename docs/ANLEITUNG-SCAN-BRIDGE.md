# Anleitung: Scan-Bridge betreiben

Die Scan-Bridge verbindet einen Netzwerkscanner mit dem Hub. Sie läuft als Container auf einem Rechner im selben Netz wie der Scanner, baut nur ausgehende
Verbindungen zum Hub auf und öffnet keinen Port. Aufbau und Festlegungen: `SCAN-BRIDGE.md`. Beispiel: `deploy/bridge/`.

## 1. Voraussetzungen

- Linux-Rechner (amd64 oder arm64, z. B. ein Raspberry Pi mit 64-Bit-System) mit Docker und `docker compose`. Das Beispiel nutzt das **Host-Netz**; unter
  Docker Desktop (macOS, Windows) verhält sich das anders und ist nicht geprüft.
- Scanner mit eSCL („AirScan“) oder WSD und **fester IP-Adresse** (im Router reservieren).
- Hub per `https` erreichbar, mit einem Zertifikat, das öffentlich gültig ist (das Image kennt keine eigene Zertifizierungsstelle).
- Im Hub ist das Modul „docs“ eingeschaltet; du bist Owner oder Buchhaltung.
- **Platz:** rund 8 GB frei, denn das Image wird auf diesem Rechner selbst gebaut (Abschnitt 5). Das Swift-Baubild belegt entpackt 5 GB
  (Download 1,2 GB), das fertige Image 0,6 GB.

## 2. Token anlegen

In der PWA unter „docs“ → „API-Tokens“ ein Token mit der Berechtigung **„Scan-Bridge“** anlegen. Es wird nur einmal angezeigt. Die Seite „Scannen“ zeigt
dazu `HUB_URL` und `HUB_TENANT_ID` an, solange noch kein Scanner gemeldet ist.

## 3. Dateien anlegen

    git clone https://github.com/MagicalWig34653/lab-hub.git
    cd lab-hub/deploy/bridge
    cp .env.example .env                        # HUB_URL, HUB_TENANT_ID eintragen (BRIDGE_NAME optional)
    cp airscan.conf.example airscan.conf        # Scanner eintragen (Abschnitt 4)
    mkdir -m 0700 secrets
    (read -rsp 'Token: ' t; printf '%s\n' "$t" > secrets/hub-token)
    chmod 0644 secrets/hub-token                # der Container läuft als Nutzer 10001; schützend ist der Ordner (0700)

`.env`, `airscan.conf` und `secrets/` sind eigene Angaben und gehören nicht ins Git.

## 4. Geräte fest eintragen

Die Suche im Netz ist im Beispiel aus (`discovery = disable`), jedes Gerät steht in `airscan.conf`:

    [devices]
    "Flur-Scanner" = http://<IP des Scanners>/eSCL, eSCL

    [options]
    discovery = disable

Pfad und Protokoll hängen vom Gerät ab (üblich: `/eSCL` mit `eSCL`, bei WSD die Adresse des WSD-Dienstes mit `WSD`; siehe `sane-airscan(5)`).

## 5. Bauen, prüfen, starten

    export LABHUB_REVISION="$(git rev-parse HEAD)"   # steht danach in Image und SBOM
    docker compose build
    docker compose run --rm bridge devices           # zeigt die Geräte mit Quellen, Farben und Auflösungen
    docker compose up -d
    docker compose logs -f bridge

**Bauzeit:** gemessen auf einem arm64-Rechner mit 2 Kernen und 4 GB RAM etwa 20 Sekunden ohne Zwischenspeicher, wenn die Basis-Images schon da
sind; beim ersten Mal kommt ihr Download (1,2 GB) dazu. Auf einem Raspberry Pi ist die Zeit nicht gemessen, rechne mit deutlich länger. Reichen dort
Platz oder Arbeitsspeicher nicht, baue auf einem anderen Rechner **derselben Architektur** (`docker compose build`), übertrage das Image mit
`docker save lab-hub-bridge | ssh <Nutzer>@<Rechner> docker load` und starte dort mit `docker compose up -d --no-build`.

Kurz darauf erscheinen die Scanner in der PWA unter „docs“ → „Scannen“.

## 6. Betrieb

- **Aktualisieren:** `git pull`, dann wie Abschnitt 5 (`docker compose build`, `docker compose up -d`).
- **Gerät ändern:** `airscan.conf` anpassen, `docker compose restart bridge`.
- **Zwischenablage:** Fertige PDFs, die der Hub noch nicht angenommen hat, liegen im Volume `spool` (höchstens 24 h). `docker compose down -v` löscht sie.
- **Scan-Seiten** liegen während eines Auftrags in `/tmp` (Arbeitsspeicher). Für viele Seiten in Farbe braucht der Rechner entsprechend RAM.
- **Token tauschen:** neues Token anlegen, in `secrets/hub-token` schreiben, `docker compose restart bridge`, altes Token in der PWA widerrufen.
- Weitere Variablen (Grenzen, Wartezeiten): `SCAN-BRIDGE.md` Abschnitt 4; zusätzliche Variablen in `compose.yaml` unter `environment` eintragen.

## 7. Wenn etwas nicht geht

| Anzeichen | Prüfen |
| --- | --- |
| `devices` meldet „keine Geräte gefunden“ | Adresse und Pfad in `airscan.conf`; vom Rechner aus `curl http://<IP>/eSCL/ScannerCapabilities` |
| Start bricht ab: `airscan.conf` fehlt | Datei aus `airscan.conf.example` anlegen |
| `HUB_TOKEN_FILE fehlt oder ist nicht lesbar` | `secrets/hub-token` vorhanden, Modus 0644 |
| Scanner erscheinen nicht in der PWA | Log der Bridge; `HUB_URL` (https), `HUB_TENANT_ID`, Berechtigung „Scan-Bridge“ des Tokens |

## 8. Lizenzen und Weitergabe

Im Image liegen unter `/usr/share/doc/lab-hub-bridge/` die Lizenztexte, der Quellenhinweis (`SOURCE.md`, `sources.tsv`) und die SBOM (`sbom.cdx.json`):

    docker compose run --rm --entrypoint cat bridge /usr/share/doc/lab-hub-bridge/SOURCE.md

Das Image wird nicht veröffentlicht. Vor einer Weitergabe an Dritte: `LIZENZEN.md`, Abschnitt „Scan-Bridge“.

Ein Ordner-Eingang (Dateien aus einer Freigabe übernehmen) ist nicht gebaut; er hängt an der offenen Frage F-22 (`OFFENE-FRAGEN.md`).
