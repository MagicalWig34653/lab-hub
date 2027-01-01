# Probe: restic für die LAB-hub-Sicherung (Karte 79785115, 01.01.2027)

Grundlage (vor der Probe gelesen): beide Kommentare der Karte (01.01., 12:52 und 13:01 Ortszeit: Probenkatalog, Linos Ja zu
restic nach guter Probe) und in der Brain-Übergabe die HITL-Einträge 12:53 und 13:02 vom 01.01. (kein eigenes Löschen am Ziel
bauen, erst proben; Seite heißt weiter „Sicherung“).

## Ergebnis

**Empfehlung: umstellen auf restic.** Sicherung, Zurückspielen (über das vorhandene `deploy/restore.sh`), gestaffelte
Aufbewahrung, Abbruch und Sperre haben funktioniert. 30 Sicherungen brauchen am Ziel etwa ein Zwanzigstel des Platzes
von 30 Vollkopien. Vier Punkte muss der Umbau mitbringen (unten „Bedingungen“).

Probelauf: `probe.py` in diesem Ordner (Aufruf steht oben in der Datei). restic 0.20.0, PostgreSQL 17, SFTP über `sshd`,
S3 über `rclone serve s3`, alles auf 127.0.0.1 mit erfundenen Daten: 150 000 Textzeilen und 200 MB Zufallsbytes als
Dokumente (schlechtester Fall, wie Scans und PDF), je Sicherung 2 MB neue Dateien, 300 neue und etwa 200 geänderte Zeilen.

Kurz je Punkt (Einzelheiten unten):

- Aufbewahrung 7 Tage alle, 1 Monat täglich, 1 Jahr monatlich: von 203 Sicherungen über 500 Tage bleiben 62, 141 fallen weg; Aufräumen 1 s, Prüfung ohne Fehler.
- Zurückspielen: mit richtigem Passwort identisch (SFTP und S3); mit falschem (Code 12) oder ohne (Code 1) wird nichts geschrieben.
- Abbruch mittendrin (Sicherung und Aufräumen): Bestand bleibt heil, eine Sperre bleibt hängen, `restic unlock` löst sie.

## Platzbedarf am Ziel

„db“ = Dateien in der Datenbank (`OBJECT_STORE=db`), „Volume“ = Dateien auf der Platte. „Heute“ = jede Sicherung eine
volle Kopie (`pg_dump -Fc` mit Kompression, Dateien kopiert).

| Sicherungen | db restic | db heute | Volume restic | Volume heute |
|---|---|---|---|---|
| 1 | 248 MB | 236 MB | 210 MB | 208 MB |
| 10 | 335 MB | 2 465 MB | 283 MB | 2 171 MB |
| 30 | 430 MB | 8 083 MB | 349 MB | 7 118 MB |

- Zuwachs je Sicherung im Mittel: db 6,3 MB, Volume 4,8 MB.
- `pg_dump -Z0` lohnt: mit komprimiertem Dump als Quelle 12,7 MB Zuwachs statt 6,3 MB (Sicherungen 2 bis 10).
- Kompression von restic (erste Sicherung, db): ohne 558 MB, Vorgabe „auto“ 248 MB, „max“ 270 MB bei 1,1 GB RAM.
  **Vorgabe lassen.**
- Aufräumen (30 → 5 Sicherungen): 430 MB vorher, **Spitze 481 MB** (+12 %), 345 MB danach, 2 s.

**Preis:** Die eine Kopie auf dem Server wird mit `-Z0` größer: bei Dateien in der Datenbank 558 MB statt 303 MB (Faktor
1,8, weil Dateiinhalte im Dump als Hex-Text stehen), beim Volume 300 MB statt 267 MB. Platzprüfung und Warnung müssen damit rechnen.

## Dauer und Speicher (Mac, Apple Silicon, ohne Netz)

| Schritt | Zeit | RAM-Spitze |
|---|---|---|
| Sicherung (Folgelauf) | 1 bis 4 s | bis 270 MB |
| erste Sicherung nach SFTP / S3 | 2 s | 390 / 490 MB |
| erneute Sicherung ohne Änderung | unter 1 s, 0 MB übertragen | 67 MB |
| Bestand vollständig prüfen (`check --read-data`) | 2 s | 106 MB |

Lokaler Zwischenspeicher von restic: 3 MB. Die Zeiten sagen nichts über eine echte Leitung.

## Zurückspielen auf leerem Server

Neuer PostgreSQL-Server und leeres Verzeichnis, nur Ziel, Passwort, `restic restore` und `deploy/restore.sh`:

| Ziel | Art | Holen | `restore.sh` | Zeilen und Dateiblöcke gleich | Dateien gleich |
|---|---|---|---|---|---|
| SFTP | db | 2 s | 20 s | ja | – |
| SFTP | Volume | 2 s | 5 s | ja | ja |
| S3 | db | 1 s | 19 s | ja | – |
| S3 | Volume | 2 s | 6 s | ja | ja |

Der Aufbau der Sicherung (`db.dump`, `objects/`, Manifest) bleibt also; `restore.sh` braucht keine Änderung am Kern.

## Aufbewahrung

Erfundene Geschichte über 500 Tage (203 Sicherungen), Regel „7 Tage alle, 1 Monat täglich, 1 Jahr monatlich“:

| Regel | bleibt | fällt weg | älteste |
|---|---|---|---|
| A: `--keep-within 7d --keep-within-daily 1m --keep-within-monthly 1y` | 62 | 141 | 31.01.2026 |
| B: `--keep-within 7d --keep-daily 30 --keep-monthly 12` | 60 | 143 | 25.02.2026 |

- Uhr zwei Jahre vor (eine Sicherung mit Datum 2028): A behält alles wie zuvor, B verliert den ältesten Monat. Nichts wird leergeräumt.
- **Uhr zurück auf 2000: Die gerade gemachte Sicherung wird beim nächsten Aufräumen sofort gelöscht.**
- Sicherung einer zweiten Installation im selben Repository (anderer Host und Tag): unberührt.
- Eine Kopie des heutigen Uploads im selben Zielordner (`lab-hub-…`): nach allen Läufen unverändert.
- Nach dem echten Aufräumen: Prüfung ohne Fehler.

## Störfälle

| Fall | Ergebnis |
|---|---|
| Sicherung nach SFTP hart abgebrochen (`kill -9`) | keine halbe Sicherung im Bestand, eine Sperre bleibt; `check` verweigert (Code 11) bis `unlock`; nächste Sicherung läuft, Prüfung mit Datenlesen ohne Fehler |
| Aufräumen hart abgebrochen (`prune`, lokales Repository, `prunekill.py`) | Sperre bleibt, nächstes `prune` verweigert (Code 11); nach `unlock` läuft es durch, Prüfung ohne Fehler, Zurückspielen identisch |
| SFTP nicht erreichbar | sofort Fehler (Code 1) mit klarer Meldung |
| S3 nicht erreichbar | **nach 400 s noch in Wiederholung**, vom Skript beendet |

Beim Aufräumen über SFTP (`probe.py`) war `prune` schon fertig, bevor der Abbruch kam; darum der eigene Lauf auf einem lokalen
Repository (60 MB Müll in halb genutzten Paketen, Abbruch nach 7 s, dann `prune` → `unlock` → `prune` → `check --read-data`).

## Passwort

- Ohne Passwort oder mit falschem: keine Wiederherstellung, nichts wird geschrieben. Falsch: Code 12 „wrong password or no key found“.
- Es gibt keinen Rettungsweg. Ein zweites Passwort (`restic key add`) öffnet dasselbe Repository und eignet sich als Wiederherstellungsschlüssel.
- Wo es liegt (Vorschlag): die App erzeugt es, speichert es wie die anderen Ziel-Zugänge verschlüsselt (SecretBox) und zeigt
  es genau in der Einrichtung. Weiter geht es erst, wenn die Person es zur Probe eingibt („getrennt gesichert“).
  **Die gespeicherte Fassung liegt in der gesicherten Datenbank und hilft bei Totalverlust nicht.**

## Bedingungen für den Umbau

1. **Uhr prüfen:** Ist die Uhr älter als die neueste Sicherung, weder sichern noch aufräumen, sondern rot melden.
2. **Sperre:** Vor dem Aufräumen `restic unlock` (entfernt nur verwaiste Sperren). Ein Container bekommt bei jedem Start einen
   neuen Rechnernamen; dann gilt eine Sperre erst nach 30 Minuten als verwaist (restic-Dokumentation, hier nicht geprüft).
   Mit festem `hostname` im Dienst vermeidbar.
3. **Zeitgrenze:** Bei nicht erreichbarem S3 versucht restic minutenlang weiter. Der Dienst braucht eine eigene Grenze.
4. **Feste Kennung:** immer `--host` und ein Tag je Installation, Aufräumen mit `--group-by host,tags`, sonst zählt jeder
   Container-Neustart als eigene Reihe.

Offen bleibt: Wer die Zugangsdaten vom Server hat, kann das Repository löschen (restic räumt selbst auf, braucht also
Löschrechte). Die Schnappschüsse der Storage Box bleiben der Schutz dagegen; bei S3 wäre es Versionierung oder Object Lock.

## Lizenz und Image

- Lizenz BSD-2-Clause (gehört in die Drittlizenzen).
- Offizielle Programme 0.20.0, Prüfsummen bestätigt, statisch gelinkt: amd64 39,1 MB (gepackt 12,6 MB), arm64 36,0 MB
  (gepackt 11,3 MB). Im Image also rund +40 MB unkomprimiert. Ubuntu 22.04 liefert per `apt` nur eine alte Version, besser die
  offizielle Datei mit fester Prüfsumme.
- SFTP braucht wie heute `openssh-client`; Passwort-Anmeldung über `SSH_ASKPASS`. Geprüft: Anlegen eines Repositories mit Passwort-Anmeldung über
  `SSH_ASKPASS` (gegen `rclone serve sftp`).

## Nicht geprüft

- Die Linux-Programme im echten Image (amd64, arm64) wurden nicht gestartet: Die Warteschlange für Docker-Läufe war voll,
  die Probe lief darum nativ auf dem Mac.
- Keine echte Storage Box, kein echter S3-Anbieter, keine Leitung; Garage (S3-Testserver des Repos) nicht mit restic.
- Volles Ziel, sehr große Bestände (GB-Bereich), Sperre eines anderen Rechners.
- Verschlüsselte Zugänge und die App selbst: kein Umbau in dieser Probe.
