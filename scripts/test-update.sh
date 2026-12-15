#!/usr/bin/env bash
# Test für „Was ist neu“ in deploy/update.sh (Karte 1C44BE9F): zeigt update.sh vor der Bestätigung die Änderungen
# zwischen laufender und neuer Version? Mit einem falschen `docker`, das nur Image-Labels liefert (kein Docker nötig).
# Aufruf: scripts/test-update.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/labels/pull"
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FEHL $*"; fail=1; }

# Falsches docker: `docker image inspect -f '{{index .Config.Labels "KEY"}}' IMAGE` liest labels/<IMAGE mit / und : → _>.<KEY>
cat > "$T/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
# `pull` eines Tags: liegen Dateien unter pull/<IMAGE>.<KEY>, ersetzen sie die lokalen Labels (neuer Stand in der Registry).
if [ "$1" = pull ]; then
  img="${!#}"; img="${img//[\/:]/_}"
  for f in "$LABELS/pull/$img".*; do [ -f "$f" ] && cp "$f" "$LABELS/"; done
  exit 0
fi
[ "$1 $2" = "image inspect" ] || exit 1
key="$(sed -n 's/.*Labels "\([^"]*\)".*/\1/p' <<< "$4")"; img="${5//[\/:]/_}"
f="$LABELS/$img.$key"; [ -f "$f" ] && { cat "$f"; echo; exit 0; }
echo; exit 0
DOCKER
chmod +x "$T/bin/docker"

lab() { printf '%s' "$2" > "$T/labels/${1//[\/:]/_}.$3"; }
SEP='|||'
lab reg/lab-hub:old "aaaaaaa$SEP""Alter Stand" org.opencontainers.image.revision
lab reg/lab-hub:old "aaaaaaa000000000000000000000000000000000" org.opencontainers.image.revision
lab reg/lab-hub:old "aaaaaaa${SEP}Alter Stand" de.labhub.changes
lab reg/lab-hub:new "ccccccc${SEP}Rechnung als PDF/A${SEP}bbbbbbb${SEP}Suche schneller${SEP}aaaaaaa${SEP}Alter Stand" de.labhub.changes
lab reg/lab-hub:new "ccccccc000000000000000000000000000000000" org.opencontainers.image.revision
lab reg/lab-hub:nolabel "x" org.opencontainers.image.revision
: > "$T/labels/reg_lab-hub_nolabel.de.labhub.changes"

cat > "$T/.env" <<ENV
LABHUB_MODE=3
LABHUB_STACK=lh
LABHUB_IMAGE=reg/lab-hub:old
PUBLIC_URL=http://localhost
ENV

run() { LABELS="$T/labels" PATH="$T/bin:$PATH" "$ROOT/deploy/update.sh" --env-file "$T/.env" "$@" 2>&1; }

# 1) Trockenlauf zeigt neue Änderungen, nicht den alten Stand
out="$(run --dry-run --image reg/lab-hub:new || true)"
grep -q "Was ist neu" <<< "$out" && ok "Überschrift Was ist neu" || bad "Überschrift fehlt: $out"
grep -q "Rechnung als PDF/A" <<< "$out" && grep -q "Suche schneller" <<< "$out" && ok "neue Änderungen gelistet" || bad "neue Änderungen fehlen"
! grep -q "Alter Stand" <<< "$out" && ok "alter Stand nicht gelistet" || bad "alter Stand fälschlich gelistet"

# 2) Vor der Rückfrage (nicht erst danach): Eingabe „n“ bricht ab, die Liste stand schon da
out="$(echo n | run --skip-backup-check --image reg/lab-hub:new || true)"
grep -q "Suche schneller" <<< "$out" && grep -q "Abgebrochen" <<< "$out" && ok "Liste vor der Bestätigung" || bad "Liste nicht vor Bestätigung: $out"

# 3) Image ohne Label: Hinweis statt Fehler
out="$(run --dry-run --image reg/lab-hub:nolabel || true)"
grep -q "Keine Änderungsliste" <<< "$out" && ok "Hinweis ohne Label" || bad "kein Hinweis ohne Label: $out"

# 4) gleiche Version: nichts Neues
out="$(run --dry-run --image reg/lab-hub:old || true)"
grep -q "Keine neuen Änderungen" <<< "$out" && ok "gleiche Version" || bad "gleiche Version: $out"

# 5) image-changes.sh erzeugt das Label (Paare sha|||Titel, neueste zuerst); '#' im Titel bleibt, '|' wird '/'
G="$T/repo"; git init -q "$G"
commit() { git -C "$G" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "$1"; }
commit "Alter Stand"; old="$(git -C "$G" log -1 --format=%h)"
commit "Merge PR #42 | #43"; new="$(git -C "$G" log -1 --format=%h)"
lbl="$(cd "$G" && "$ROOT/scripts/image-changes.sh" HEAD 3)"
[ "$lbl" = "$new${SEP}Merge PR #42 / #43$SEP$old${SEP}Alter Stand" ] && ok "image-changes.sh: '#' im Titel" || bad "image-changes.sh Ausgabe: $lbl"
# … und update.sh zeigt genau dieses Label an
lab reg/lab-hub:real "$lbl" de.labhub.changes
out="$(run --dry-run --image reg/lab-hub:real || true)"
grep -qF -- "- Merge PR #42 / #43 ($new)" <<< "$out" && ok "Anzeige mit '#'" || bad "Anzeige mit '#': $out"

# 6) LABHUB_MODE ist fest (Compose = 3): ohne die Zeile läuft update.sh, eine alte Zeile wird beim echten Lauf einmalig entfernt und gemeldet
grep -v '^LABHUB_MODE=' "$T/.env" > "$T/.env.new"; mv "$T/.env.new" "$T/.env"
out="$(run --dry-run --image reg/lab-hub:new || true)"
grep -q "Trockenlauf" <<< "$out" && ok "ohne LABHUB_MODE" || bad "ohne LABHUB_MODE: $out"
echo LABHUB_MODE=3 >> "$T/.env"
out="$(run --dry-run --image reg/lab-hub:new || true)"
grep -qx 'LABHUB_MODE=3' "$T/.env" && ok "Trockenlauf lässt LABHUB_MODE stehen" || bad "Trockenlauf hat .env geändert: $out"
out="$(run --yes --skip-backup-check --image reg/lab-hub:new || true)"   # falsches docker bricht erst beim Ziehen ab
grep -q "LABHUB_MODE ist nicht mehr nötig" <<< "$out" && ok "Warnung zu LABHUB_MODE" || bad "keine Warnung: $out"
! grep -q '^LABHUB_MODE=' "$T/.env" && ok "LABHUB_MODE entfernt" || bad "LABHUB_MODE steht noch in .env"
grep -qx 'LABHUB_STACK=lh' "$T/.env" && ok "übrige Werte bleiben" || bad "Werte verloren"
out="$(run --yes --skip-backup-check --image reg/lab-hub:new || true)"
! grep -q "LABHUB_MODE" <<< "$out" && ok "Warnung nur einmal" || bad "Warnung kommt wieder: $out"
echo LABHUB_MODE=1 >> "$T/.env"
out="$(run --dry-run --image reg/lab-hub:new || true)"
! grep -q "Trockenlauf: keine" <<< "$out" && ok "Betriebsart 1 ohne Swarm-Dateien läuft nicht als Compose" || bad "Modus 1 als Compose: $out"

# 7) settings.sh: ohne LABHUB_MODE kein Fehler; die erste Änderung entfernt eine alte Zeile und meldet es
sed '/^LABHUB_MODE=/d' "$T/.env" > "$T/.env.new"; mv "$T/.env.new" "$T/.env"
settings() { "$ROOT/deploy/settings.sh" --env-file "$T/.env" "$@" 2>&1; }
out="$(settings --check || true)"
! grep -q "LABHUB_MODE" <<< "$out" && ok "settings.sh --check ohne LABHUB_MODE" || bad "--check verlangt LABHUB_MODE: $out"
echo LABHUB_MODE=3 >> "$T/.env"
out="$(settings --show || true)"
grep -qx 'LABHUB_MODE=3' "$T/.env" && ok "--show schreibt nichts" || bad "--show hat .env geändert: $out"
out="$(settings --set DMS_OCR_ENABLED=false || true)"
grep -q "LABHUB_MODE ist nicht mehr nötig" <<< "$out" && ok "settings.sh warnt" || bad "settings.sh ohne Warnung: $out"
! grep -q '^LABHUB_MODE=' "$T/.env" && grep -qx 'DMS_OCR_ENABLED=false' "$T/.env" && ok "settings.sh entfernt LABHUB_MODE und setzt den Wert" || bad "settings.sh: .env falsch: $(cat "$T/.env")"
! grep -q '^LABHUB_MODE=' "$ROOT/deploy/.env.example" && ! grep -q '^LABHUB_MODE=' "$ROOT/deploy/setup.sh" && ok "Vorlage und setup.sh ohne LABHUB_MODE" || bad "Vorlage/setup.sh schreiben LABHUB_MODE"

# 8) Feste Stellschrauben (Linos Regel): alte Zeilen werden gemeldet, gesichert und entfernt; Vorlage und Compose lesen sie nicht mehr
FIXED="BACKEND_REPLICAS WORKER_REPLICAS BACKEND_CPU_LIMIT BACKEND_MEMORY_LIMIT DMS_VERIFY_INTERVAL_HOURS DMS_EXPORT_RETENTION_DAYS OCR_TIMEOUT_SECONDS OCR_MEMORY_MB OCR_MAX_PAGES RENDER_TIMEOUT_SECONDS"
printf 'BACKEND_REPLICAS=3\nOCR_MAX_PAGES=500\nDMS_EXPORT_RETENTION_DAYS=\n' >> "$T/.env"
out="$(run --yes --skip-backup-check --image reg/lab-hub:new || true)"
grep -q "BACKEND_REPLICAS=3 wird nicht mehr gelesen" <<< "$out" && grep -q "OCR_MAX_PAGES=500 wird nicht mehr gelesen" <<< "$out" && ok "Warnung nennt alten Wert" || bad "keine Warnung: $out"
! grep -Eq '^(BACKEND_REPLICAS|OCR_MAX_PAGES|DMS_EXPORT_RETENTION_DAYS)=' "$T/.env" && ok "alte Zeilen entfernt" || bad "alte Zeilen stehen noch"
grep -qx 'BACKEND_REPLICAS=3' "$T/.env.vor-fest" 2>/dev/null && ok "alte Werte gesichert" || bad "keine Sicherung"
for n in $FIXED; do
  ! grep -Eq "^#?$n=" "$ROOT/deploy/.env.example" "$ROOT/deploy/swarm/stack.env.example" && ! grep -q "\${$n" "$ROOT/deploy/compose/compose.yaml" || bad "$n noch einstellbar (Vorlage/Compose)"
done
for n in $FIXED; do
  case "$n" in *_REPLICAS) continue ;; esac   # Replikate: stack.yaml bekommt sie fest von swarm-deploy.sh
  ! grep -q "\${$n" "$ROOT/deploy/swarm/stack.yaml" "$ROOT/deploy/swarm/stack.pinned.yaml" || bad "$n noch einstellbar (Stack)"
done
grep -qx 'replicas=2' "$ROOT/scripts/swarm-deploy.sh" && grep -qx 'workers=1' "$ROOT/scripts/swarm-deploy.sh" && ok "Replikate fest" || bad "swarm-deploy.sh liest Replikate aus der Umgebung"

# 9) WEBAUTHN_RP_ID ist ableitbar: ohne Zeile kein Fehler; ein anderer Host in PUBLIC_URL braucht die Freigabe
sed '/^WEBAUTHN_RP_ID=/d' "$T/.env" > "$T/.env.new"; mv "$T/.env.new" "$T/.env"
out="$(settings --check || true)"
! grep -q "WEBAUTHN_RP_ID" <<< "$out" && ok "--check ohne WEBAUTHN_RP_ID" || bad "--check verlangt WEBAUTHN_RP_ID: $out"
grep -q 'WEBAUTHN_RP_ID:-}' "$ROOT/deploy/compose/compose.yaml" && ok "Compose startet ohne WEBAUTHN_RP_ID" || bad "compose.yaml verlangt WEBAUTHN_RP_ID"
out="$(settings --set PUBLIC_URL=https://other.example.net || true)"
grep -q "allow-rp-id-change" <<< "$out" && grep -qx 'PUBLIC_URL=http://localhost' "$T/.env" && ok "Passkey-Domain bleibt geschützt" || bad "PUBLIC_URL still geändert: $out"

# 10) Laufende Revision ist ein Merge-Commit (Stand auf main): nur, was danach dazukam, auch wenn der neue Branch main
# zwischendurch hereingeholt hat ("Update branch"); Merge-Zeilen selbst erscheinen nicht.
M="$T/merge"; git init -q -b main "$M"
g() { git -C "$M" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
c() { g commit -q --allow-empty -m "$1"; }
m() { g merge -q --no-ff "$1" -m "$2"; }
c "Grundstand"
g checkout -q -b b; c "Vor dem Stand begonnen"
g checkout -q main; g checkout -q -b a; c "Schon ausgeliefert"
g checkout -q main; m a "Merge PR #1"; running="$(g rev-parse HEAD)"
g checkout -q b; m main "Merge branch main into b"; c "Nach dem Update"
g checkout -q main; m b "Merge PR #2"
lab reg/lab-hub:run "$running" org.opencontainers.image.revision
lab reg/lab-hub:merged "$(cd "$M" && "$ROOT/scripts/image-changes.sh" HEAD)" de.labhub.changes
out="$(LABELS="$T/labels" PATH="$T/bin:$PATH" "$ROOT/deploy/swarm/changes.sh" reg/lab-hub:run reg/lab-hub:merged 2>&1)"
grep -q "Vor dem Stand begonnen" <<< "$out" && grep -q "Nach dem Update" <<< "$out" && ok "Merge-Stand: neue Commits gelistet" || bad "Merge-Stand: neue Commits fehlen: $out"
! grep -Eq "Schon ausgeliefert|Grundstand" <<< "$out" && ok "Merge-Stand: Ausgeliefertes nicht gelistet" || bad "Merge-Stand: alte Commits gelistet: $out"
! grep -q "Merge " <<< "$out" && ok "Merge-Zeilen ausgeblendet" || bad "Merge-Zeilen sichtbar: $out"

# 11) Gleiches Tag (:latest): erst die laufende Revision lesen, dann ziehen, dann das neue Label
lab reg/lab-hub:latest "aaaaaaa000000000000000000000000000000000" org.opencontainers.image.revision
lab reg/lab-hub:latest "aaaaaaa${SEP}Alter Stand" de.labhub.changes
lab pull/reg/lab-hub:latest "ddddddd000000000000000000000000000000000" org.opencontainers.image.revision
# lab() ersetzt "/" durch "_": die Registry-Fassung in den Unterordner pull/ legen
mv "$T/labels/pull_reg_lab-hub_latest.org.opencontainers.image.revision" "$T/labels/pull/reg_lab-hub_latest.org.opencontainers.image.revision"
printf '%s' "ddddddd${SEP}Neu bei gleichem Tag${SEP}aaaaaaa${SEP}Alter Stand" > "$T/labels/pull/reg_lab-hub_latest.de.labhub.changes"
out="$(LABELS="$T/labels" PATH="$T/bin:$PATH" "$ROOT/deploy/swarm/changes.sh" reg/lab-hub:latest reg/lab-hub:latest 2>&1)"
grep -q "seit aaaaaaa" <<< "$out" && grep -q "Neu bei gleichem Tag" <<< "$out" && ! grep -q "Alter Stand" <<< "$out" && ok "gleiches Tag: neue Einträge" || bad "gleiches Tag: $out"

exit $fail
