#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Selects the test level of a change and judges the result (.github/workflows/ci.yml).

docs: only texts. small: script and unit checks, plus the mock E2E specs of the touched screens or the invoice backend
tests. full: everything. Anything that is not clearly harmless is full (sign-in, rights, secrets, encryption,
migrations, deleting, mail, deploy, CI and test tools, dependencies, shared code, removed files, unknown files).

    test_level.py select      write level/e2e/specs/backend of the current GitHub event to GITHUB_OUTPUT
    test_level.py gate        exit 1 unless every job needed for the level succeeded (env NEEDS = toJSON(needs))
    test_level.py nightly     start a full run unless the current main commit already has one
"""
import json
import os
import re
import subprocess
import sys

JOBS = ('level', 'docs', 'pwa', 'pwa-e2e', 'backend', 'backend-small', 'render-arm64', 'images', 'bridge', 'backend-e2e')
FULL_JOBS = ('docs', 'pwa', 'pwa-e2e', 'backend', 'render-arm64', 'images', 'bridge', 'backend-e2e')

# Documents that a script check or the deploy tests read: they run the script checks of a small change.
CHECKED_DOCS = ('docs/LIZENZEN.md', 'docs/DEPLOYMENT.md', 'docs/BETRIEB.md', 'docs/ANLEITUNG-S3.md', 'deploy/README.md')
# Pure invoice code (no database writes, no rights). Everything else in the backend is full.
SMALL_BACKEND = (
    'backend/Sources/HubModuleInvoice/InvoiceCalculator.swift',
    'backend/Sources/HubModuleInvoice/Reports/InvoiceListPage.swift',
    'backend/Sources/HubModuleInvoice/Reports/InvoiceReportCalculator.swift',
    'backend/Sources/HubModuleInvoice/Render/InvoiceLayoutModel.swift',
    'backend/Sources/HubModuleInvoice/Render/InvoiceStandardLayout.swift',
    'backend/Sources/HubModuleInvoice/Render/FacturXMetadata.swift',
)
_BACKEND_TEST = re.compile(r'backend/Tests/HubKitTests/Modules/Invoice\w*Tests\.swift')

# Screens of the two modules; names that stand for rights, secrets, deleting, mail or imports stay full.
_SCREEN = re.compile(r'pwa/src/(?:lib/modules-impl|routes/\(app\))/(dms|invoice)/[^ ]*\.(?:svelte|ts)')
_RISKY_NAME = re.compile(r'(?i)token|trash|source|scan|import|permission|manifest|retention|integrity|member|session|security')
_TEXTS = re.compile(r'pwa/src/lib/(?:i18n/(?:de|en)\.ts|modules-impl/(?:dms|invoice)/messages[\w-]*\.ts)')
_STYLE = re.compile(r'pwa/src/(?:routes/layout\.css|lib/theme/[\w.-]+)')
_SPEC = re.compile(r'pwa/e2e-mock/([\w-]+)\.spec\.ts')
# Guard on the content (before and after the change) of code that is small by its path.
_RISKY_CODE = re.compile(r'(?i)delete|destroy|remove|purge|trash|password|passkey|secret|token|permission|\bcan\(|\brole|'
                         r'webauthn|log ?out|sign ?in|\bmail|encrypt|migrat')


def is_docs(path):
    if path in CHECKED_DOCS or path.startswith(('.github/', 'legal/', 'backend/', 'contracts/', 'pwa/src/', 'pwa/static/')):
        return False
    return path.startswith('docs/') or path.endswith('.md')


def _harmless_code(path, read):
    return not _RISKY_CODE.search(read(path))


def _small(path, read):
    """(kind, spec pattern) of a harmless file, or None = full. Kind: docs, script, pwa, backend."""
    if is_docs(path):
        return 'docs', None
    if path in CHECKED_DOCS:
        return 'script', None
    if read(path) is None:
        return None                              # removed or renamed: a rebuild, not a small change
    if _TEXTS.fullmatch(path) or _STYLE.fullmatch(path):
        return 'pwa', ''                        # shown everywhere: all specs
    spec = _SPEC.fullmatch(path)
    if spec:
        return 'pwa', spec[1]
    screen = _SCREEN.fullmatch(path)
    if screen and not _RISKY_NAME.search(path.rsplit('/', 1)[-1]) and _harmless_code(path, read):
        return 'pwa', 'dms[^/]*' if screen[1] == 'dms' else 'invoice[^/]*|foreign-orders'
    if _BACKEND_TEST.fullmatch(path) or (path in SMALL_BACKEND and _harmless_code(path, read)):
        return 'backend', None
    return None


def select(paths, force=False, read=lambda path: None):
    """read(path) = content before and after the change, or None if the file is gone."""
    found = [_small(p, read) for p in paths]
    if force or not paths or None in found:
        return {'level': 'full', 'e2e': True, 'specs': '', 'backend': False}
    if all(kind == 'docs' for kind, _ in found):
        return {'level': 'docs', 'e2e': False, 'specs': '', 'backend': False}
    specs = [spec for kind, spec in found if kind == 'pwa']
    pattern = '' if not specs or '' in specs else 'e2e-mock/(%s)\\.spec' % '|'.join(sorted(set(specs)))
    return {'level': 'small', 'e2e': bool(specs), 'specs': pattern, 'backend': any(k == 'backend' for k, _ in found)}


def expected(outputs):
    """Jobs that have to succeed for the outputs of the level job."""
    level = outputs.get('level')
    if level == 'docs':
        return ['docs']
    if level == 'full':
        return list(FULL_JOBS)
    jobs = ['docs', 'pwa']
    if outputs.get('e2e') == 'true':
        jobs.append('pwa-e2e')
    if outputs.get('backend') == 'true':
        jobs.append('backend-small')
    return jobs


def gate(needs):
    """Problems as text; empty = green. Jobs skipped on purpose are fine, failed or cancelled ones never."""
    level = needs.get('level', {})
    if level.get('result') != 'success' or level.get('outputs', {}).get('level') not in ('docs', 'small', 'full'):
        return ['level selection did not succeed']
    required = expected(level['outputs'])
    problems = [f'{job}: missing' for job in required if job not in needs]
    return problems + [f'{job}: {info["result"]}' for job, info in needs.items()
                       if info['result'] != 'success' and (job in required or info['result'] != 'skipped')]


def _git(*args):
    return subprocess.run(['git', *args], capture_output=True, check=True).stdout.decode(errors='replace')


def base_revision(event_name, event, ref):
    """Revision to compare HEAD with, or None where there is nothing reliable."""
    if event_name == 'pull_request':
        return 'HEAD^1'                          # merge commit of the pull request against its base
    if event_name == 'push' and ref.startswith('refs/heads/'):
        return event.get('before')
    return None                                  # tags, releases, manual and nightly runs


def changed_paths(event_name, event, ref):
    """Changed files of the event, or [] (= full)."""
    base = base_revision(event_name, event, ref)
    if not base:
        return []
    try:
        out = _git('diff', '--name-only', '--no-renames', '-z', base, 'HEAD')
    except subprocess.CalledProcessError:
        return []                                # new branch or rewritten history
    return [p for p in out.split('\0') if p]


def content_reader(base):
    def read(path):
        if not os.path.isfile(path):
            return None
        with open(path, errors='replace') as handle:
            head = handle.read()
        try:
            return head + _git('show', f'{base}:{path}')
        except subprocess.CalledProcessError:
            return head                          # new file
    return read


def _gh(*args):
    return subprocess.run(['gh', *args], capture_output=True, text=True, check=True).stdout


def nightly():
    repo, sha = os.environ['GITHUB_REPOSITORY'], os.environ['GITHUB_SHA']
    runs = json.loads(_gh('api', f'repos/{repo}/actions/workflows/ci.yml/runs?head_sha={sha}&status=success'))
    for run in runs['workflow_runs']:
        jobs = json.loads(_gh('api', f'repos/{repo}/actions/runs/{run["id"]}/jobs?per_page=100'))['jobs']
        if any(j['name'] == 'test-scope (full)' and j['conclusion'] == 'success' for j in jobs):
            print(f'{sha} already has a green full run: {run["html_url"]}')
            return
    _gh('workflow', 'run', 'ci.yml', '--repo', repo, '--ref', 'main')
    print(f'full run started for {sha}')


def main(argv):
    command = argv[0] if argv else ''
    if command == 'gate':
        problems = gate(json.loads(os.environ['NEEDS']))
        print('\n'.join(problems) or 'all required jobs succeeded')
        return 1 if problems else 0
    if command == 'nightly':
        nightly()
    elif command == 'select':
        with open(os.environ['GITHUB_EVENT_PATH']) as handle:
            event = json.load(handle)
        name, ref = os.environ['GITHUB_EVENT_NAME'], os.environ['GITHUB_REF']
        labels = [label['name'] for label in event.get('pull_request', {}).get('labels', [])]
        got = select(changed_paths(name, event, ref), force='full-tests' in labels,
                     read=content_reader(base_revision(name, event, ref)))
        lines = (f'level={got["level"]}\ne2e={str(got["e2e"]).lower()}\nspecs={got["specs"]}\n'
                 f'backend={str(got["backend"]).lower()}\n')
        print(lines, end='')
        with open(os.environ['GITHUB_OUTPUT'], 'a') as handle:
            handle.write(lines)
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
