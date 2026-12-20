#!/usr/bin/env bash
# WP-R5 (F-26): Prüft erzeugte E-Rechnungen mit dem KoSIT-Validator (XSD, Schematron EN 16931 und XRechnung). Nur CI-/Testwerkzeug:
# Der Validator ist nicht Teil des Backend-Images; er wird hier in festen Versionen mit Prüfsumme geladen und läuft ohne Netz
# in einem per Digest gepinnten Java-Image. Aufruf: scripts/einvoice-validate.sh <Verzeichnis mit *.xml> [Mindestzahl]
# Rot bei jeder abgelehnten Datei; Warnungen und Hinweise werden je Regel ausgegeben.
# LH_EINVOICE_CACHE: Verzeichnis für die Downloads (Standard: temporär).
set -euo pipefail

IMAGE="eclipse-temurin:21-jre@sha256:d77e090ae1f6970c047b443c6f0a6c1358b0426d44432bb5a7753408cd43de0d"
VALIDATOR_URL="https://github.com/itplr-kosit/validator/releases/download/v1.6.3/validator-1.6.3-standalone.jar"
VALIDATOR_SHA="799e64befca97d4080e03608c80b85dd5a5ecc5f4ae4f35d1116ec2855b9a7c9"
CONFIG_URL="https://github.com/itplr-kosit/validator-configuration-xrechnung/releases/download/v2026-08-31/xrechnung-3.0.2-validator-configuration-2026-08-31.zip"
CONFIG_SHA="2530cd107c414511c5d0462ec10f886910395abfca820db82e83d70bf01221a8"

dir="${1:?Aufruf: einvoice-validate.sh <Verzeichnis> [Mindestzahl]}"
minimum="${2:-1}"

shopt -s nullglob
files=("$dir"/*.xml)
if [ "${#files[@]}" -lt "$minimum" ]; then echo "FEHLER: ${#files[@]} XML in $dir, erwartet mindestens $minimum" >&2; exit 1; fi

staging=$(mktemp -d)
container=""
trap 'rm -rf "$staging"; [ -z "$container" ] || docker rm -fv "$container" >/dev/null' EXIT
cache="${LH_EINVOICE_CACHE:-$staging/download}"
mkdir -p "$cache" "$staging/work/in" "$staging/work/out" "$staging/work/config"

fetch() { # URL Prüfsumme Ziel
  [ -f "$3" ] || curl -fsSL --retry 3 --proto '=https' -o "$3" "$1"
  if command -v sha256sum >/dev/null; then echo "$2  $3" | sha256sum -c - >/dev/null; else echo "$2  $3" | shasum -a 256 -c - >/dev/null; fi
}
fetch "$VALIDATOR_URL" "$VALIDATOR_SHA" "$cache/validator.jar"
fetch "$CONFIG_URL" "$CONFIG_SHA" "$cache/config.zip"

unzip -q "$cache/config.zip" -d "$staging/work/config"
cp "$cache/validator.jar" "$staging/work/validator.jar"
cp "${files[@]}" "$staging/work/in/"
chmod -R a+rwX "$staging/work"

args=()
for f in "${files[@]}"; do args+=("/work/in/$(basename "$f")"); done
container=$(docker create --network none -w /work "$IMAGE" \
  java -jar /work/validator.jar -s /work/config/scenarios.xml -r /work/config -o /work/out "${args[@]}")
docker cp "$staging/work/." "$container:/work"
status=0
docker start -a "$container" > "$staging/validator.log" 2>&1 || status=$?
rm -rf "$staging/work/out"
docker cp "$container:/work/out" "$staging/work/out"

# Berichte auswerten: je Datei das Szenario, die Bewertung und alle Meldungen
python3 -I - "$staging/work/out" "${#files[@]}" "$status" <<'PY' || { tail -40 "$staging/validator.log" >&2; exit 1; }
import collections, glob, os, sys, xml.etree.ElementTree as ET

out, expected, status = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
ns = "{http://www.xoev.de/de/validator/varl/1}"
reports = sorted(glob.glob(os.path.join(out, "*.xml")))
accepted, findings, scenarios = 0, collections.defaultdict(list), collections.Counter()
for path in reports:
    root = ET.parse(path).getroot()
    name = os.path.basename(path).removesuffix("-report.xml")
    scenario = root.find(f".//{ns}scenarioMatched/{{http://www.xoev.de/de/validator/framework/1/scenarios}}scenario/{{http://www.xoev.de/de/validator/framework/1/scenarios}}name")
    scenarios[scenario.text.strip() if scenario is not None else "kein Szenario"] += 1
    ok = root.find(f".//{ns}assessment/{ns}accept") is not None and scenario is not None
    accepted += ok
    messages = [(m.get("level"), m.get("code") or "-", " ".join("".join(m.itertext()).split())) for m in root.iter(f"{ns}message")]
    for level, code, text in messages:
        findings[(level, code, text)].append(name)
    errors = sum(1 for level, _, _ in messages if level == "error")
    print(f"{'ANGENOMMEN' if ok else 'ABGELEHNT '} {name}  ({errors} Fehler, {len(messages) - errors} Warnungen/Hinweise)")
for scenario, count in sorted(scenarios.items()):
    print(f"Szenario „{scenario}“: {count}")
for (level, code, text), names in sorted(findings.items()):
    print(f"{level} {code} ({len(names)}x, z. B. {names[0]}): {text[:400]}")
if len(reports) != expected or accepted != expected or status != 0:
    print(f"FEHLER: KoSIT: {accepted} von {expected} angenommen, {len(reports)} Berichte, Exit {status}", file=sys.stderr)
    sys.exit(1)
print(f"einvoice-validate: ok ({accepted} von {expected} Dateien angenommen, {len(findings)} verschiedene Warnungen/Hinweise)")
PY
