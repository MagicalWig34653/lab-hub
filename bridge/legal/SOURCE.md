# Quellenhinweis zum Image der Scan-Bridge

## Scan-Bridge (lab-hub-bridge)

Lizenz AGPL-3.0-only (`LICENSE` neben dieser Datei). Quelltext: <https://github.com/MagicalWig34653/lab-hub>, Ordner `bridge/`.
Der gebaute Stand steht in `sbom.cdx.json` (Eigenschaft `labhub:revision`) und im Image-Label `org.opencontainers.image.revision`.
Wer das Image verändert weitergibt, muss den Quelltext seines Standes bereitstellen.

## Pakete der Distribution (Ubuntu), darunter SANE (GPL)

`sources.tsv` nennt zu jedem installierten Paket Quellpaket, genaue Version und die Seite, auf der Ubuntu genau diesen Quelltext anbietet.
Alternativ auf einem Ubuntu-System derselben Version mit eingetragenen Quell-Paketquellen (`Types: deb deb-src`):

    apt-get source <Quellpaket>=<Version>

Die Lizenz je Paket steht in `/usr/share/doc/<paket>/copyright`, die Volltexte in `/usr/share/common-licenses/`.

## Statisch eingebunden

- Swift-Laufzeit und Foundation: <https://github.com/swiftlang> (Versionsmarke in `sbom.cdx.json`), Lizenz in `third-party/swift/`.
- ICU (in Foundation): <https://github.com/unicode-org/icu>, Lizenz in `third-party/icu/`.
