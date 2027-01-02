#!/bin/sh
# Last build step of both runtime images (Dockerfile, Dockerfile.worker): lists the installed Ubuntu packages with their
# source packages and fails when a licence text is missing. Usage: image-package-list.sh <app binary>
set -eu
legal=/usr/share/doc/lab-hub/legal

for f in "$legal/THIRD-PARTY-LICENSES.txt" "$legal/SOURCE.md" "$legal/third-party/swift/LICENSE.txt" "$legal/third-party/icu/LICENSE" /usr/share/doc/lab-hub/LICENSE; do
  [ -s "$f" ] || { echo "ERROR: missing licence file $f" >&2; exit 1; }
done

# ICU is linked statically with Foundation; a new major version needs its licence text in legal/third-party/icu
icu=$(grep -ao 'icudt[0-9]*' "$1" | head -n 1 | sed 's/icudt//')
[ "$icu" = 74 ] || { echo "ERROR: ICU '$icu' instead of 74: update legal/third-party/icu/LICENSE and this script" >&2; exit 1; }

# shellcheck disable=SC2016 # dpkg-query fields, not shell variables
dpkg-query -W -f '${db:Status-Status} ${Package} ${Version} ${source:Package} ${source:Version}\n' \
  | awk '$1 == "installed"' > /tmp/packages
{
  printf 'package\tversion\tsource package\tsource version\tsource\n'
  while read -r _ name version source sourceversion; do
    [ -s "/usr/share/doc/$name/copyright" ] || { echo "ERROR: package $name has no /usr/share/doc/$name/copyright" >&2; exit 1; }
    printf '%s\t%s\t%s\t%s\thttps://launchpad.net/ubuntu/+source/%s/%s\n' "$name" "$version" "$source" "$sourceversion" "$source" "$sourceversion"
  done < /tmp/packages
} > "$legal/packages.tsv"
rm /tmp/packages
chmod -R a+rX,go-w /usr/share/doc/lab-hub
