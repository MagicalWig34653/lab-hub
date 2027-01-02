#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Tests for the selection of the three test levels (scripts/test_level.py)."""
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_level as tl  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent


def repo_text(path):
    file = ROOT / path
    return file.read_text() if file.is_file() else None


class Selection(unittest.TestCase):
    def select(self, *paths, force=False, read=lambda path: ''):
        return tl.select(list(paths), force=force, read=read)

    def level(self, *paths, **kw):
        return self.select(*paths, **kw)['level']

    def test_docs_only(self):
        for paths in (['README.md'], ['docs/ROADMAP.md', 'docs/screenshots/a.png'], ['AGENTS.md', 'pwa/README.md']):
            self.assertEqual(self.level(*paths), 'docs', paths)

    def test_docs_read_by_checks_are_small(self):
        for path in tl.CHECKED_DOCS:
            self.assertTrue((ROOT / path).is_file(), path)
            got = self.select(path)
            self.assertEqual((got['level'], got['e2e']), ('small', False), path)

    def test_small_pwa_change_runs_only_its_specs(self):
        got = self.select('pwa/src/lib/modules-impl/dms/InboxPage.svelte', 'docs/FRONTEND.md')
        self.assertEqual((got['level'], got['e2e']), ('small', True))
        self.assertEqual(got['specs'], r'e2e-mock/(dms[^/]*)\.spec')
        got = self.select('pwa/src/lib/modules-impl/invoice/Totals.svelte')
        self.assertEqual(got['specs'], r'e2e-mock/(invoice[^/]*|foreign-orders)\.spec')
        self.assertEqual(self.select('pwa/e2e-mock/shell.spec.ts')['specs'], r'e2e-mock/(shell)\.spec')

    def test_shared_texts_and_style_run_all_specs(self):
        for path in ('pwa/src/lib/i18n/de.ts', 'pwa/src/routes/layout.css'):
            got = self.select(path, 'pwa/src/lib/modules-impl/dms/InboxPage.svelte')
            self.assertEqual((got['level'], got['specs']), ('small', ''), path)

    def test_backend_is_full(self):
        # a Swift build alone takes longer than the 10 minutes of a small change
        for path in ('backend/Sources/HubModuleInvoice/InvoiceCalculator.swift', 'backend/Tests/HubKitTests/Modules/InvoiceReportTests.swift'):
            self.assertTrue((ROOT / path).is_file(), path)
            self.assertEqual(self.level(path), 'full', path)

    def test_every_risk_area_is_full(self):
        risk = {
            'login': 'backend/Sources/HubCore/Auth/AuthRoutes.swift',
            'login page': 'pwa/src/routes/(public)/login/+page.svelte',
            'rights': 'pwa/src/lib/access.ts',
            'rights (module)': 'pwa/src/lib/modules-impl/dms/permissions.ts',
            'secrets': 'pwa/src/lib/modules-impl/dms/TokensPage.svelte',
            'encryption': 'backend/Sources/HubCore/Security/SecretBox.swift',
            'migration': 'backend/Sources/HubModuleInvoice/InvoiceMigrations.swift',
            'delete': 'pwa/src/lib/modules-impl/dms/TrashPage.svelte',
            'delete (retention)': 'backend/Sources/HubModuleDMS/Retention/Retention.swift',
            'mail and sources': 'pwa/src/lib/modules-impl/dms/SourceEditor.svelte',
            'update': 'deploy/swarm/update.sh',
            'deploy': 'compose.yaml',
            'installation': 'scripts/swarm-deploy.sh',
            'image': 'Dockerfile.worker',
            'CI file': '.github/workflows/ci.yml',
            'test tool': 'scripts/test_level.py',
            'dependency': 'backend/Package.resolved',
            'web dependency': 'pwa/package-lock.json',
            'licences shipped in the image': 'legal/THIRD-PARTY-NOTICES.md',
            'shared core': 'backend/Sources/HubCore/Database.swift',
            'shared assembly': 'backend/Sources/HubKit/Routes.swift',
            'API contract': 'contracts/openapi.yaml',
            'API client': 'pwa/src/lib/api/client.ts',
            'bridge': 'bridge/Package.swift',
            'unknown file': 'somewhere/new.thing',
        }
        for why, path in risk.items():
            with self.subTest(why):
                got = self.select('docs/ROADMAP.md', 'pwa/src/lib/i18n/de.ts', path)
                self.assertEqual(got['level'], 'full', f'{why}: {path}')

    def test_risky_content_is_full(self):
        for text in ('await api.DELETE(path)', 'if (workspace.can("dms.document.update"))', 'type="password"', 'remove(id)'):
            self.assertEqual(self.level('pwa/src/lib/modules-impl/dms/InboxPage.svelte', read=lambda p: text), 'full', text)

    def test_removed_or_renamed_code_is_full(self):
        self.assertEqual(self.level('pwa/src/lib/modules-impl/dms/InboxPage.svelte', read=lambda p: None), 'full')

    def test_removed_tests_and_texts_are_full(self):
        for path in ('pwa/e2e-mock/shell.spec.ts', 'pwa/src/lib/i18n/de.ts'):
            self.assertEqual(self.level(path, read=lambda p: None), 'full', path)

    def test_nothing_to_compare_with_is_full(self):
        self.assertEqual(self.level(), 'full')

    def test_label_forces_full(self):
        self.assertEqual(self.level('README.md', force=True), 'full')

    def test_real_files_of_the_repository(self):
        self.assertEqual(self.level('pwa/src/lib/modules-impl/invoice/Totals.svelte', read=repo_text), 'small')

    def test_events_without_a_reliable_base_are_full(self):
        self.assertEqual(tl.changed_paths('workflow_dispatch', {}, 'refs/heads/main'), [])
        self.assertEqual(tl.changed_paths('push', {}, 'refs/tags/v1.0.0'), [])


class Images(unittest.TestCase):
    """Image suites: main, tags, manual runs and the bundle pull request always, a single pull request only for the image."""
    FULL = {'level': 'full'}

    def images(self, paths, head='brain/some-card', labels=(), event='pull_request', level=None):
        return tl.needs_images(level or self.FULL, event, head, list(labels), paths)

    def test_single_pull_request_without_image_files(self):
        for path in ('backend/Sources/HubCore/Database.swift', '.github/workflows/ci.yml', 'scripts/ci-backend.sh',
                     'pwa/e2e/auth.spec.ts', 'compose.yaml'):
            self.assertFalse(self.images([path]), path)

    def test_single_pull_request_that_changes_the_image_or_its_tests(self):
        for path in ('Dockerfile', 'Dockerfile.worker', '.dockerignore', 'docker-entrypoint.sh', 'deploy/swarm/update.sh',
                     '.github/workflows/docker.yml', '.github/workflows/image-build.yml', 'scripts/deploy-smoke.sh',
                     'scripts/e2e-swarm-pinned.sh', 'scripts/e2e-invoice-stack.sh', 'scripts/test-backup-space.sh',
                     'scripts/sync-deploy-branch.sh', 'pwa/e2e/two-companies.spec.ts', 'pwa/e2e/invoice-filing.spec.ts',
                     'pwa/playwright.stack.config.ts'):
            self.assertTrue((ROOT / path).is_file(), path)
            self.assertTrue(self.images(['README.md', path]), path)

    def test_every_script_of_the_image_jobs_counts(self):
        workflow = (ROOT / '.github/workflows/docker.yml').read_text() + (ROOT / '.github/workflows/image-build.yml').read_text()
        scripts = set(re.findall(r'scripts/[\w.-]+\.sh', workflow))
        self.assertTrue(scripts)
        for path in scripts:
            self.assertTrue(self.images([path]), path)

    def test_bundle_label_unknown_diff_and_other_events(self):
        code = ['backend/Package.swift']
        self.assertTrue(self.images(code, head='brain/bundle-1-20270102'))
        self.assertTrue(self.images(code, head='bundle/two'))
        self.assertFalse(self.images(code, head='brain/unbundle-1'))
        self.assertTrue(self.images(code, labels=['full-tests']))
        self.assertTrue(self.images([]))
        for event in ('push', 'workflow_dispatch', 'schedule'):
            self.assertTrue(self.images(code, event=event), event)

    def test_never_below_full(self):
        for level in ('docs', 'small'):
            self.assertFalse(self.images(['Dockerfile'], level={'level': level}, event='push'), level)


def needs(level, e2e='false', image_suites='true', **results):
    jobs = {job: {'result': 'skipped', 'outputs': {}} for job in tl.JOBS}
    jobs['level'] = {'result': 'success', 'outputs': {'level': level, 'e2e': e2e, 'images': image_suites}}
    for job, result in results.items():
        jobs[job.replace('_', '-')] = {'result': result, 'outputs': {}}
    return jobs


class Gate(unittest.TestCase):
    FULL = {job.replace('-', '_'): 'success' for job in
            ('docs', 'pwa', 'pwa-e2e', 'backend', 'render-arm64', 'build', 'images', 'bridge', 'backend-e2e')}

    def test_docs(self):
        self.assertEqual(tl.gate(needs('docs', docs='success')), [])

    def test_small(self):
        self.assertEqual(tl.gate(needs('small', 'true', docs='success', pwa='success', pwa_e2e='success')), [])
        self.assertTrue(tl.gate(needs('small', 'true', docs='success', pwa='success')))

    def test_full_needs_every_job(self):
        self.assertEqual(tl.gate(needs('full', **self.FULL)), [])
        for job in self.FULL:
            with self.subTest(job):
                self.assertTrue(tl.gate(needs('full', **{**self.FULL, job: 'skipped'})))

    def test_full_without_image_suites(self):
        results = {**self.FULL, 'images': 'skipped'}
        self.assertEqual(tl.gate(needs('full', image_suites='false', **results)), [])
        self.assertTrue(tl.gate(needs('full', image_suites='false', **{**results, 'build': 'skipped'})))
        self.assertTrue(tl.gate(needs('full', image_suites='false', **{**results, 'images': 'failure'})))

    def test_cancelled_or_failed_is_never_fine(self):
        for result in ('cancelled', 'failure'):
            self.assertTrue(tl.gate(needs('docs', docs='success', backend=result)), result)

    def test_missing_selection_is_red(self):
        self.assertTrue(tl.gate({'level': {'result': 'failure', 'outputs': {}}}))


class Workflows(unittest.TestCase):
    ci = (ROOT / '.github/workflows/ci.yml').read_text()

    def test_gate_waits_for_every_job(self):
        self.assertIn(f"needs: [{', '.join(tl.JOBS)}]", self.ci)
        self.assertIn('name: test-scope (${{', self.ci)

    def test_images_get_tags_only_after_a_green_full_run(self):
        publish = self.ci.split('\n  publish:\n', 1)[1]
        self.assertIn('needs: [level, gate]', publish)
        self.assertIn("needs.level.outputs.level == 'full'", publish)
        self.assertIn("needs.gate.result == 'success'", publish)
        for name in ('docker.yml', 'image-build.yml'):
            self.assertNotIn('latest', (ROOT / '.github/workflows' / name).read_text().split('\njobs:', 1)[1].split('cache', 1)[0].replace('ubuntu-latest', ''))

    def job(self, name):
        return re.search(rf'\n  {name}:\n((?:    .*\n|\n)+)', self.ci)[1]

    def test_the_image_is_built_once_and_handed_on(self):
        self.assertIn('uses: ./.github/workflows/image-build.yml', self.job('build'))
        self.assertIn("all: ${{ needs.level.outputs.images == 'true' }}", self.job('build'))
        self.assertIn("if: needs.level.outputs.images == 'true'", self.job('images'))
        for name in ('images', 'bridge', 'backend-e2e'):
            self.assertIn('needs: [level, build]', self.job(name), name)
        for name in ('docker.yml', 'dms-ocr-failure.yml', 'bridge.yml'):
            text = (ROOT / '.github/workflows' / name).read_text()
            self.assertNotRegex(text, r'(?m)^ +file: Dockerfile(\.worker)?$', name)

    def test_nightly_starts_the_ci_workflow(self):
        nightly = (ROOT / '.github/workflows/nightly.yml').read_text()
        self.assertIn('schedule:', nightly)
        self.assertIn('scripts/test_level.py nightly', nightly)


if __name__ == '__main__':
    unittest.main()
