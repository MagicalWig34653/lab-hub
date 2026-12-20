#!/usr/bin/env bash
# WP-BR4: E2E am gebauten Bridge-Image, ohne Hub.
#   AK-BR4-2: Image enthält Lizenztexte, Quellenhinweis und SBOM (die SBOM deckt genau die installierten Pakete ab)
#   AK-BR4-1: das Compose-Beispiel (deploy/bridge) ist gültig und läuft: Host-Netz, fester eSCL-Eintrag (Attrappe), Token-Datei
# Voraussetzungen: docker mit compose, jq; Images (bauen nicht hier):
#   docker build -t labhub-bridge:e2e bridge && docker build --target escl-fake -t labhub-bridge-escl:e2e bridge
# Aufruf: scripts/bridge-image-smoke.sh
# E2E_WORKDIR: Ablage für die Kopie des Beispiels; der Docker-Dienst muss den Pfad einbinden können (colima: unter $HOME).
# E2E_ESCL_PORT (Standard 8097): freier Port des Docker-Hosts für die Attrappe.
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${E2E_BRIDGE_IMAGE:-labhub-bridge:e2e}"
ESCL_IMAGE="${E2E_ESCL_IMAGE:-labhub-bridge-escl:e2e}"
PORT="${E2E_ESCL_PORT:-8097}"
RUN="labhub-br4-$$"
DOC=/usr/share/doc/lab-hub-bridge

for tool in docker jq; do command -v "$tool" > /dev/null || { echo "FEHLER: $tool fehlt" >&2; exit 2; }; done
for image in "$IMAGE" "$ESCL_IMAGE"; do docker image inspect "$image" > /dev/null 2>&1 || { echo "FEHLER: Image $image fehlt (siehe Kopf)" >&2; exit 2; }; done

work="$(mktemp -d "${E2E_WORKDIR:-${TMPDIR:-/tmp}}/labhub-br4.XXXXXX")"
compose() { docker compose -p "$RUN" -f "$work/deploy/compose.yaml" "$@"; }
cleanup() {
  [ ! -f "$work/deploy/compose.yaml" ] || compose down -v > /dev/null 2>&1 || true
  docker rm -fv "$RUN-escl" "$RUN-img" > /dev/null 2>&1 || true
  docker image rm "$RUN-build" > /dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

fail=0
ok() { echo "ok   $1"; }
bad() { echo "FEHL $1" >&2; fail=1; }
check() { if [ "$2" = "$3" ]; then ok "$1 ($3)"; else bad "$1: '$2', erwartet '$3'"; fi; }
has() { if grep -qF -- "$3" "$2" 2> /dev/null; then ok "$1"; else bad "$1: '$3' fehlt in ${2##*/}"; fi; }
in_image() { docker run --rm --network none --read-only --entrypoint sh "$IMAGE" -ceu "$1"; }

# --- AK-BR4-2: Lizenztexte, Quellenhinweis, SBOM im Image ----------------------------------------------------------
docker create --name "$RUN-img" "$IMAGE" > /dev/null
if ! docker cp -q "$RUN-img:$DOC" "$work/doc" 2> /dev/null; then bad "AK-BR4-2 $DOC fehlt im Image"; mkdir -p "$work/doc"; fi
for f in LICENSE THIRD-PARTY-NOTICES.md SOURCE.md third-party/swift/LICENSE.txt third-party/icu/LICENSE sbom.cdx.json sources.tsv; do
  if [ -s "$work/doc/$f" ]; then ok "AK-BR4-2 $f im Image"; else bad "AK-BR4-2 $f fehlt oder ist leer"; fi
done
if cmp -s LICENSE "$work/doc/LICENSE"; then ok "AK-BR4-2 LICENSE ist die AGPL des Repos"; else bad "AK-BR4-2 LICENSE weicht von der Repo-Lizenz ab"; fi
has "AK-BR4-2 Quellenhinweis nennt das Repo" "$work/doc/SOURCE.md" "https://github.com/MagicalWig34653/lab-hub"
has "AK-BR4-2 Quellenhinweis nennt die Paketquellen" "$work/doc/SOURCE.md" "apt-get source"
revision="$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$IMAGE")"
version="$(docker run --rm --network none "$IMAGE" --version | awk '{print $2}')"

sbom="$work/doc/sbom.cdx.json"
if jq -e '.bomFormat == "CycloneDX" and .specVersion == "1.5"' "$sbom" > /dev/null 2>&1; then
  ok "AK-BR4-2 SBOM ist CycloneDX 1.5"
  in_image 'dpkg-query -W -f "\${db:Status-Status} \${Package}@\${Version}\n"' | sed -n 's/^installed //p' | LC_ALL=C sort > "$work/installed"
  jq -r '.components[] | select(.purl | startswith("pkg:deb/")) | "\(.name)@\(.version)"' "$sbom" | LC_ALL=C sort > "$work/listed"
  if [ -s "$work/installed" ] && diff "$work/installed" "$work/listed" >&2; then ok "AK-BR4-2 SBOM deckt alle $(wc -l < "$work/installed" | tr -d ' ') installierten Pakete ab"
  else bad "AK-BR4-2 SBOM und installierte Pakete weichen ab"; fi
  check "AK-BR4-2 SBOM Bridge-Version" "$(jq -r '.metadata.component.version' "$sbom")" "$version"
  check "AK-BR4-2 SBOM Lizenz der Bridge" "$(jq -r '.metadata.component.licenses[0].license.id' "$sbom")" "AGPL-3.0-only"
  check "AK-BR4-2 SBOM Stand = Image-Label" "$(jq -r '.metadata.properties[] | select(.name == "labhub:revision") | .value' "$sbom")" "$revision"
  check "AK-BR4-2 SBOM nennt die statisch gelinkte Swift-Laufzeit" "$(jq -r '[.components[] | select(.name == "swift-runtime")] | length' "$sbom")" 1
  # jeder Lizenzverweis der SBOM zeigt auf eine vorhandene Datei im Image
  jq -r '.components[].properties[] | select(.name == "labhub:license-file") | .value' "$sbom" > "$work/license-files"
  missing="$(docker run --rm -i --network none --entrypoint sh "$IMAGE" -c 'while read -r f; do [ -s "$f" ] || echo "$f"; done' < "$work/license-files")"
  if [ -s "$work/license-files" ] && [ -z "$missing" ]; then ok "AK-BR4-2 alle Lizenzverweise der SBOM sind Dateien im Image"; else bad "AK-BR4-2 Lizenzdateien fehlen: $missing"; fi
  check "AK-BR4-2 jede Komponente hat einen Lizenzverweis" "$(wc -l < "$work/license-files" | tr -d ' ')" "$(jq '.components | length' "$sbom")"
else
  bad "AK-BR4-2 SBOM fehlt oder ist kein gültiges CycloneDX-JSON"
fi
for src in sane-backends sane-airscan; do
  has "AK-BR4-2 Quellenliste enthält $src mit Bezugsadresse" "$work/doc/sources.tsv" "https://launchpad.net/ubuntu/+source/$src/"
done
# shellcheck disable=SC2016
if in_image 'for f in GPL-2 GPL-3 LGPL-2.1 Apache-2.0; do test -s "/usr/share/common-licenses/$f"; done' 2> /dev/null; then ok "AK-BR4-2 GPL-, LGPL- und Apache-Volltexte im Image"; else bad "AK-BR4-2 Lizenzvolltexte fehlen"; fi

# --- AK-BR4-1: Compose-Beispiel ------------------------------------------------------------------------------------
if [ ! -f deploy/bridge/compose.yaml ]; then
  bad "AK-BR4-1 deploy/bridge/compose.yaml fehlt"
else
  cp -R deploy/bridge "$work/deploy"
  rm -rf "$work/deploy/secrets" "$work/deploy/.env"
  sed "s|http://scanner.example.org/eSCL|http://127.0.0.1:$PORT/eSCL|" deploy/bridge/airscan.conf.example > "$work/deploy/airscan.conf"
  mkdir -m 0700 "$work/deploy/secrets"
  printf 'synthetic-e2e-token\n' > "$work/deploy/secrets/hub-token"
  chmod 0644 "$work/deploy/secrets/hub-token"
  export HUB_URL="https://hub.invalid" HUB_TENANT_ID="00000000-0000-4000-8000-000000000001" BRIDGE_IMAGE="$IMAGE"

  if compose config -q; then ok "AK-BR4-1 docker compose config"; else bad "AK-BR4-1 docker compose config"; fi
  config="$(compose config --format json)"
  check "AK-BR4-1 Host-Netz" "$(printf '%s' "$config" | jq -r .services.bridge.network_mode)" host
  check "AK-BR4-1 read-only Root" "$(printf '%s' "$config" | jq -r .services.bridge.read_only)" true

  # der Bauweg der Anleitung (Abschnitt 5), aus dem Repo heraus: der Stand muss im Image ankommen
  head="$(git rev-parse HEAD)"
  if LABHUB_REVISION="$head" BRIDGE_IMAGE="$RUN-build" docker compose -p "$RUN" -f deploy/bridge/compose.yaml build -q > "$work/build" 2>&1; then
    check "AK-BR4-1 docker compose build: Stand im Image" "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$RUN-build")" "$head"
  else
    bad "AK-BR4-1 docker compose build"; tail -5 "$work/build" >&2
  fi

  docker run -d --name "$RUN-escl" --network host --read-only "$ESCL_IMAGE" --port "$PORT" > /dev/null
  sleep 2
  compose run --rm -T bridge devices > "$work/devices" 2>&1 || true
  has "AK-BR4-1 fest eingetragenes Gerät über das Beispiel gefunden" "$work/devices" "eSCL Flur-Scanner"
  # Dienst: liest Konfiguration und Token-Datei und bleibt laufen (der Hub ist absichtlich nicht erreichbar)
  compose up -d --no-build > /dev/null 2>&1 || bad "AK-BR4-1 compose up"
  sleep 5
  compose logs bridge > "$work/logs" 2>&1 || true
  check "AK-BR4-1 Dienst läuft" "$(compose ps --status running --services 2> /dev/null)" bridge
  has "AK-BR4-1 Dienst mit Konfiguration gestartet" "$work/logs" "Hub hub.invalid, Bridge Scan-Bridge"
fi

if [ "$fail" != 0 ]; then echo "Bridge-Image-Smoke: FEHLGESCHLAGEN" >&2; [ ! -s "$work/devices" ] || tail -5 "$work/devices" >&2; exit 1; fi
echo "Bridge-Image-Smoke: alle Prüfungen bestanden"
