#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Selects the test level of a change and judges the result (.github/workflows/ci.yml).

docs: only texts. small: script and unit checks, plus the mock E2E specs of the touched screens. full: everything (every
backend change too: a Swift build alone takes longer than the 10 minutes of a small change). Anything that is not clearly harmless is full (sign-in, rights, secrets, encryption,
migrations, deleting, mail, deploy, CI and test tools, dependencies, shared code, removed files, unknown files).
A full run includes the image suites (docker.yml) everywhere except on a single pull request that leaves the image alone.

    test_level.py select      write level/e2e/specs/images of the current GitHub event to GITHUB_OUTPUT
    test_level.py gate        exit 1 unless every job needed for the level succeeded (env NEEDS = toJSON(needs))
    test_level.py nightly     start a full run unless the current main commit already has one
"""
import json
import os
import re
import subprocess
import sys

JOBS = ('level', 'docs', 'pwa', 'pwa-e2e', 'backend', 'render-arm64', 'build', 'images', 'bridge', 'backend-e2e')
FULL_JOBS = JOBS[1:]

# Documents that a script check or the deploy tests read: they run the script checks of a small change.
CHECKED_DOCS = ('docs/LIZENZEN.md', 'docs/DEPLOYMENT.md', 'docs/BETRIEB.md', 'docs/ANLEITUNG-S3.md', 'deploy/README.md')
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
    """(kind, spec pattern) of a harmless file, or None = full. Kind: docs, script, pwa."""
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
    return None


def select(paths, force=False, read=lambda path: None):
    """read(path) = content before and after the change, or None if the file is gone."""
    found = [_small(p, read) for p in paths]
    if force or not paths or None in found:
        return {'level': 'full', 'e2e': True, 'specs': ''}
    if all(kind == 'docs' for kind, _ in found):
        return {'level': 'docs', 'e2e': False, 'specs': ''}
    specs = [spec for kind, spec in found if kind == 'pwa']
    pattern = '' if not specs or '' in specs else 'e2e-mock/(%s)\\.spec' % '|'.join(sorted(set(specs)))
    return {'level': 'small', 'e2e': bool(specs), 'specs': pattern}


# What goes into the images or only the image suites run: a single pull request runs them only for these.
_IMAGE = re.compile(r'Dockerfile[\w.]*|\.dockerignore|docker-entrypoint\.sh|deploy/.*|\.github/workflows/(docker|image-build)\.yml|'
                    r'scripts/(deploy-smoke|sync-deploy-branch|swarm-backup-copy-check|export-image-licenses|test-update|'
                    r'test-backup-(service|space)|check-(pwa|start)-files|image-[\w-]+|e2e-swarm-\w+|e2e-invoice-stack)\.sh|'
                    r'pwa/e2e/(invoice-[\w-]+|two-companies)\.spec\.ts|pwa/playwright\.stack\.config\.ts')
_BUNDLE = re.compile(r'(brain/)?bundle[-/]')


def needs_images(got, event, head, labels, paths):
    """Do the image suites (docker.yml) belong to this run? head = branch of the pull request, paths [] = unknown."""
    if got['level'] != 'full':
        return False
    if event != 'pull_request' or _BUNDLE.match(head) or 'full-tests' in labels or not paths:
        return True
    return any(_IMAGE.fullmatch(p) for p in paths)


def expected(outputs):
    """Jobs that have to succeed for the outputs of the level job."""
    level = outputs.get('level')
    if level == 'docs':
        return ['docs']
    if level == 'full':
        return [job for job in FULL_JOBS if job != 'images' or outputs.get('images') != 'false']
    jobs = ['docs', 'pwa']
    if outputs.get('e2e') == 'true':
        jobs.append('pwa-e2e')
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
        pull = event.get('pull_request', {})
        labels = [label['name'] for label in pull.get('labels', [])]
        paths = changed_paths(name, event, ref)
        got = select(paths, force='full-tests' in labels, read=content_reader(base_revision(name, event, ref)))
        images = needs_images(got, name, pull.get('head', {}).get('ref', ''), labels, paths)
        lines = (f'level={got["level"]}\ne2e={str(got["e2e"]).lower()}\nspecs={got["specs"]}\n'
                 f'images={str(images).lower()}\n')
        print(lines, end='')
        with open(os.environ['GITHUB_OUTPUT'], 'a') as handle:
            handle.write(lines)
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
