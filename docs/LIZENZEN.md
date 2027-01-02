# Lizenzen und Abhängigkeitsprüfung

Stand: 04.12.2026 (WP-H1: F-03 als offene Rechtsfrage, Inventar, Lizenzprüfung mit Test in der CI). Das SPDX-Inventar aller Abhängigkeiten und die SBOM stehen im Abschnitt „SPDX-Inventar und SBOM“ am Ende; die übrigen Abschnitte sind die Prüfbefunde der einzelnen WPs. Keine Rechtsberatung; die Rechtsfrage ist **nicht abschließend geklärt**.

## Images sind öffentlich (Stand 31.12.2026, keine Rechtsberatung)

Die Images `ghcr.io/<owner>/lab-hub` (API mit PWA) und `…-worker` sind öffentlich. Jedes Image bringt unter `/usr/share/doc/lab-hub/` mit:

| Datei | Inhalt | entsteht |
| --- | --- | --- |
| `LICENSE` | AGPL-3.0 (lab-hub) | Repo |
| `legal/THIRD-PARTY-LICENSES.txt` | alle Lizenz- und NOTICE-Dateien der SwiftPM-Pakete, im API-Image auch der npm-Pakete | im Build (`scripts/collect-licenses.mjs`) |
| `legal/third-party/swift/`, `legal/third-party/icu/` | statisch gelinkte Swift-Laufzeit und ICU | Build bzw. Repo |
| `legal/packages.tsv` | alle installierten Ubuntu-Pakete mit Version, Quellpaket und Archiv-Adresse | im Build (`scripts/image-package-list.sh`) |
| `legal/SOURCE.md` | Quellhinweis | Repo |

- **Der Build bricht ab**, wenn einem SwiftPM- oder npm-Paket der Lizenztext fehlt, ein Ubuntu-Paket keine `copyright`-Datei hat oder sich die ICU-Hauptversion ändert. Optionale npm-Pakete (native Programme der Build-Werkzeuge) gelangen nicht ins Image und zählen nicht mit.
- npm-Pakete ohne eigene Lizenzdatei: Text unter `legal/npm-texts/<name>.txt` (aus dem Upstream-Repository; `is-reference` und `locate-character` haben auch dort keine, dort steht der MIT-Standardtext mit Verweis auf `package.json`).
- **Release:** `lab-hub-licenses-<tag>.tar.gz` enthält diese Dateien aus beiden Images je Architektur (`scripts/export-image-licenses.sh`).
- Prüfung: `scripts/image-licenses-smoke.sh` in der CI (beide Architekturen), `scripts/collect-licenses.test.mjs`.
- Ältere Sätze weiter unten, nach denen eine Weitergabe der Hub-Images noch nicht erfolgt ist, sind damit überholt. Die Scan-Bridge bleibt unveröffentlicht.

## F-03 BoringSSL: offene Rechtsfrage (WP-H1, Stand 04.12.2026)

> **Offene Rechtsfrage, keine Rechtsberatung, keine rechtliche Freigabe.** Dieser Abschnitt hält nur technische Befunde und ihre Quellen fest. Ob die Lizenzlage für Betrieb und Weitergabe des Hubs (AGPL-3.0-only) ausreicht, ist **nicht abschließend bewertet**; das entscheidet der Nutzer, im Zweifel nach Rücksprache mit einer Fachperson (`OFFENE-FRAGEN.md` im Quell-Repository F-03).

**Technischer Befund** (Checkouts der in `backend/Package.resolved` aufgelösten Revisionen, Zählung über `*.c *.cc *.h *.S *.inc`, Befehle wie im nächsten Abschnitt):

| Träger (gelinkt) | Gebündelte BoringSSL-Revision (`hash.txt`) | Dateien | Header „OpenSSL license“ | Apache-2.0-Header | Lizenztext im Image (`legal/`) |
| --- | --- | --- | --- | --- | --- |
| `swift-nio-ssl` 2.37.6 (`Sources/CNIOBoringSSL`, alle Plattformen) | `8eb25be6fa18d475291122887a7bccd3762ff236` | 666 | 0 | 534 | ja (`legal/third-party/boringssl/LICENSE`, Upstream-NOTICE/LICENSE von swift-nio-ssl) |
| `swift-crypto` 4.5.2 (`Sources/CCryptoBoringSSL`, laut `Package.swift` nur unter Linux, Android, Windows, WASI, OpenBSD gebaut, also in den Images) | `0226f30467f540a3f62ef48d453f93927da199b6` | 621 | 0 | 491 | ja seit 04.12.2026 (`legal/third-party/swift-crypto/LICENSE.txt` und `NOTICE.txt` unverändert; die BoringSSL-`LICENSE` dieser Revision ist byte-gleich zu `legal/third-party/boringssl/LICENSE`) |

- In keiner der beiden Kopien steht ein Urhebervermerk von Eric Young. Die Fundstellen mit „SSLeay“ (6 bzw. 7 Dateien) sind ausschließlich Namen alter Programmierschnittstellen (`SSLeay_version`, `RAND_SSLeay`, Präfix-Symbole), keine Lizenz- oder Urhebervermerke.
- Die SBOM führt beide Kopien als eigene Komponenten (`pkg:generic/boringssl@<Revision>`, Lizenz Apache-2.0). `scripts/generate-sbom.mjs` liest die Revision aus `hash.txt` und scheitert, sobald eine Quelldatei einer gebündelten Kopie wieder den Header „Licensed under the OpenSSL license“ trägt; `scripts/check-third-party-notices.sh` prüft zusätzlich die ausgelieferten Lizenzdateien für `swift-nio-ssl` und `swift-crypto` (Version, Prüfsummen, Upstream-Gleichheit, BoringSSL-Revision; Tests: `scripts/test-third-party-notices.sh`).

**Quellen:**

- Lizenzumstellung von BoringSSL auf Apache-2.0: Upstream-Commit `33d1049b1f730d2725bb09b2256fd5fe4c46b17e` „Switch the license to Apache 2.0, matching OpenSSL upstream“, <https://boringssl.googlesource.com/boringssl/+/33d1049b1f730d2725bb09b2256fd5fe4c46b17e>.
- Lizenztext der gebündelten Revisionen: <https://boringssl.googlesource.com/boringssl/+/8eb25be6fa18d475291122887a7bccd3762ff236/LICENSE> (wörtlich in `legal/third-party/boringssl/LICENSE`) und <https://boringssl.googlesource.com/boringssl/+/0226f30467f540a3f62ef48d453f93927da199b6/LICENSE>.
- Träger: <https://github.com/apple/swift-nio-ssl/tree/2.37.6> (Revision `15e0b9e495786807272dd4891fa4bac76aa43034`; die Upstream-`NOTICE.txt` nennt noch „Combination ISC and OpenSSL license“, siehe `legal/THIRD-PARTY-NOTICES.md`) und <https://github.com/apple/swift-crypto/tree/4.5.2> (`LICENSE.txt` Apache-2.0, `NOTICE.txt`).
- Lizenzwechsel von OpenSSL auf Apache-2.0 ab OpenSSL 3.0, auf den sich der BoringSSL-Commit beruft: <https://www.openssl.org/blog/blog/2017/03/22/license/>.
- Einordnung Apache-2.0 als mit GPLv3 vereinbar (Liste der FSF): <https://www.gnu.org/licenses/license-list.html#apache2>. Die Übertragung auf AGPL-3.0-only ist hier nicht bewertet.

**Offen (Rechtsfrage, nicht technisch zu entscheiden):**

1. Reicht die Upstream-Umstellung auf Apache-2.0 für die gebündelten Kopien aus, insbesondere für Altcode, der vor der Umstellung unter OpenSSL-/SSLeay-Lizenz stand, und für die 132 bzw. 130 Dateien ohne eigenen Lizenzheader?
2. Ist die Kombination Apache-2.0 (statisch gelinkt) mit AGPL-3.0-only für Weitergabe von Images und Quelltext so in Ordnung, wie es die FSF-Liste für GPLv3 nahelegt?
3. ~~Lizenz- und NOTICE-Text von `swift-crypto` und seiner BoringSSL-Kopie (Revision `0226f304`) in `legal/`?~~ **Aufgenommen** (Entscheidung des Nutzers 04.12.2026): `legal/third-party/swift-crypto/` unverändert, Erläuterung in `legal/THIRD-PARTY-NOTICES.md`, geprüft durch `scripts/check-third-party-notices.sh`. Die übrigen Punkte bleiben offen; ein Deploy oder eine Image-Weitergabe ist nicht erfolgt.
4. Die Build-Abhängigkeit `argparse` (Python-2.0, nur Build-Zeit der PWA) ist im Gegensatz zu MPL-2.0 und OFL-1.1 nicht gesondert bestätigt.

## Befund BoringSSL in `swift-nio-ssl` (WP-K0, F-03, historisch)

- Aufgelöste Version: `swift-nio-ssl` 2.37.5 (Revision `322f3c2a4a21df31c84ca416bf65ee5e9059e440`, `backend/Package.resolved`). Das ist zugleich der neueste Tag (`git ls-remote --tags`, 01.11.2026).
- Gebündelte BoringSSL-Revision laut `Sources/CNIOBoringSSL/hash.txt`: `817ab07ebb53da35afea409ab9328f578492832d`.
- Quelldateien (`*.c *.cc *.h *.S *.inc`) in `Sources/CNIOBoringSSL`: **643**.
- Davon mit Header „Licensed under the OpenSSL license“: **323** (kritisch laut AGENTS.md; die Datei-Header der gebündelten Kopie tragen den Upstream-Stand vor der Apache-Umstellung bzw. wurden nicht umgestellt).
- Dateien mit „Licensed under the Apache“: **0**.
- Dateien mit ISC-Text („Permission to use, copy, modify“): 200 (unkritisch).
- Dateien mit „Eric Young“: 0; mit „SSLeay“ oder „Eric Young“ zusammen: 8 (Erwähnungen im Text, Einzelprüfung offen).
- Das Repo-`LICENSE.txt` von `swift-nio-ssl` ist Apache-2.0.

Befehle (Checkout im Scratch-Pfad, `D=…/checkouts/swift-nio-ssl/Sources/CNIOBoringSSL`):

```
find $D -type f \( -name '*.c' -o -name '*.h' -o -name '*.cc' -o -name '*.S' -o -name '*.inc' \) | wc -l
grep -rl "OpenSSL license" $D | wc -l
grep -rlE "Licensed under the Apache" $D | wc -l
grep -rlE "Permission to use, copy, modify" $D | wc -l
```

## Neue Abhängigkeiten WP-K1 (01.11.2026, geprüft anhand der Lizenzdateien der Checkouts, keine Rechtsberatung)

| Paket | Fixierung | Lizenz | Hinweis |
| --- | --- | --- | --- |
| `swift-server/webauthn-swift` | Commit `909cf4193cde7d64196553c4245ab647a68aaaca` (1.0.0-beta.1), `revision:`-Pin in `Package.swift` | Apache-2.0 (mit NOTICE) | Beta (F-04); nur über `PasskeyService` genutzt. Apache-2.0 ist mit AGPLv3 kompatibel. |
| `unrelentingtech/SwiftCBOR` | Commit `fd929a6d8f7651ce0f63fc99397fd5762358cc29` (0.6.0) | Unlicense (gemeinfrei) | Transitiv von webauthn-swift; direkt genutzt für die Bindung der attestierten Credential-ID. |
| `apple/swift-crypto` | Bereich `3.8.1..<5.0.0`, aufgelöst 4.5.2 (vorher transitiv 5.0.3) | Apache-2.0 | Direkte Abhängigkeit (SHA-256, Tests: P-256); webauthn-swift verlangt `<5.0.0`, daher Rückstufung von 5.0.3. |

Schluss BoringSSL (Stand 01.11.2026, historisch): Bei 2.37.5 war der Befund offen, weil 2.37.5 damals die neueste Version war. Der technische Befund (Altheader) ist mit der Aktualisierung vom 20.11.2026 beseitigt (nächster Abschnitt); die Rechtsfrage bleibt offen (Abschnitt „F-03 BoringSSL: offene Rechtsfrage“).

## Update BoringSSL-Befund (WP-H1, 20.11.2026, Freigabe durch den Nutzer; keine Rechtsberatung)

- Pin: `swift-nio-ssl` **2.37.6** (Revision `15e0b9e495786807272dd4891fa4bac76aa43034`, `backend/Package.resolved`; nur diese Zeile des Lockfiles geändert, `swift package update swift-nio-ssl`). Beide Dockerfiles bauen mit `--force-resolved-versions`, das Lockfile ist damit für Images verbindlich.
- Gebündelte BoringSSL-Revision (`hash.txt`): `8eb25be6fa18d475291122887a7bccd3762ff236` (vorher `817ab07e`). Quelldateien: 666.
- Dateien mit Header „Licensed under the OpenSSL license“: **0** (vorher 323); mit Apache-2.0-Header: **534** (vorher 0). Die übrigen 132 Dateien (generierte Assembler-/Tabellendateien, kleine Header) tragen keinen Lizenzheader; eine Datei (`poly1305_arm_asm.S`) ist laut Kommentar gemeinfrei (D. J. Bernstein/P. Schwabe, SUPERCOP).
- Lizenztext von BoringSSL für diese Revision: Apache-2.0 (`LICENSE` upstream, verbatim in `legal/third-party/boringssl/LICENSE`, SHA-256 `827c8d8f…cd97f`). Upstream-`NOTICE.txt` und `LICENSE.txt` von `swift-nio-ssl` liegen unverändert unter `legal/third-party/swift-nio-ssl/`.
- **Veralteter Verweis:** Die unveränderte Upstream-`NOTICE.txt` nennt BoringSSL noch „Combination ISC and OpenSSL license“. Das ist überholt (BoringSSL steht unter Apache-2.0, siehe oben); die Erläuterung steht in `legal/THIRD-PARTY-NOTICES.md`, die Datei wird bewusst nicht verändert.
- Auslieferung: `legal/` wird in beide Images nach `/usr/share/doc/lab-hub/legal/` kopiert (`Dockerfile`, `Dockerfile.worker`). Prüfung: `scripts/check-third-party-notices.sh` (Teil von `scripts/ci.sh`): Lockfile-Version ≥ 2.37.6, Prüfsumme der BoringSSL-LICENSE, Upstream-Dateien byte-gleich zum Checkout, keine OpenSSL-Header.
- Nicht Teil dieses Updates: vollständiges SPDX-Inventar aller Abhängigkeiten und SBOM (bleiben in WP-H1 offen). Die Weitergabe von Images ist weiterhin nur nach Nutzerentscheidung vorgesehen; ein Deploy ist nicht erfolgt.

## Neue Abhängigkeiten WP-F1 (PWA, `pwa/package-lock.json`, geprüft anhand der Lizenzangaben im Lockfile, keine Rechtsberatung)

Direkte Abhängigkeiten (alle `devDependencies`, weil das Bundle statisch gebaut wird; ins Bundle gelangen nur Svelte-Laufzeit, bits-ui, clsx, tailwind-merge, tailwind-variants, lucide-Icons und die Inter-Schrift): `@sveltejs/kit`, `@sveltejs/adapter-static`, `@sveltejs/vite-plugin-svelte`, `svelte`, `svelte-check`, `vite`, `vitest`, `jsdom`, `tailwindcss`, `@tailwindcss/vite`, `tw-animate-css`, `tailwind-variants`, `tailwind-merge`, `clsx`, `bits-ui`, `shadcn-svelte` (CLI), `@testing-library/svelte`, `@testing-library/jest-dom`, `@types/node`, `openapi-typescript`: MIT. `@lucide/svelte`: ISC. `@playwright/test`, `typescript` (5.9, weil `openapi-typescript` 7 TypeScript ^5 verlangt): Apache-2.0. Die shadcn-svelte-Komponenten unter `src/lib/components/ui` sind MIT (`pwa/SHADCN-LICENSE.md`).

Lizenzverteilung im Lockfile (alle 241 Pakete, auch transitiv): MIT 197, Apache-2.0 13, ISC 6, BSD-2/3-Clause 4, MIT-0 2, 0BSD 1, CC0-1.0 1, BlueOak-1.0.0 1, (MIT OR CC0-1.0) 1; außerhalb der Vorgabe MIT/Apache/ISC/BSD:
- `@fontsource-variable/inter` 5.3.0: **OFL-1.1** (Schriftdateien der Inter-Schrift, wird mit ausgeliefert). OFL ist für eingebettete Schriften üblich und mit AGPL-Auslieferung des Programms vereinbar, der Schriftname bleibt unverändert; **Bestätigung durch den Nutzer offen** (Alternative: Systemschrift ohne Fontsource).
- `@fontsource-variable/national-park` 5.3.1: **OFL-1.1** (Überschriftenschrift des Laborglas-Designs, wird mit ausgeliefert, Name unverändert). Gleiche Lizenz wie die bereits bestätigte Inter-Schrift.
- `lightningcss` (+ 11 Plattformpakete) 1.x: **MPL-2.0**, transitiv von `tailwindcss`/`@tailwindcss/vite`, nur Build-Zeit, nicht im Bundle. Unverändert verwendet; Bestätigung offen.
- `argparse` (Python-2.0, nur Build-Zeit), `svelte-toolbelt` (Lockfile ohne Lizenzfeld; `LICENSE` im Paket ist MIT).

`npm run build` schreibt eine Lizenzliste aller gesperrten Pakete nach `pwa/build/licenses.json` (`scripts/generate-licenses.mjs`); das vollständige Inventar und die SBOM folgen mit WP-H1.

WP-R4a nutzt `@redocly/ajv` 8.11.2 (MIT) als direkte Testabhängigkeit zur Prüfung von JSON-Schema. Dieselbe Version war im Lockfile bereits über `openapi-typescript` enthalten.

## Neue Abhängigkeiten WP-F4 (PWA, 07.11.2026, keine Rechtsberatung)

| Paket | Version | Lizenz | Hinweis |
| --- | --- | --- | --- |
| `@axe-core/playwright` (devDependency) | 4.14.0 | MPL-2.0 | Nur für die E2E-Tests (a11y), nicht im Bundle. |
| `axe-core` (transitiv) | 4.14.0 | MPL-2.0 | Wie oben; unverändert verwendet, nicht eingebunden oder modifiziert. MPL-2.0 ist mit AGPLv3 über die Sekundärlizenz-Regel (§ 3.3) vereinbar; Bestätigung durch den Nutzer wie bei `lightningcss` offen. |

Hinweis zur Installation: `npm install` ohne `--force`/`--legacy-peer-deps` scheitert im Repo an der Peer-Auflösung (`@sveltejs/kit` 3 mit `typescript` 5.9, wegen `openapi-typescript` 7); das Lockfile wurde mit `npm install -D @axe-core/playwright --force` ergänzt, `npm ci` läuft damit sauber. Dabei entfielen drei nur optional/extraneous eingetragene Pakete (nested `@sveltejs/kit` 2.x unter `bits-ui`/`svelte-toolbelt`, `@types/cookie`, `kleur`, `set-cookie-parser`).

## Worker-Image WP-O2 (`Dockerfile.worker`, OCR-Werkzeuge, Stand 07.11.2026, keine Rechtsberatung)

Geprüft anhand der Paketangaben (`dpkg-query`, `/usr/share/doc/<paket>/copyright`) im gebauten Image auf Ubuntu 24.04 (Kurzfassung der Hauptlizenzen; die Pakete enthalten weitere Teillizenzen, die vollständige Liste liefert WP-H1 mit der SBOM). Das **API-Image enthält nichts davon**; die Werkzeuge liegen nur im Worker-Image.

| Werkzeug (Paket, Version) | Hauptlizenz | Nutzung im Hub |
| --- | --- | --- |
| `ocrmypdf` 15.2.0 | MPL-2.0 (einzelne Teile Expat/MIT) | Eigener Prozess (`ocrmypdf …`), erzeugt Archiv-PDF (PDF/A-2b) und OCR-Textschicht |
| Tesseract `tesseract-ocr` 5.3.4, Sprachpakete `tesseract-ocr-deu`/`-eng` | Apache-2.0 | Von ocrmypdf als Prozess aufgerufen (Sprachen `deu+eng`) |
| Ghostscript `ghostscript` 10.02.1 | **AGPL-3.0-or-later** (Artifex) | Nur als **separates Programm** (Aufruf durch ocrmypdf für Rasterung/PDF-A-Erzeugung; Testdokumente werden damit erzeugt). **Keine Linkabhängigkeit**: weder das Swift-Backend noch der Worker binden `libgs` ein; es gibt keine Header, kein FFI, keine Swift-Paketabhängigkeit. Hub und Ghostscript sind beide AGPL-3.0, eine Kombination wäre daher lizenzrechtlich kein Hindernis; die Trennung bleibt Absicht, damit das Backend austauschbar bleibt |
| `poppler-utils` 24.02 (`pdftotext`, `pdfinfo`) | GPL-2.0-or-later / GPL-3.0-or-later | Nur als Programm aufgerufen (Textschicht lesen, Seitenzahl) |
| `qpdf` 11.9 | Apache-2.0 | Abhängigkeit von ocrmypdf/pikepdf (Prozess/Bibliothek innerhalb von ocrmypdf) |
| Python-Bibliotheken von ocrmypdf (u. a. `pikepdf` MPL-2.0, `img2pdf` LGPL-3.0-or-later, `Pillow` HPND, `pdfminer.six` MIT) | siehe links | Laufen im Python-Prozess von ocrmypdf; vom Hub nicht gelinkt |

Pflichten bei **Weitergabe** des Worker-Images (Registry): Ghostscript (AGPL-3.0), Poppler (GPL) und die übrigen Pakete werden als Binärpakete der Distribution ausgeliefert; die Quellen stammen aus den Ubuntu-Quellpaketen (`apt-get source <paket>`), der Lizenztext liegt im Image unter `/usr/share/doc/<paket>/copyright`. Bei eigenem Hosting ohne Weitergabe entsteht keine zusätzliche Pflicht über die AGPL-Netzwerkklausel des Hubs hinaus. Paketliste und Quellhinweis liegen im Image (Abschnitt „Images sind öffentlich“). **Offen:** Bestätigung durch den Nutzer/Juristen.

## `openssh-client` im API-Image (Karte 2EB68EE8, 18.12.2026, keine Rechtsberatung)

Paket der Distribution (Ubuntu 22.04), Lizenzen BSD-artig (`/usr/share/doc/openssh-client/copyright` im Image). Nur als eigenes
Programm aufgerufen (`sftp`, Kopie der Sicherungen), nichts gelinkt. Quellen: Ubuntu-Quellpaket (`apt-get source openssh`).

## restic im API-Image (Karte 79785115, 02.01.2027, keine Rechtsberatung)

restic 0.20.0, BSD-2-Clause (`legal/third-party/restic/LICENSE`, im Image unter `/usr/share/doc/lab-hub/legal/`). Das offizielle,
statisch gelinkte Programm der Veröffentlichung mit fester Prüfsumme (`Dockerfile`), nur als eigener Prozess aufgerufen. Die
Lizenzen der in restic einkompilierten Go-Bibliotheken sind noch nicht einzeln aufgeführt.
S3 nutzt die vorhandene eigene Anbindung, keine neue Bibliothek.

## E-Rechnungs-Prüfwerkzeuge (WP-R5, 29.11.2026, keine Rechtsberatung)

**Keine neue Abhängigkeit im Produkt:** das CII-XML schreibt eigener Code (nur Foundation). Die folgenden Werkzeuge laufen nur in Tests und CI (`scripts/einvoice-validate.sh`); sie werden zur Laufzeit in festen Versionen mit Prüfsumme geladen, liegen nicht im Repository und in keinem Image des Hubs.

| Komponente | Version / Pin | Lizenz | Hinweis |
| --- | --- | --- | --- |
| KoSIT XML-Validator | `validator-1.6.3-standalone.jar` (SHA-256 `799e64be…a7c9`) | Apache-2.0 | `LICENSE.validator` im Archiv; enthält laut NOTICE u. a. Saxon-HE (MPL-2.0) |
| Prüfkonfiguration XRechnung 3.0.2 | Release `v2026-08-31` (SHA-256 `2530cd10…1a8`) | Apache-2.0 | Lizenzangabe des Repositorys; enthält Regeln und Schemas Dritter (nächste Zeilen, OASIS UBL, UN/CEFACT) |
| Schematron EN 16931 (CEN, `ConnectingEurope/eInvoicing-EN16931`) | Teil der Konfiguration | EUPL-1.2 | nur ausgeführt, nicht verändert oder weitergegeben |
| Schematron XRechnung (KoSIT) | Teil der Konfiguration | Apache-2.0 | nur ausgeführt |
| Eclipse Temurin 21 JRE | Image `eclipse-temurin:21-jre@sha256:d77e090a…de0d` | GPL-2.0 mit Classpath Exception (OpenJDK) | nur Laufzeit des Prüfwerkzeugs |

## WP-D4 (Quellen: Mail-Ingest, Konsumordner, Share-API, 08.11.2026, keine Rechtsberatung)

**Keine neue Abhängigkeit.** Der IMAP-Client (`HubModuleDMS/Sources/IMAPClient.swift`) und der MIME-Parser (`MailMessage.swift`) sind Eigenentwicklung auf `swift-nio` (Apache-2.0) und `swift-nio-ssl` (Apache-2.0, bündelt BoringSSL; Rechtsfrage F-03 offen, siehe oben), beide ohnehin Abhängigkeiten von Vapor/Fluent. Die Verschlüsselung der Zugangsdaten nutzt `swift-crypto` (Apache-2.0), das bereits eingebunden ist. Begründung gegen eine IMAP-Bibliothek: Der Hub braucht nur LOGIN/AUTHENTICATE PLAIN, SELECT, UID SEARCH/FETCH/STORE/COPY/MOVE und LOGOUT (rund 300 Zeilen); eine zusätzliche Bibliothek hätte Lizenz-, Wartungs- und Sicherheitsfläche (TLS-Voreinstellungen, Größenlimits, Zeitlimits) ohne Gewinn. Getestet wird gegen **GreenMail** (`greenmail/standalone`, Apache-2.0) als Docker-Image **nur in den Tests**, nicht im Produkt oder in Images.


## WP-D6 (Paperless-Import, 08.11.2026, keine Rechtsberatung)

- Keine neue Paketabhängigkeit (`Package.swift` unverändert). Die REST-Quelle importiert `AsyncHTTPClient` (`swift-server/async-http-client` 1.36.2, Apache-2.0) und `NIOSSL` direkt; beide sind bereits transitiv über Vapor im Build. Soll das ausdrücklich in `Package.swift` stehen, ist das eine Entscheidung des Package-Besitzers (offen).
- **Paperless-ngx (GPL-3.0):** Es wurde kein Code, kein Text und keine Testdatei übernommen. Das Format von `manifest.json` und der REST-API ist aus der Funktionsbeschreibung abgeleitet, die Fixture (`backend/Tests/Fixtures/paperless-synthetic/`, `generate.py`) und der Mock-Server sind selbst geschrieben, alle Inhalte erfunden.

## WP-D7 (Dokumenterkennung, Mail-Original, HTML-Text, 08.11.2026, keine Rechtsberatung)

**Keine neue Abhängigkeit.** HTML-zu-Text (`HubModuleDMS/Sources/HTMLText.swift`) ist ein eigener, begrenzter Textextraktor (kein SwiftSoup, keine Parser-Bibliothek), der Extraktor (`HubModuleDMS/Extraction`) nutzt nur Foundation (`NSRegularExpression`, `Decimal`). Entscheidung gegen SwiftSoup (MIT): der Bedarf (Text, Tabellenzeilen, Entitäten) ist klein, ein Baum mit Selektoren wird nicht gebraucht, und die eigene Lösung hat feste Größen-/Tiefenlimits. Testdaten sind selbst erfunden (Firmen, example.org, IBANs aus dem Standard-Testbereich); GreenMail (Test-Container `greenmail/standalone`) steht unverändert wie in D4 nur in Tests.

## WP-F4c (Dokumentübersicht, Seitenleiste, 08.11.2026)

**Keine neue Abhängigkeit.** Die Seitenleiste folgt dem Aufbau der Projekte thermoctl und timetrack-pwa (gruppierte, einklappbare Navigation, Schublade auf Mobilgeräten, Seitenkopf-Typografie); es wurde nur das Muster nachgebaut, kein Code kopiert. Beide nutzen dieselben Bausteine wie der Hub (`@lucide/svelte` ISC, `bits-ui`, `tailwind-variants`, `clsx`, `tailwind-merge`: MIT), weitere Pakete werden nicht benötigt. Neue lucide-Icons (ISC) stammen aus dem vorhandenen Paket.

## Render-Werkzeuge im Worker-Image (WP-R6b, 27.11.2026, keine Rechtsberatung)

Nur das Worker-Image enthält sie (`Dockerfile.worker`, Stufen `worker-tools`, `worker`, `worker-test`); das API-Image bleibt ohne Typst und Schriften. Typst läuft als eigener Prozess (`typst compile`), nie gelinkt. Die Lizenztexte liegen unverändert in `legal/third-party/` und werden mit `legal/` in die Images kopiert; `scripts/check-third-party-notices.sh` prüft Pins, Prüfsummen und Inhalt (Teil von `scripts/ci.sh`).

| Komponente | Version / Pin | Lizenz | Hinweis |
| --- | --- | --- | --- |
| Typst 0.15.1 | Image `ghcr.io/typst/typst:0.15.1@sha256:032e2922…c422f` (Index-Digest amd64 und arm64); Binary `/bin/typst` | Apache-2.0 | Statisch gelinkt; `legal/third-party/typst/LICENSE` und `NOTICE` (Archiv der Version 0.15.1, wörtlich). Das NOTICE nennt Drittcode unter MIT und der LLVM-Ausnahme. Neue Typst-Version = neue PDF-Bytes: Referenzen und Pins gemeinsam ändern. |
| typst-assets 0.15.1 | im Typst-Binary eingebettet | Libertinus Serif OFL-1.1; New Computer Modern GUST Font License; DejaVu Sans Mono Bitstream Vera / gemeinfrei; ICC-Profile CC0-1.0 | `legal/third-party/typst-assets/LICENSE` und `NOTICE` (Tag v0.15.1, wörtlich). Eingebettete Schriften bleiben aktiv (Rückfallschriften für fehlende Zeichen); Systemschriften werden mit `--ignore-system-fonts` ignoriert. |
| Inter 4.1 | `Inter-4.1.zip` von `github.com/rsms/inter` (SHA-256 `9883fdd4…6b11e`, im Dockerfile mit `--checksum` geprüft); genutzt: `Inter-Regular.ttf`, `Inter-Bold.ttf` | OFL-1.1 | Eigene Schrift der Standardlayouts; in PDFs als Teilmenge eingebettet. Die OFL erlaubt Einbettung; der Schriftname bleibt unverändert, die Schrift wird nicht einzeln verkauft. `legal/third-party/inter/LICENSE.txt`. (Die PWA nutzt Inter über `@fontsource-variable/inter`, siehe WP-F1.) |
| Nunito Sans 3.101 (Stand `058bd7a`) | fünf Schnitte von `github.com/googlefonts/NunitoSans`, je Datei mit Prüfsumme im Dockerfile | OFL-1.1 | Ersatzschrift für Briefkopf und Fußzeile importierter Layouts (29.12.2026). Server und Einbettung in PDF erlaubt, auch geschäftlich. `legal/third-party/nunito-sans/OFL.txt`. |
| Roboto 3.012 | `Roboto_v3.012.zip` von `github.com/googlefonts/roboto-3-classic` (SHA-256 `fda623da…cbc2d`); fünf Schnitte aus `android/static` | OFL-1.1 | Ersatzschrift für den Fließtext importierter Layouts. `legal/third-party/roboto/OFL.txt`. |
| Liberation Sans 2.1.5 | `liberation-fonts-ttf-2.1.5.tar.gz` (SHA-256 `7191c669…f25d0`); Regular und Bold | OFL-1.1 (geschützter Name „Liberation“) | Gleiche Maße wie Helvetica, für fette Zeilen und einfache Helvetica. `legal/third-party/liberation-fonts/LICENSE`. |
| qpdf 11.9 | Ubuntu-24.04-Paket (WP-O2) | Apache-2.0 | Neu genutzt für den Factur-X-Metadatenschritt (`--update-from-json`), weiter als eigener Prozess. |
| veraPDF 1.30.4 | Image `verapdf/cli:v1.30.4@sha256:3252b493…c28c0` | GPL-3.0+ / MPL-2.0 | Nur Prüfwerkzeug in Tests und CI (`scripts/verapdf-check.sh`), nicht im Produkt oder in einem Image des Hubs. |

Pflichten bei **Weitergabe** des Worker-Images: die Lizenztexte reisen mit (`/usr/share/doc/lab-hub/legal/`); Typst steht unter Apache-2.0 (kein Quellangebot nötig), die OFL-Schriften dürfen mit dem Programm weitergegeben werden. Hochgeladene Schriften einer Firma liegen nur in deren Objektspeicher, nie im Repo oder Image; ob ihre Lizenz Server und PDF erlaubt, verantwortet die Firma (Adobe Fonts erlaubt es nicht). Offen wie bei WP-O2: Bestätigung durch den Nutzer/Juristen.

## Scan-Bridge (WP-BR2, 04.12.2026, keine Rechtsberatung)

Eigenes Image `bridge/Dockerfile` (Basis `ubuntu:24.04`, gebaut für linux/amd64 und linux/arm64, nicht veröffentlicht). Der Bridge-Code (`bridge/`, AGPL-3.0-only) hat **keine Fremdpakete** (nur Foundation der Swift-Toolchain, statisch gelinkt wie beim Hub) und linkt nicht gegen libsane. Er startet `scanimage` als eigenen Prozess mit Argumentliste (nie über eine Shell) und liest dessen PNG-Dateien; das PDF schreibt die Bridge selbst. Lizenzangaben aus `/usr/share/doc/<paket>/copyright` im Image gelesen.

| Komponente | Version (Ubuntu 24.04) | Lizenz laut copyright | Einordnung |
| --- | --- | --- | --- |
| `sane-utils` (`scanimage`) | 1.2.1-7build4 | `frontend/scanimage.c`: GPL-2.0-or-later | nur als eigener Prozess gestartet |
| `libsane1`, `libsane-common` (SANE-Backends, darunter `test`) | 1.2.1-7build4 | überwiegend GPL-2.0-or-later mit SANE-Ausnahme (`backend/test.*`: mit Ausnahme), einzelne Dateien GPL-2.0+/GPL-3.0+/LGPL-2.1+/Artistic | lädt nur `scanimage`; `dll.conf` im Image nennt kein Backend außer sane-airscan (über `dll.d`) |
| `sane-airscan` (eSCL, WSD) | 0.99.29-0ubuntu4 | GPL-2.0-or-later; `http_parser.*` MIT (Expat) | wie oben, nur von `scanimage` geladen |
| übrige Pakete (`ca-certificates`, `libcurl4t64` für die HTTPS-Verbindung der Foundation, Abhängigkeiten von SANE wie Avahi, libpng, libjpeg) | Ubuntu 24.04, insgesamt 191 Pakete im Laufzeit-Image (`dpkg-query -W`) | Distributionslizenzen | wie beim Worker-Image; vollständige Liste: SBOM im Image (WP-BR4, unten) |
| Nur Tests: `qpdf` 11.9 (Apache-2.0), `python3` 3.12 (PSF-2.0) für die eSCL-Attrappe `bridge/test-support/escl_fake.py` (eigener Code, nur Standardbibliothek) | Stufen `test` und `escl-fake` | – | nicht im Laufzeit-Image der Bridge |

- **Nicht übernommen:** `img2pdf` (Vorschlag aus `SCAN-BRIDGE.md` im Quell-Repository) und die PDF-Ausgabe von `scanimage` werden nicht genutzt; scanimage 1.2.1 schrieb in der Probe beschädigte PDFs (fehlender `startxref`, `qpdf --check` mit Warnungen). Damit entfällt eine Python-Abhängigkeit im Laufzeit-Image.
- **Einordnung (wie `SCAN-BRIDGE.md` im Quell-Repository Abschnitt 7):** Programmaufruf, Argumente und Dateien; das gemeinsame Verteilen im Image gilt nach üblicher Lesart als bloße Zusammenstellung. **Pflichten bei Weitergabe** des Bridge-Images (Lizenztexte, Quellenangebot der GPL-Pakete über die Distribution) sind vor einer Veröffentlichung vom Nutzer zu bestätigen.

**Im Image (WP-BR4, 16.12.2026)** unter `/usr/share/doc/lab-hub-bridge/`: `LICENSE` (AGPL), `THIRD-PARTY-NOTICES.md`, `SOURCE.md`, `sources.tsv` (Quellpaket, Version, Bezugsseite je Ubuntu-Paket), `third-party/swift/` (Lizenz aus der Toolchain), `third-party/icu/` (Unicode License V3, ICU 74) und `sbom.cdx.json` (CycloneDX 1.5: statisch gelinkte Swift-Laufzeit und ICU sowie jedes installierte Paket mit Verweis auf seine `copyright`-Datei; erzeugt beim Bauen von `bridge/image-sbom.sh`). Distributionspakete bekommen bewusst keine verkürzte SPDX-Kennung. Geprüft mit `scripts/bridge-image-smoke.sh` (auch in der CI, amd64 und arm64).

- **Offen vor einer Weitergabe (keine Rechtsberatung):** Ob der Verweis auf das Ubuntu-Archiv für die GPL-Pakete genügt (GPLv2 Abschnitt 3 nennt Beilegen des Quelltexts oder ein schriftliches Angebot), ist nicht geklärt.

## SPDX-Inventar und SBOM (WP-H1, 20.11.2026, ergänzt 04.12.2026; keine Rechtsberatung, keine rechtliche Freigabe)

- **Datei:** `legal/sbom/lab-hub.cdx.json` (CycloneDX 1.5, JSON, wird mit `legal/` in die Images kopiert). Je Komponente: `purl`, Version, SPDX-Lizenz (`licenses`), bei npm der SHA-512 aus dem Lockfile, bei SwiftPM die aufgelöste Revision.
- **Umfang:** SwiftPM (`backend/Package.resolved`), npm (`pwa/package-lock.json`, auch Dev-/Optional-Pakete, Eigenschaften `labhub:dev`/`labhub:optional`) und die beiden gebündelten BoringSSL-Kopien in `swift-nio-ssl` und `swift-crypto` (F-03). Zahlen und Lizenzen je Paket: Inventar unten. **Nicht enthalten:** Betriebssystem-/Toolchain-Pakete der Images (Ubuntu, OCR- und Render-Werkzeuge; siehe Abschnitte WP-O2 und WP-R6b).
- **Lizenzen außerhalb der üblichen Vorgabe** (MIT/Apache/ISC/BSD): MPL-2.0 (axe-core, lightningcss, nur Build/Test) und OFL-1.1 (Inter-Schrift), vom Nutzer am 07.11.2026 bestätigt (`OFFENE-FRAGEN.md` im Quell-Repository); Python-2.0 (argparse, nur Build-Zeit) ist nicht gesondert bestätigt (F-03, offener Punkt 4).
- **Erzeugung:** `swift package resolve` oder ein Build (legt die Checkouts unter `$LH_SCRATCH/checkouts` an), dann `LH_SCRATCH=… node scripts/generate-sbom.mjs`: schreibt die SBOM und das Inventar unten (zwischen den Marken `inventar:start`/`inventar:end`). Keine Zeitstempel/Zufalls-IDs, keine Netzwerkzugriffe, keine externen Dienste; zweimaliges Erzeugen liefert byte-gleiche Dateien.
- **Zuordnung SwiftPM:** Lizenz aus der LICENSE-/COPYING-/UNLICENSE-Datei im Checkout (Erkennung: Apache-2.0, MIT, BSD-2/3-Clause, ISC, Unlicense); der Checkout muss der Revision aus `Package.resolved` entsprechen. **npm:** `license`-Feld des Lockfiles. **Gebündelt:** Revision aus `Sources/*BoringSSL*/hash.txt`, Apache-2.0 nur ohne OpenSSL-Altheader.
- **Lizenzprüfung (`--check`):** scheitert bei fehlender/nicht zuordenbarer Lizenz, **nicht erlaubter** SPDX-Kennung (Liste `ALLOWED` im Skript; jede Kennung eines Ausdrucks muss erlaubt sein, auch bei `OR`; eine neue Kennung ist eine bewusste Aufnahme mit Nutzerprüfung), OpenSSL-Altheader in gebündeltem BoringSSL, abweichender Checkout-Revision, nicht mehr benötigter oder unbegründeter Ausnahme und veralteter SBOM oder veraltetem Inventar. Ausnahmen nur mit Begründung in `legal/sbom/license-overrides.json` (aktuell eine: `svelte-toolbelt`, Lockfile ohne Lizenzfeld, LICENSE im Paket ist MIT).
- **Test:** `node --test scripts/generate-sbom.test.mjs` (synthetisches Mini-Repo mit echten Git-Checkouts: erlaubte Lizenzen grün und byte-gleich, GPL-3.0-only und `(MIT OR GPL-2.0-only)` rot, nicht erkannte SwiftPM-Lizenz rot, OpenSSL-Altheader rot, veraltete SBOM und veraltetes Inventar rot, Ausnahmen ohne Begründung rot).
- **CI:** `scripts/ci.sh` und der GitHub-Job „PWA, Vertrag, Skripte“ (`.github/workflows/ci.yml`) führen Test, `swift package resolve`, `generate-sbom.mjs --check` und `scripts/check-third-party-notices.sh` aus.

### Inventar aller Abhängigkeiten

<!-- inventar:start -->
<!-- erzeugt von scripts/generate-sbom.mjs aus Package.resolved, package-lock.json und den Checkouts; nicht von Hand ändern -->

**SwiftPM** (`backend/Package.resolved`, 37 Pakete):

| Paket | Version | Lizenz (SPDX) |
| --- | --- | --- |
| github.com/apple/swift-algorithms | 1.2.1 | Apache-2.0 |
| github.com/apple/swift-asn1 | 1.7.3 | Apache-2.0 |
| github.com/apple/swift-async-algorithms | 1.1.7 | Apache-2.0 |
| github.com/apple/swift-atomics | 1.3.1 | Apache-2.0 |
| github.com/apple/swift-certificates | 1.21.1 | Apache-2.0 |
| github.com/apple/swift-collections | 1.7.5 | Apache-2.0 |
| github.com/apple/swift-configuration | 1.3.0 | Apache-2.0 |
| github.com/apple/swift-crypto | 4.5.2 | Apache-2.0 |
| github.com/apple/swift-distributed-tracing | 1.7.2 | Apache-2.0 |
| github.com/apple/swift-http-structured-headers | 1.7.0 | Apache-2.0 |
| github.com/apple/swift-http-types | 1.8.0 | Apache-2.0 |
| github.com/apple/swift-log | 1.16.2 | Apache-2.0 |
| github.com/apple/swift-metrics | 2.12.0 | Apache-2.0 |
| github.com/apple/swift-nio | 2.104.0 | Apache-2.0 |
| github.com/apple/swift-nio-extras | 1.35.2 | Apache-2.0 |
| github.com/apple/swift-nio-http2 | 1.46.0 | Apache-2.0 |
| github.com/apple/swift-nio-ssl | 2.37.6 | Apache-2.0 |
| github.com/apple/swift-nio-transport-services | 1.28.0 | Apache-2.0 |
| github.com/apple/swift-numerics | 1.1.1 | Apache-2.0 |
| github.com/apple/swift-service-context | 1.5.1 | Apache-2.0 |
| github.com/apple/swift-system | 1.8.1 | Apache-2.0 |
| github.com/swift-server/async-http-client | 1.36.2 | Apache-2.0 |
| github.com/swift-server/swift-service-lifecycle | 2.13.0 | Apache-2.0 |
| github.com/swift-server/webauthn-swift | 909cf4193cde7d64196553c4245ab647a68aaaca | Apache-2.0 |
| github.com/unrelentingtech/SwiftCBOR | fd929a6d8f7651ce0f63fc99397fd5762358cc29 | Unlicense |
| github.com/vapor/async-kit | 1.22.0 | MIT |
| github.com/vapor/console-kit | 4.16.2 | MIT |
| github.com/vapor/fluent | 4.13.0 | MIT |
| github.com/vapor/fluent-kit | 1.57.0 | MIT |
| github.com/vapor/fluent-postgres-driver | 2.14.0 | MIT |
| github.com/vapor/multipart-kit | 4.7.1 | MIT |
| github.com/vapor/postgres-kit | 2.17.0 | MIT |
| github.com/vapor/postgres-nio | 1.33.2 | MIT |
| github.com/vapor/routing-kit | 4.9.3 | MIT |
| github.com/vapor/sql-kit | 3.36.0 | MIT |
| github.com/vapor/vapor | 4.122.3 | MIT |
| github.com/vapor/websocket-kit | 2.16.2 | MIT |

**Gebündelt** (Quellkopien in SwiftPM-Paketen, 2):

| Komponente | Revision | Lizenz (SPDX) | enthalten in |
| --- | --- | --- | --- |
| boringssl (gebündelt in swift-crypto) | 0226f30467f540a3f62ef48d453f93927da199b6 | Apache-2.0 | swift-crypto@4.5.2 |
| boringssl (gebündelt in swift-nio-ssl) | 8eb25be6fa18d475291122887a7bccd3762ff236 | Apache-2.0 | swift-nio-ssl@2.37.6 |

**npm** (`pwa/package-lock.json`, 242 Pakete, auch transitive und reine Build-/Testpakete):

| Paket | Version | Lizenz (SPDX) |
| --- | --- | --- |
| @adobe/css-tools | 4.5.0 | MIT |
| @asamuzakjp/css-color | 7.1.9 | MIT |
| @asamuzakjp/dom-selector | 10.0.5 | MIT |
| @axe-core/playwright | 4.14.0 | MPL-2.0 |
| @babel/code-frame | 7.29.7 | MIT |
| @babel/helper-validator-identifier | 7.29.7 | MIT |
| @babel/runtime | 7.29.13 | MIT |
| @bramus/specificity | 2.4.3 | MIT |
| @csstools/color-helpers | 6.1.2 | MIT-0 |
| @csstools/css-calc | 3.4.3 | MIT |
| @csstools/css-color-parser | 4.2.7 | MIT |
| @csstools/css-parser-algorithms | 4.0.2 | MIT |
| @csstools/css-syntax-patches-for-csstree | 1.1.16 | MIT-0 |
| @csstools/css-tokenizer | 4.0.2 | MIT |
| @emnapi/core | 1.11.3 | MIT |
| @emnapi/core | 2.0.0-beta.2 | MIT |
| @emnapi/runtime | 1.11.3 | MIT |
| @emnapi/runtime | 2.0.0-beta.2 | MIT |
| @emnapi/wasi-threads | 1.2.3 | MIT |
| @emnapi/wasi-threads | 2.2.0 | MIT |
| @exodus/bytes | 1.16.0 | MIT |
| @floating-ui/core | 1.8.0 | MIT |
| @floating-ui/dom | 1.8.0 | MIT |
| @floating-ui/utils | 0.2.12 | MIT |
| @fontsource-variable/inter | 5.3.0 | OFL-1.1 |
| @fontsource-variable/national-park | 5.3.1 | OFL-1.1 |
| @internationalized/date | 3.12.4 | Apache-2.0 |
| @jridgewell/gen-mapping | 0.3.13 | MIT |
| @jridgewell/remapping | 2.3.5 | MIT |
| @jridgewell/resolve-uri | 3.1.2 | MIT |
| @jridgewell/sourcemap-codec | 1.6.0 | MIT |
| @jridgewell/trace-mapping | 0.3.31 | MIT |
| @lucide/svelte | 1.70.0 | ISC |
| @napi-rs/wasm-runtime | 1.2.2 | MIT |
| @napi-rs/wasm-runtime | 1.2.6 | MIT |
| @oxc-project/types | 0.156.0 | MIT |
| @playwright/test | 1.65.0 | Apache-2.0 |
| @polka/url | 1.0.0-next.29 | MIT |
| @redocly/ajv | 8.11.2 | MIT |
| @redocly/config | 0.22.0 | MIT |
| @redocly/openapi-core | 1.34.25 | MIT |
| @rolldown/binding-android-arm-eabi | 1.2.19 | MIT |
| @rolldown/binding-android-arm64 | 1.2.19 | MIT |
| @rolldown/binding-darwin-arm64 | 1.2.19 | MIT |
| @rolldown/binding-darwin-x64 | 1.2.19 | MIT |
| @rolldown/binding-freebsd-x64 | 1.2.19 | MIT |
| @rolldown/binding-linux-arm-gnueabihf | 1.2.19 | MIT |
| @rolldown/binding-linux-arm64-gnu | 1.2.19 | MIT |
| @rolldown/binding-linux-arm64-musl | 1.2.19 | MIT |
| @rolldown/binding-linux-ppc64-gnu | 1.2.19 | MIT |
| @rolldown/binding-linux-s390x-gnu | 1.2.19 | MIT |
| @rolldown/binding-linux-x64-gnu | 1.2.19 | MIT |
| @rolldown/binding-linux-x64-musl | 1.2.19 | MIT |
| @rolldown/binding-openharmony-arm64 | 1.2.19 | MIT |
| @rolldown/binding-wasm32-wasi | 1.2.19 | MIT |
| @rolldown/binding-win32-arm64-msvc | 1.2.19 | MIT |
| @rolldown/binding-win32-x64-msvc | 1.2.19 | MIT |
| @rolldown/pluginutils | 1.0.1 | MIT |
| @standard-schema/spec | 1.1.0 | MIT |
| @sveltejs/acorn-typescript | 1.0.13 | MIT |
| @sveltejs/adapter-static | 4.0.1 | MIT |
| @sveltejs/kit | 3.1.1 | MIT |
| @sveltejs/load-config | 0.2.3 | MIT |
| @sveltejs/vite-plugin-svelte | 7.3.1 | MIT |
| @swc/helpers | 0.5.24 | Apache-2.0 |
| @tailwindcss/node | 4.3.5 | MIT |
| @tailwindcss/oxide | 4.3.5 | MIT |
| @tailwindcss/oxide-android-arm64 | 4.3.5 | MIT |
| @tailwindcss/oxide-darwin-arm64 | 4.3.5 | MIT |
| @tailwindcss/oxide-darwin-x64 | 4.3.5 | MIT |
| @tailwindcss/oxide-freebsd-x64 | 4.3.5 | MIT |
| @tailwindcss/oxide-linux-arm-gnueabihf | 4.3.5 | MIT |
| @tailwindcss/oxide-linux-arm64-gnu | 4.3.5 | MIT |
| @tailwindcss/oxide-linux-arm64-musl | 4.3.5 | MIT |
| @tailwindcss/oxide-linux-x64-gnu | 4.3.5 | MIT |
| @tailwindcss/oxide-linux-x64-musl | 4.3.5 | MIT |
| @tailwindcss/oxide-wasm32-wasi | 4.3.5 | MIT |
| @tailwindcss/oxide-win32-arm64-msvc | 4.3.5 | MIT |
| @tailwindcss/oxide-win32-x64-msvc | 4.3.5 | MIT |
| @tailwindcss/vite | 4.3.5 | MIT |
| @testing-library/dom | 10.4.2 | MIT |
| @testing-library/jest-dom | 7.0.1 | MIT |
| @testing-library/svelte | 5.4.2 | MIT |
| @testing-library/svelte-core | 1.1.3 | MIT |
| @tybys/wasm-util | 0.10.3 | MIT |
| @tybys/wasm-util | 0.10.5 | MIT |
| @types/aria-query | 5.0.4 | MIT |
| @types/chai | 5.2.3 | MIT |
| @types/deep-eql | 4.0.2 | MIT |
| @types/estree | 1.0.10 | MIT |
| @types/node | 26.6.6 | MIT |
| @vitest/mocker | 5.1.0 | MIT |
| @vitest/spy | 5.1.0 | MIT |
| acorn | 8.19.0 | MIT |
| agent-base | 7.1.4 | MIT |
| ansi-colors | 4.1.3 | MIT |
| ansi-regex | 5.0.1 | MIT |
| ansi-styles | 5.2.0 | MIT |
| argparse | 2.0.1 | Python-2.0 |
| aria-query | 5.3.0 | Apache-2.0 |
| aria-query | 5.3.1 | Apache-2.0 |
| assertion-error | 2.0.1 | MIT |
| axe-core | 4.14.0 | MPL-2.0 |
| axobject-query | 4.1.0 | Apache-2.0 |
| balanced-match | 1.0.2 | MIT |
| bidi-js | 1.1.0 | MIT |
| bits-ui | 2.20.6 | MIT |
| brace-expansion | 2.1.7 | MIT |
| chai | 6.3.0 | MIT |
| change-case | 5.4.4 | MIT |
| chokidar | 4.0.3 | MIT |
| clsx | 2.1.1 | MIT |
| cn | 0.3.3 | MIT |
| colorette | 1.4.0 | MIT |
| commander | 14.0.3 | MIT |
| cookie | 2.0.2 | MIT |
| css-tree | 3.2.1 | MIT |
| css.escape | 1.5.1 | MIT |
| data-urls | 8.0.0 | MIT |
| debug | 4.4.3 | MIT |
| decimal.js | 10.6.0 | MIT |
| deepmerge | 4.3.1 | MIT |
| dequal | 2.0.3 | MIT |
| detect-libc | 2.1.2 | Apache-2.0 |
| devalue | 5.9.4 | MIT |
| dom-accessibility-api | 0.5.16 | MIT |
| dom-accessibility-api | 0.6.3 | MIT |
| enhanced-resolve | 5.26.1 | MIT |
| entities | 9.0.0 | BSD-2-Clause |
| es-module-lexer | 2.3.2 | MIT |
| esm-env | 1.2.2 | MIT |
| esrap | 2.4.0 | MIT |
| estree-walker | 3.0.3 | MIT |
| expect-type | 1.4.0 | Apache-2.0 |
| fast-deep-equal | 3.1.3 | MIT |
| fdir | 6.5.0 | MIT |
| fsevents | 2.3.3 | MIT |
| graceful-fs | 4.2.11 | ISC |
| html-encoding-sniffer | 7.0.0 | MIT |
| https-proxy-agent | 7.0.6 | MIT |
| indent-string | 4.0.0 | MIT |
| index-to-position | 1.2.0 | MIT |
| inline-style-parser | 0.2.7 | MIT |
| is-potential-custom-element-name | 1.0.1 | MIT |
| is-reference | 3.0.3 | MIT |
| jiti | 2.7.0 | MIT |
| js-levenshtein | 1.1.6 | MIT |
| js-tokens | 4.0.0 | MIT |
| js-yaml | 4.3.3 | MIT |
| jsdom | 30.1.3 | MIT |
| json-schema-traverse | 1.0.0 | MIT |
| lightningcss | 1.33.0 | MPL-2.0 |
| lightningcss-android-arm64 | 1.33.0 | MPL-2.0 |
| lightningcss-darwin-arm64 | 1.33.0 | MPL-2.0 |
| lightningcss-darwin-x64 | 1.33.0 | MPL-2.0 |
| lightningcss-freebsd-x64 | 1.33.0 | MPL-2.0 |
| lightningcss-linux-arm-gnueabihf | 1.33.0 | MPL-2.0 |
| lightningcss-linux-arm64-gnu | 1.33.0 | MPL-2.0 |
| lightningcss-linux-arm64-musl | 1.33.0 | MPL-2.0 |
| lightningcss-linux-x64-gnu | 1.33.0 | MPL-2.0 |
| lightningcss-linux-x64-musl | 1.33.0 | MPL-2.0 |
| lightningcss-win32-arm64-msvc | 1.33.0 | MPL-2.0 |
| lightningcss-win32-x64-msvc | 1.33.0 | MPL-2.0 |
| locate-character | 3.0.0 | MIT |
| lru-cache | 11.5.3 | BlueOak-1.0.0 |
| lz-string | 1.5.0 | MIT |
| magic-string | 0.30.21 | MIT |
| magic-string | 1.4.5 | MIT |
| mdn-data | 2.27.1 | CC0-1.0 |
| min-indent | 1.0.1 | MIT |
| minimatch | 5.1.9 | ISC |
| mri | 1.2.0 | MIT |
| mrmime | 2.0.1 | MIT |
| ms | 2.1.3 | MIT |
| nanoid | 3.3.20 | MIT |
| node-fetch-native | 1.6.7 | MIT |
| obug | 2.2.1 | MIT |
| obug | 3.0.0 | MIT |
| openapi-typescript | 7.13.0 | MIT |
| parse-json | 8.3.0 | MIT |
| parse5 | 8.1.0 | MIT |
| picocolors | 1.1.1 | ISC |
| picomatch | 4.0.7 | MIT |
| playwright | 1.65.0 | Apache-2.0 |
| playwright-core | 1.65.0 | Apache-2.0 |
| pluralize | 8.0.0 | MIT |
| postcss | 8.5.32 | MIT |
| pretty-format | 27.5.1 | MIT |
| punycode | 2.3.1 | MIT |
| react-is | 17.0.2 | MIT |
| readdirp | 4.1.2 | MIT |
| redent | 3.0.0 | MIT |
| require-from-string | 2.0.2 | MIT |
| rolldown | 1.2.19 | MIT |
| runed | 0.35.1 | MIT |
| runed | 0.35.1 | MIT |
| sade | 1.8.1 | MIT |
| saxes | 6.0.0 | ISC |
| shadcn-svelte | 1.8.0 | MIT |
| sirv | 3.0.2 | MIT |
| source-map-js | 1.2.2 | BSD-3-Clause |
| std-env | 4.3.0 | MIT |
| strip-indent | 3.0.0 | MIT |
| style-to-object | 1.0.14 | MIT |
| supports-color | 10.2.2 | MIT |
| svelte | 5.57.3 | MIT |
| svelte-check | 4.7.8 | MIT |
| svelte-toolbelt | 0.10.7 | MIT |
| tabbable | 6.5.1 | MIT |
| tailwind-merge | 3.7.0 | MIT |
| tailwind-variants | 3.3.1 | MIT |
| tailwindcss | 4.3.5 | MIT |
| tapable | 2.3.3 | MIT |
| tinybench | 6.2.3 | MIT |
| tinyexec | 1.3.1 | MIT |
| tinyglobby | 0.2.17 | MIT |
| tldts | 7.4.19 | MIT |
| tldts-core | 7.4.20 | MIT |
| totalist | 3.0.1 | MIT |
| tough-cookie | 6.1.0 | BSD-3-Clause |
| tr46 | 7.0.0 | MIT |
| tslib | 2.8.1 | 0BSD |
| tslib | 2.9.1 | 0BSD |
| tw-animate-css | 1.4.0 | MIT |
| type-fest | 4.41.0 | (MIT OR CC0-1.0) |
| typescript | 5.9.3 | Apache-2.0 |
| undici | 8.12.4 | MIT |
| undici-types | 8.9.0 | MIT |
| uri-js-replace | 1.0.2 | MIT |
| vite | 8.3.7 | MIT |
| vitefu | 1.1.3 | MIT |
| vitest | 5.1.0 | MIT |
| w3c-xmlserializer | 6.0.0 | MIT |
| webidl-conversions | 8.0.1 | BSD-2-Clause |
| whatwg-mimetype | 5.0.0 | MIT |
| whatwg-url | 17.3.0 | MIT |
| why-is-node-running | 3.2.1 | MIT |
| xml-name-validator | 5.0.0 | Apache-2.0 |
| xmlchars | 2.2.0 | MIT |
| yaml-ast-parser | 0.0.43 | Apache-2.0 |
| yargs-parser | 21.1.1 | ISC |
| zimmerframe | 1.1.5 | MIT |
<!-- inventar:end -->
