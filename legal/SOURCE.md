# Quellcode / Source code

Die Images enthalten unveränderte Ubuntu-Pakete, darunter im Worker Ghostscript (AGPL-3.0) und poppler-utils (GPL).
Den Quelltext bekommst du mit `apt-get source <paket>=<version>` oder im Ubuntu-Archiv. Die genauen Versionen stehen
in der beiliegenden Paketliste (`packages.tsv`).

The images contain unmodified Ubuntu packages, among them Ghostscript (AGPL-3.0) and poppler-utils (GPL) in the worker
image. Get their source with `apt-get source <package>=<version>` or from the Ubuntu archive. The exact versions are
listed in the accompanying package list (`packages.tsv`).

- Package list: `packages.tsv` (binary package, source package, version, link to the source in the archive).
- Licence of each Ubuntu package: `/usr/share/doc/<package>/copyright` in the image; common licence texts in
  `/usr/share/common-licenses/`.
- lab-hub itself (AGPL-3.0-only): `/usr/share/doc/lab-hub/LICENSE`; source at
  <https://github.com/MagicalWig34653/lab-hub> (the image label `org.opencontainers.image.revision` names the commit).
- Swift and npm packages built into the application: `THIRD-PARTY-LICENSES.txt`.
