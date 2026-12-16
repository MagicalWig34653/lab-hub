#!/bin/sh
# WP-BR4: SBOM (CycloneDX 1.5) und Quellenliste des Bridge-Images, beim Bauen aus den tatsächlich installierten Paketen erzeugt.
# Die Quell-Abhängigkeiten des Hubs stehen in legal/sbom/ (scripts/generate-sbom.mjs); die Bridge hat keine Fremdpakete.
# Aufruf im Dockerfile: sh image-sbom.sh <Stand> <Swift-Version>
set -eu
doc=/usr/share/doc/lab-hub-bridge
binary=/usr/local/bin/lab-hub-bridge
revision=$1
swift=$2
version=$("$binary" --version | awk '{print $2}')
distro=$(. /etc/os-release && echo "$ID-$VERSION_ID")
# ICU steckt statisch im Binary; eine neue Hauptversion braucht den passenden Lizenztext in bridge/legal/third-party/icu/
icu=$(grep -ao 'icudt[0-9]*' "$binary" | head -n 1 | sed 's/icudt//')
[ "$icu" = 74 ] || { echo "ICU '$icu' statt 74: bridge/legal/third-party/icu/LICENSE und dieses Skript anpassen" >&2; exit 1; }

component() { # Name Version purl Lizenzdatei [SPDX-Kennung]
  printf ',\n    {"type": "library", "name": "%s", "version": "%s", "purl": "%s", ' "$1" "$2" "$3"
  [ -z "${5:-}" ] || printf '"licenses": [{"license": {"id": "%s"}}], ' "$5"
  printf '"properties": [{"name": "labhub:license-file", "value": "%s"}]}' "$4"
}

# nur installierte Pakete; dpkg sortiert nach Namen, die Ausgabe ist damit reproduzierbar
dpkg-query -W -f '${db:Status-Status} ${Package} ${Version} ${Architecture} ${source:Package} ${source:Version}\n' \
  | awk '$1 == "installed"' > /tmp/packages

{
  printf '{\n  "bomFormat": "CycloneDX",\n  "specVersion": "1.5",\n  "version": 1,\n'
  printf '  "metadata": {\n    "component": {"type": "application", "name": "lab-hub-bridge", "version": "%s", "licenses": [{"license": {"id": "AGPL-3.0-only"}}]},\n' "$version"
  printf '    "properties": [{"name": "labhub:revision", "value": "%s"}, {"name": "labhub:distribution", "value": "%s"}]\n  },\n' "$revision" "$distro"
  printf '  "components": [\n'
  printf '    {"type": "library", "name": "swift-runtime", "version": "%s", "purl": "pkg:github/swiftlang/swift@swift-%s-RELEASE", "licenses": [{"license": {"id": "Apache-2.0"}}], ' "$swift" "$swift"
  printf '"properties": [{"name": "labhub:license-file", "value": "%s/third-party/swift/LICENSE.txt"}, {"name": "labhub:linkage", "value": "static"}]}' "$doc"
  component icu "$icu" "pkg:github/unicode-org/icu@release-$icu" "$doc/third-party/icu/LICENSE" Unicode-3.0
  # Distributionspakete: Lizenz je Datei in der copyright-Datei des Pakets (nicht auf eine SPDX-Kennung verkürzt)
  while read -r _ name pkgversion arch _ _; do
    purl=$(printf 'pkg:deb/ubuntu/%s@%s?arch=%s&distro=%s' "$name" "$pkgversion" "$arch" "$distro" | sed 's/+/%2B/g')
    component "$name" "$pkgversion" "$purl" "/usr/share/doc/$name/copyright"
  done < /tmp/packages
  printf '\n  ]\n}\n'
} > "$doc/sbom.cdx.json"

{
  printf 'Quellpaket\tVersion\tBezug\n'
  awk '{print $5 " " $6}' /tmp/packages | LC_ALL=C sort -u \
    | while read -r source sourceversion; do
        printf '%s\t%s\thttps://launchpad.net/ubuntu/+source/%s/%s\n' "$source" "$sourceversion" "$source" "$sourceversion"
      done
} > "$doc/sources.tsv"
rm /tmp/packages
chmod -R a+rX,go-w "$doc"
