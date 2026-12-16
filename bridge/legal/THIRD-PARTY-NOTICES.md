# Drittanbieter im Image der Scan-Bridge

Liegt im Image unter `/usr/share/doc/lab-hub-bridge/`. Keine Rechtsberatung.

| Bestandteil | Wie eingebunden | Lizenz | Text im Image |
| --- | --- | --- | --- |
| Swift-Laufzeit, Foundation, libdispatch | statisch im Programm | Apache-2.0 (mit Runtime Library Exception) | `third-party/swift/LICENSE.txt` (aus der Toolchain, die das Programm gebaut hat) |
| ICU 74 (Teil von Foundation) | statisch im Programm | Unicode License V3 | `third-party/icu/LICENSE` (unverändert aus `unicode-org/icu`, Marke `release-74-2`) |
| SANE (`scanimage`, `libsane1`), sane-airscan | eigene Prozesse bzw. deren Bibliotheken; das Programm linkt nicht dagegen | GPL-2.0-or-later, Teile mit SANE-Ausnahme oder anderen Lizenzen | `/usr/share/doc/<paket>/copyright`, `/usr/share/common-licenses/` |
| alle weiteren Ubuntu-Pakete (u. a. libcurl, Avahi, libpng) | Distributionspakete | je Paket | `/usr/share/doc/<paket>/copyright` |

Vollständige Liste mit Versionen: `sbom.cdx.json`. Bezug der Quelltexte: `SOURCE.md` und `sources.tsv`.
