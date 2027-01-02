#!/usr/bin/env bash
# WP-ST1 (AK-ST1-3), WP-ST8: Regeln für GitHub-Workflows. Aufruf: scripts/check-workflows.sh [Verzeichnis]   (Standard: .github/workflows)
#
# Alle Workflows: Actions auf Commit gepinnt, oberste Ebene `permissions` mit `contents: read` und ohne Schreibrecht,
#   kein pull_request_target.
# Prüf-Workflows (alle außer den publizierenden): keine Secrets, kein Schreibrecht, kein Image-Push, kein Release.
# Publizierende Workflows (WP-ST8: ci.yml, image-build.yml, release.yml, deploy-branch.yml):
#   Schreibrecht nur auf Job-Ebene und nur `contents` oder `packages`; als Secret nur GITHUB_TOKEN;
#   mit `contents: write` kein Auslöser pull_request (Fremdcode darf nie mit Schreibrecht laufen).
# nightly.yml: only `actions: write` on job level (starts ci.yml) and the workflow token; no pull_request.
set -euo pipefail
cd "$(dirname "$0")/.."

dir="${1:-.github/workflows}"
PUBLISH=" ci.yml image-build.yml release.yml deploy-branch.yml "
fail=0
err() { echo "FEHLER: $*" >&2; fail=1; }

shopt -s nullglob
files=("$dir"/*.yml "$dir"/*.yaml)
[ "${#files[@]}" -gt 0 ] || { echo "FEHLER: keine Workflow-Datei in $dir" >&2; exit 1; }

for f in "${files[@]}"; do
  code=$(sed 's/^[[:space:]]*#.*$//' "$f")   # reine Kommentarzeilen zählen nicht
  # jedes `uses:`, auch in Flow-Schreibweise `- { uses: ... }`
  unpinned=$(grep -E '(^|[[:space:]{,])uses:' <<< "$code" | grep -Ev 'uses:[[:space:]]+(\./|[^@[:space:]]+@[0-9a-f]{40}([[:space:],}]|$))' || true)
  [ -z "$unpinned" ] || err "$f: Action nicht auf Commit gepinnt:"$'\n'"$unpinned"
  { grep -Eq '^permissions:' <<< "$code" && grep -Eq '^[[:space:]]+contents:[[:space:]]*read' <<< "$code"; } || err "$f: permissions mit contents: read fehlt"
  # oberste Ebene: Block nach `permissions:` bis zur nächsten nicht eingerückten Zeile
  top=$(awk '/^permissions:/ { p = 1; print; next } p && /^[^[:space:]]/ { p = 0 } p' <<< "$code")
  ! grep -Eq 'write' <<< "$top" || err "$f: Schreibrecht auf oberster Ebene"
  ! grep -q 'pull_request_target' <<< "$code" || err "$f: pull_request_target"

  name=" $(basename "$f") "
  [[ "$PUBLISH" != *"$name"* ]] || name=" publish "
  case "$name" in
    " publish ")
      bad=$(grep -E ':[[:space:]]*write(-all)?([[:space:],}]|$)' <<< "$code" | grep -Ev '^[[:space:]]{4,}(contents|packages):[[:space:]]*write[[:space:]]*$' || true)
      [ -z "$bad" ] || err "$f: Schreibrecht außer contents/packages auf Job-Ebene:"$'\n'"$bad"
      other=$(grep -oE '(^|[^A-Za-z0-9_-])secrets(\.[A-Za-z0-9_]+|\[|[^A-Za-z0-9_.-]|$)' <<< "$code" | grep -Ev 'secrets\.GITHUB_TOKEN$' || true)
      [ -z "$other" ] || err "$f: Secret außer GITHUB_TOKEN"
      if grep -Eq '^[[:space:]]+contents:[[:space:]]*write' <<< "$code" && grep -Eq '(^|[[:space:],\[])pull_request([[:space:]]*:|[],[:space:]]|$)' <<< "$code"; then
        err "$f: contents: write mit Auslöser pull_request"
      fi
      ;;
    " nightly.yml ")
      bad=$(grep -E ':[[:space:]]*write(-all)?([[:space:],}]|$)' <<< "$code" | grep -Ev '^[[:space:]]{4,}actions:[[:space:]]*write[[:space:]]*$' || true)
      [ -z "$bad" ] || err "$f: only actions: write on job level"
      ! grep -Eq '(^|[^A-Za-z0-9_-])secrets([^A-Za-z0-9_-]|$)' <<< "$code" || err "$f: Secret"
      ! grep -Eq 'pull_request' <<< "$code" || err "$f: nightly with pull_request"
      ;;
    *)
      ! grep -Eq ':[[:space:]]*write(-all)?([[:space:],}]|$)' <<< "$code" || err "$f: Schreibrecht"
      ! grep -Eq '(^|[^A-Za-z0-9_-])secrets([^A-Za-z0-9_-]|$)|github\.token' <<< "$code" || err "$f: Secret oder Token"
      ! grep -Eq 'docker[[:space:]]+(image[[:space:]]+|compose[[:space:]]+)?push|--push|push:[[:space:]]*true|docker/login-action' <<< "$code" || err "$f: Image-Push"
      ! grep -Eqi 'gh[[:space:]]+release|release-action|action-gh-release|create-release' <<< "$code" || err "$f: Release"
      ;;
  esac
done

[ "$fail" = 0 ] && echo "check-workflows: ok (${#files[@]} Datei(en))"
exit "$fail"
