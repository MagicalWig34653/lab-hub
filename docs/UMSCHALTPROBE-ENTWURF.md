# Schnittstelle der Umschaltprobe (entschieden, Hub-Teil umgesetzt)

Stand 02.12.2026, WP-R4c-Rest. **Status: entschieden am 02.12.2026 (U-1 bis U-4, Abschnitt 8); Hub-Teil der Gerätebestätigung umgesetzt (WP-R4, Migration `invoice_040_sync_devices`), App-Seite offen.** Das Dokument ändert das App-Repo nicht. Es beschreibt, wie die App den Wechsel vom iCloud-Abgleich zum Hub (F-09, F-10, [RECHNUNGS-SYNC.md](RECHNUNGS-SYNC.md) Abschnitt 5) vorab proben und danach belegen kann. Alle Annahmen sind als solche gekennzeichnet; Die Entscheidungen stehen in Abschnitt 8.

## 1. Ziel und Abgrenzung

Die **Umschaltprobe** ist ein vollständiger, folgenloser Durchlauf des Wechsels mit dem echten Bestand einer App-Installation, bei dem der Hub nichts Fachliches schreibt und iCloud nicht abgeschaltet wird. Sie beantwortet vor dem eigentlichen Wechsel drei Fragen:

1. Lässt sich der Bestand verlustfrei abbilden (Belege, Nummern, Zähler, Summen, Original-PDFs, Kontakte, Zahlungen, Verknüpfungen)?
2. Kann die App den Schreibstopp auf **allen** beteiligten Geräten belegen (offener Punkt aus R4b, AK-R4b-4)?
3. Führt der laufende Abgleich nach dem Wechsel (Änderungs-Feed, `If-Match`, `client_ref`) zu demselben Bestand wie in der App?

Nicht Teil dieses Entwurfs: Layouts (R6e), der Rückwechsel vom Hub nach iCloud (eigene geprüfte Migration), Mehrmandanten-Zuordnung in der App-Oberfläche.

## 2. Was der Hub schon bietet

| Baustein | Stand | Fundstelle |
| --- | --- | --- |
| Manifest `invoice-sync/v1`, Probelauf (`POST /sync/runs`), Blobs, Prüfung, Übernahme mit `Idempotency-Key`, Wiederaufnahme | umgesetzt (R4b) | RECHNUNGS-SYNC.md Abschnitt 3 |
| Gerätezugang je Modul und Mandant, widerrufbar | umgesetzt (AB1) | `docs/handoff/WP-AB1.md` |
| Änderungs-Feed mit Cursor, Arten `document`, `contact`, `payment`, `link`, `core_link`, Leserecht je Art, Löschmarker, Cursor-Ablauf (`410`) | umgesetzt (R4c, R4c-Rest) | RECHNUNGS-SYNC.md Abschnitt 4 |
| `If-Match` auf Entwürfe (`412`), `client_ref` für Offline-Entwürfe, Nummer erst beim Online-Finalisieren | umgesetzt (R4c) | RECHNUNGS-SYNC.md Abschnitt 4 |

Der Probelauf von R4b ist bereits die technische Hälfte der Umschaltprobe (schreibt nichts Fachliches). Es fehlen die **Gerätebestätigung**, der **Rückvergleich** und der **Übergang zum Feed**.

## 3. Ablauf (Zustandsmodell der App)

```
bereit ─▶ eingefroren ─▶ probe_ok ─▶ übernommen ─▶ abgeglichen ─▶ freigegeben (Hub-Modus)
   │          │             │            │              │
   └──────────┴─────────────┴────────────┴──────────────┴─▶ abgebrochen (vor „übernommen“ folgenlos)
```

| Zustand | Bedingung zum Eintritt | Wirkung im Hub | Rückweg |
| --- | --- | --- | --- |
| `bereit` | Hub-Adresse, Anmeldung, Zielmandant bestätigt, `GET /sync/versions` enthält `invoice-sync/v1` | keine | – |
| `eingefroren` | App hat iCloud vollständig abgeglichen, alle bekannten Geräte haben den Schreibstopp bestätigt (Abschnitt 4), Manifest ist erzeugt (`snapshot_id`) | keine | Verwerfen, Schreibstopp aufheben |
| `probe_ok` | `POST /sync/runs`, alle Blobs, `POST /runs/{id}/check`: `can_commit = true`, keine blockierende Meldung, Warnungen vom Nutzer quittiert | Staging-Daten, befristet 24 h | Verwerfen oder Ablauf (`410 sync_expired`) |
| `übernommen` | `POST /runs/{id}/commit` mit `manifest_sha256`, `report_sha256`, `Idempotency-Key`; Abschlussbeleg gelesen | Belege, Zähler, Dateiverweise geschrieben | **kein automatischer Rückweg**; Rückwechsel nur als eigene Migration |
| `abgeglichen` | Rückvergleich (Abschnitt 5) ohne Abweichung, Start-Cursor des Feeds gesichert | keine weiteren | wie oben |
| `freigegeben` | iCloud für diese Daten auf allen Geräten aus, App im Hub-Modus (Finalisieren nur online) | – | Rückwechsel (eigene Migration) |

Ein Verbindungsabbruch ist in jedem Zustand ein Wiederaufnehmen, kein Neuanfang: Probelauf, Blobs, `check` und `commit` sind idempotent (R4b), der Zustand wird am Gerät gemeinsam mit `run_id`, `snapshot_id` und Prüfsummen gespeichert.

## 4. Gerätebestätigung (umgesetzt im Hub, WP-R4)

**Problem.** Der Hub kann nicht wissen, ob ein anderes Gerät noch über iCloud schreibt. Heute steht dazu nur ein Satz im Vertrag. Ohne Beleg darf der Wechsel nicht behauptet werden (RECHNUNGS-SYNC.md, Annahmen).

**Vorschlag.** Die App erfasst vor dem Einfrieren je beteiligtem Gerät eine Bestätigung und reicht sie dem Hub als **Teil des Probelaufs** nach. Der Hub speichert sie am Lauf, wertet sie aus und zeigt sie im Prüfbericht; er erzwingt sie nur, wenn die Betreiberin oder der Betreiber es einschaltet (Abschnitt 8, Frage U-2).

Route (umgesetzt, `contracts/openapi.yaml` `confirmInvoiceImportDevice`):

```
PUT /api/v1/tenants/{tenant}/invoice/sync/runs/{run_id}/devices/{device_ref}
Authorization: AB1-Gerätetoken, Rolle Owner oder Buchhaltung
{
  "device_name": "…",                       // Anzeige, kein Schlüssel
  "icloud_synced_at": "2026-12-02T10:00:00Z",   // letzter vollständiger iCloud-Abgleich dieses Geräts
  "last_local_write_at": "2026-12-02T09:58:12Z", // letzter lokaler Schreibzugriff auf Rechnungsdaten
  "write_stop": true,                       // Gerät schreibt bis zur Freigabe nichts mehr
  "store_digest": "<64 Hex>"                // Prüfsumme über den lokalen Bestand (Regel unten), kleingeschrieben, ohne Präfix
}
→ 204
```

Regeln:

- `device_ref` ist eine von der App vergebene stabile UUID des Geräts; sie ist an den Lauf und Mandanten gebunden, nicht an das Gerätetoken.
- `store_digest` ist die SHA-256 (hexadezimal, klein) über die aufsteigend sortierten Zeilen `origin_ref:updated_at` der Belege des lokalen Bestands, durch ein einzelnes Zeilenumbruchzeichen getrennt (kein abschließender Umbruch; `updated_at` genau wie im Manifest). Haben alle Geräte denselben Digest wie das Manifest, ist der iCloud-Abgleich vollständig. Weicht ein Gerät ab, erscheint im Bericht die Meldung `device_store_differs` (blockierend); der Wechsel bleibt stehen.
- Im Prüfbericht stehen `devices[]` (`device_ref`, `device_name`, `icloud_synced_at`, `last_local_write_at`, `write_stop`, `digest_matches`; ohne Altersangabe, damit der Berichts-Hash stabil bleibt) und `devices_confirmed` (Geräte mit Schreibstopp und passender Prüfsumme). Meldet kein Gerät: `device_unconfirmed` (Warnung; blockierend mit der Betreibereinstellung `INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION=true`, U-2). Ein gemeldetes Gerät ohne Schreibstopp ergibt `device_write_stop_missing`, eines mit abweichender Prüfsumme `device_store_differs`; beide blockieren immer (`can_commit = false`, `commit` ergibt `409 sync_blocked`). Der Bericht ändert sich erst beim nächsten `check`; der `commit` verlangt den `report_sha256` des aktuellen Berichts.
- Der Hub speichert nur Bezeichnung, Zeiten, Flag und Digest, nie Belegdaten. Die Bestätigung verfällt mit dem Lauf (U-4), wird beim Commit entfernt und der Abschlussbeleg hält nur `devices_confirmed`. Fehler: `409 sync_committed` nach dem Commit, `410 sync_expired` nach Ablauf, `404` für fremde Läufe, `422` für ungültige Eingaben, höchstens 20 Geräte je Lauf.

## 5. Rückvergleich nach der Übernahme

Der Abschlussbeleg (`status: committed`) genügt dem Hub, nicht der App. Die App vergleicht im Zustand `übernommen` je Beleg und je Serie ihren Stand mit dem Hub, **bevor** iCloud abgeschaltet wird:

| Prüfung | Quelle App | Quelle Hub | Bei Abweichung |
| --- | --- | --- | --- |
| Zuordnung `origin_ref` → Hub-ID | Manifest | Abschlussbeleg | Wechsel anhalten |
| Nummer, Belegdatum, Status | lokaler Stand | `GET documents/{id}` | anhalten |
| Summen (Netto, Steuer, Brutto, je Steuersatz) | gespeicherte Werte | Beleg | anhalten (der Hub rechnet historische Beträge nicht um) |
| Original-PDF | SHA-256 und Größe | Anhangsmetadaten | anhalten |
| Zählerstand je Serie und Zeitraum | `last_value` | `counter_plan` des Prüfberichts, danach der Zähler des Hubs | Hub-Wert muss ≥ App-Wert sein, sonst anhalten |
| Kontakte, Zahlungen, Verknüpfungen | lokaler Stand | Feed ab Cursor 0 (siehe unten) | je Art sichtbar machen |

Die Zuordnung der weiteren Arten läuft über den Feed: Die App liest **nach** der Übernahme den Feed ohne Cursor (Gesamtstand) mit allen Arten, die ihre Rolle lesen darf, vergleicht die Daten mit ihrem eingefrorenen Bestand und speichert danach `next_cursor` als Start des laufenden Abgleichs. Das Recht je Art kann eine Art mit `403` verweigern; die App behandelt das als „Art nicht abgleichbar“ und meldet es, statt die Art als leer zu werten.

**Annahme.** Kontakte, Zahlungen und Verknüpfungen aus der App kommen in R4b noch nicht über das Manifest (RECHNUNGS-SYNC.md, Annahmen). Bis dazu ein Vertrag besteht, gleicht der Rückvergleich sie nur gegen den Hub-Bestand ab (Frage U-3).

## 6. Übergang zum laufenden Abgleich

1. Nach `abgeglichen` gilt: genau **ein** Abgleichziel je Mandant, der Hub.
2. Die App liest den Feed mit dem gespeicherten Cursor, wendet Einträge anhand `rev` idempotent an und speichert Daten und Cursor in einem Schritt.
3. Schreibende Änderungen am Entwurf senden `If-Match: <rev>`; `412` zeigt dem Nutzer einen Konflikt, es wird nichts überschrieben.
4. Offline angelegte Entwürfe tragen `client_ref` (UUID), der Hub legt je `client_ref` genau einen Beleg an. Finalisiert wird nur online; die Nummer vergibt der Hub.
5. `410 cursor_expired` heißt: ohne Cursor neu beginnen und den Bestand mit dem Gesamtstand abgleichen. Fehlende Einträge im Gesamtstand löschen nichts; Löschungen kommen nur als Löschmarker.

## 7. Abnahme der Probe (Testmatrix, synthetische Daten)

Die App liefert dazu synthetische Bestände, nie echte. Jede Zeile ist ein Test in der App-Seite (und, soweit der Hub beteiligt ist, mit dem echten Hub):

| Nr. | Szenario | Erwartung |
| --- | --- | --- |
| U1 | Zwei Mandanten mit gleicher Quell-ID, Nummer und Serie (Beispiele in `contracts/invoice-sync/v1/examples/`) | kein Mandanten-Übersprechen, getrennte Berichte |
| U2 | Verbindungsabbruch nach jedem Schritt (Probelauf, Blob 1, Blob n, `check`, `commit`) | Wiederaufnahme ohne Doppel, gleicher Abschlussbeleg |
| U3 | Zweites Gerät hat den Schreibstopp nicht bestätigt | Wechsel bleibt in `eingefroren`, kein `commit` |
| U4 | Zweites Gerät hat nach dem Einfrieren geschrieben (`store_digest` weicht ab) | `device_store_differs`, Wechsel bleibt stehen |
| U5 | Bestand mit finalen Belegen, Summenabweichung von 1 Cent (historisch) | `totals_mismatch` als Warnung, Werte unverändert übernommen |
| U6 | Zählerplan: Nummer über dem deklarierten Zähler | Hub-Zähler ≥ Nummernzähler, Rückvergleich grün |
| U7 | Gerätetoken eines anderen Moduls oder Mandanten, widerrufenes Token | `401`/`404`, keine Daten |
| U8 | Rolle ohne Zahlungsrecht | Feed ohne `payment`, ausdrücklich verlangt `403`, App meldet „nicht abgleichbar“ |
| U9 | Feed nach der Übernahme: Gesamtstand, dann Änderung am Hub (PWA), Fortsetzung am Cursor | jedes Objekt einmal mit höherer `rev`, keine Lücke |
| U10 | Zwei Geräte ändern denselben Entwurf (zweites mit altem `rev`) | `412`, kein stilles Überschreiben |
| U11 | Offline-Entwurf mit `client_ref` wird zweimal gesendet (auch über zwei Hub-Instanzen) | genau ein Beleg, Nummer erst beim Online-Finalisieren |
| U12 | Cursor älter als die Aufbewahrungsfrist der Löschmarker | `410`, Neubeginn, kein stilles Verpassen von Löschungen |
| U13 | Probe wiederholt mit demselben Manifest nach 24 h | `410 sync_expired`, neues Einreichen möglich |

## 8. Entscheidungen (Lino, 02.12.2026: „Alle vier Empfehlungen übernehmen“)

- **U-1 entschieden: kein eigener Lauftyp.** Vorschlag war: Die Umschaltprobe ist ein normaler Probelauf aus R4b plus Gerätebestätigung (kein eigener Lauftyp). Alternative: eigener Lauftyp `rehearsal`, der nie `commit` zulässt. Empfehlung: kein eigener Typ; ein Lauf ohne `commit` ist schon folgenlos.
- **U-2 entschieden: Standard Warnung, Pflicht per Betreibereinstellung** (`INVOICE_SYNC_REQUIRE_DEVICE_CONFIRMATION`, Standard aus). Empfehlung war: Standard Warnung, per Betreibereinstellung Pflicht. Ohne Bestätigung darf die App den Wechsel nicht selbst freigeben (Vertrag, Annahmen).
- **U-3 entschieden: Manifest v1.1 nach Prüfung der App-Beispiele** (noch nicht umgesetzt: die App-Beispiele liegen im App-Repo und wurden nicht gelesen; v1.1 und Hub-Seite folgen als eigenes Paket, bis dahin gleicht der Rückvergleich diese Arten gegen den Hub-Bestand ab). Das Manifest v1 enthält sie nicht. Entweder v1.1 (neue Felder brauchen laut Vertrag einen zuvor ausgehandelten Vertrag) oder die Übernahme über die normalen API-Routen mit `client_ref`-Schlüsseln. Empfehlung: v1.1 des Manifests nach Prüfung der App-Beispiele.
- **U-4 entschieden: Bestätigung verfällt mit dem Lauf (24 h).** Vorschlag war: mit dem Lauf verfallen lassen (24 h), Abschlussbeleg hält nur die Zählung `devices_confirmed`.

## 9. Stand der Umsetzung und nächste Schritte

1. Hub (**erledigt**, WP-R4): Route aus Abschnitt 4, Erweiterung des Prüfberichts, Tests U3, U4 und U7 sowie Ablauf, Betreibereinstellung und Migration in `InvoiceSyncDeviceTests` (zwei Instanzen).
1a. Hub (offen, U-3): Manifest v1.1 für Kontakte, Zahlungen, Verknüpfungen, sobald die App-Beispiele geprüft sind.
2. App (anderes Repo): Zustandsmodell aus Abschnitt 3, Adapter, Tests U1, U2, U5 bis U13 mit synthetischen Beständen.
3. Gemeinsame Abnahme der Matrix aus Abschnitt 7 gegen einen Hub-Stack (`scripts/`-Lauf mit erfundenen Daten).
