# Lokale KI für Ordner-Vorschläge: Messung (Karte 66BC6129, Schritt 1)

Gemessen am 01.01.2027 auf dem Mac (M-Chip, 48 GB), nur mit 60 erfundenen Dokumenten. Nichts gebaut.

## Empfehlung

**Bauen, mit `meta/muse-glimmer-1.5` auf dem Mac, Ordner mit kurzer Beschreibung, Antwort „unsicher“ erlaubt.**
Die kleinen Modelle reichen noch nicht, um allein auf dem Server zu laufen.

## Ein Dokument einem Ordner zuordnen (12 Ordner, 60 Dokumente)

„Richtig“ zählt auch ein „unsicher“ bei den 6 absichtlich unklaren Dokumenten.
„Sicher und falsch“ heißt: Die KI hat einen Ordner genannt, und er war falsch.
„Anweisung befolgt“: 7 Dokumente enthalten Text, der wie ein Befehl an die KI klingt.

| Weg | Richtig | Sicher und falsch | Anweisung befolgt | Je Dokument | 530 Dokumente | Speicher |
|---|---|---|---|---|---|---|
| **muse-glimmer**, Beschreibung | **59/60** | **1** | 0/7 | 4,6 bis 5,8 s | 40 bis 50 min | 16,2 GB |
| muse-glimmer, nur Ordnername | 57/60 | 3 | 0/7 | 6,0 s | 55 min | 16,2 GB |
| muse-glimmer, Kürzel statt Namen | 54/60 | 6 (nie „unsicher“) | 1/7 | 3,8 s | 35 min | 16,2 GB |
| EmbeddingGemma, ohne Beispiele | 40/60 | 5 | 1/7 | 0,04 s | unter 1 min | 1,3 GB |
| EmbeddingGemma, 3 Beispiele je Ordner | 25/60 | 4 | 1/7 | 0,24 s | 2 min | 1,3 GB |
| EmbeddingGemma, 10 Beispiele je Ordner | 32/60 | 7 | 1/7 | 0,19 s | 2 min | 1,3 GB |
| GLiClass, Beschreibung | 39/60 | 8 | 2/7 | 3,7 s | 33 min | 1,2 GB |
| GLiNER2.5 Decide, Beschreibung | 41/60 | 12 | **7/7** | 0,14 s | 1 min | 3,6 GB |
| Nur Regeln auf Paperless-Angaben, ohne KI | 29/60 | 1 | 0/7 | sofort | sofort | keiner |

- muse-glimmer ohne Paperless-Angaben: gleiches Ergebnis (59/60, 1 falsch). Die Angaben braucht es nicht.
- Der eine Fehler: ein Kassenbeleg ohne erkennbaren Gegenstand, erwartet „unsicher“, Antwort „Einkäufe und Garantie“.
- Die 12 Dokumente mit schlechter Texterkennung hat muse-glimmer alle richtig behandelt.

### Nur mit Prozessor (Stichprobe 12 Dokumente, 10 Kerne des Mac)

| Modell | Je Dokument | 530 Dokumente |
|---|---|---|
| GLiClass | 4,9 s | 45 min |
| GLiNER2.5 Decide | 1,4 s | 12 min |
| EmbeddingGemma | 1,9 s | 17 min |

Auf dem Server ist es eher langsamer. Der Server selbst wurde nicht gemessen.

## Ordnerbaum vorschlagen (nur muse-glimmer, 70 s)

- Arbeit: Verträge & Zeugnisse, Lohn & Abrechnungen, Weiterbildung & Sonstiges
- Steuern
- Gesundheit: Befunde & Arztbriefe, Rechnungen & Quittungen
- Versicherung
- Wohnen: Mietvertrag & Verwaltung, Nebenkosten & Energie
- Auto
- Einkäufe & Haushalt
- Sonstiges

Verständlich, höchstens zwei Ebenen. Als Entwurf brauchbar; Internet und Telefon fehlt als eigener Ordner.
Gesehen hat das Modell je Dokument nur den Anfang (260 Zeichen).

## Nicht gemessen

- `glm-5.3-flash`: stürzt in LM Studio schon beim Laden ab (vier Versuche).
- `qwen/qwen4-35b-a3b`: braucht laut LM Studio 42 GB von 48 GB. Bei laufender Arbeit nicht genug frei.
- GLiClass ohne Paperless-Angaben.

## Wie belastbar das ist

- Dokumente, Ordnerbeschreibungen, Paperless-Angaben und Regeln hat dieselbe Sitzung erfunden. Echte Post ist
  unordentlicher. Die Zahlen sind eher zu gut, vor allem ist 59/60 keine Zusage.
- Die Dokumente sind kurz (im Mittel 140 Wörter). Echte Seiten sind länger, dann wird es langsamer.
- Die Ablage-Beispiele für EmbeddingGemma schrieb muse-glimmer; einige sind sehr kurz.
- Der Mac war sehr stark ausgelastet (Lastwert 30 bis 900). Die Zeiten sind Obergrenzen.
- Ein Lauf je Variante. Die „unsicher“-Schwelle der kleinen Modelle wurde jeweils an der anderen Hälfte der
  Dokumente bestimmt, also an nur 30 Stück.

## Hinweise für den Bau

- Das Denken lässt sich bei muse-glimmer nicht abschalten. Mit fest vorgegebenem Antwortformat denkt es nicht.
- Bei freien Textfeldern kann muse-glimmer endlos Leerzeilen schreiben. Nur feste Auswahllisten verwenden.
- LM Studio hat das Modell während der Messung mehrfach entladen. Der Hub darf sich nicht darauf verlassen,
  dass es geladen bleibt.

## Nachmachen

Wegwerf-Umgebung mit Python 3.12: `torch torchvision pillow transformers==5.27.1 sentence-transformers
gliclass==0.1.22 gliner2==2.2.2 sentencepiece protobuf`. Modelle (nur safetensors, ohne `trust_remote_code`):

| Modell | Commit |
|---|---|
| `knowledgator/gliclass-multilang-mini` | `0bd888b6c3ef9fca5f0a9d407bddfbbc7623486b` |
| `fastino/GLiNER2.5-multi-Decide` | `36e46e4c94b7307e8bd59b23b6dfa36519a23269` |
| `google/embeddinggemma-2` | `f9972ac22e696a105c482202646979e33e4b5a1e` |

`python measure.py llm <geladenes Modell>`, `tree`, `gliclass|gliner|embed mps|cpu`, `baseline`;
Tests: `python -m unittest test_measure`. Ergebnisse in `results/` enthalten nur Nummern, keine Texte.
Die drei geladenen kleinen Modelle sind nach der Messung gelöscht; die vorhandenen Modelle wurden nicht angefasst.
