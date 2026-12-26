#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Tests for the selection of the three test levels (scripts/test_level.py)."""
from pathlib import Path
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
            self.assertEqual((got['level'], got['e2e'], got['backend']), ('small', False, False), path)

    def test_small_pwa_change_runs_only_its_specs(self):
        got = self.select('pwa/src/lib/modules-impl/dms/InboxPage.svelte', 'docs/FRONTEND.md')
        self.assertEqual((got['level'], got['e2e'], got['backend']), ('small', True, False))
        self.assertEqual(got['specs'], r'e2e-mock/(dms[^/]*)\.spec')
        got = self.select('pwa/src/lib/modules-impl/invoice/Totals.svelte')
        self.assertEqual(got['specs'], r'e2e-mock/(invoice[^/]*|foreign-orders)\.spec')
        self.assertEqual(self.select('pwa/e2e-mock/shell.spec.ts')['specs'], r'e2e-mock/(shell)\.spec')

    def test_shared_texts_and_style_run_all_specs(self):
        for path in ('pwa/src/lib/i18n/de.ts', 'pwa/src/routes/layout.css'):
            got = self.select(path, 'pwa/src/lib/modules-impl/dms/InboxPage.svelte')
            self.assertEqual((got['level'], got['specs']), ('small', ''), path)

    def test_small_backend_change(self):
        for path in (*tl.SMALL_BACKEND, 'backend/Tests/HubKitTests/Modules/InvoiceReportTests.swift'):
            self.assertTrue((ROOT / path).is_file(), path)
            got = self.select(path)
            self.assertEqual((got['level'], got['e2e'], got['backend']), ('small', False, True), path)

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
        self.assertEqual(self.level('backend/Sources/HubModuleInvoice/InvoiceCalculator.swift', read=lambda p: 'try await row.delete()'), 'full')

    def test_removed_or_renamed_code_is_full(self):
        self.assertEqual(self.level('pwa/src/lib/modules-impl/dms/InboxPage.svelte', read=lambda p: None), 'full')

    def test_removed_tests_and_texts_are_full(self):
        for path in ('pwa/e2e-mock/shell.spec.ts', 'backend/Tests/HubKitTests/Modules/InvoiceReportTests.swift', 'pwa/src/lib/i18n/de.ts'):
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


def needs(level, e2e='false', small_backend='false', **results):
    jobs = {job: {'result': 'skipped', 'outputs': {}} for job in tl.JOBS}
    jobs['level'] = {'result': 'success', 'outputs': {'level': level, 'e2e': e2e, 'backend': small_backend}}
    for job, result in results.items():
        jobs[job.replace('_', '-')] = {'result': result, 'outputs': {}}
    return jobs


class Gate(unittest.TestCase):
    FULL = {job.replace('-', '_'): 'success' for job in
            ('docs', 'pwa', 'pwa-e2e', 'backend', 'render-arm64', 'images', 'bridge', 'backend-e2e')}

    def test_docs(self):
        self.assertEqual(tl.gate(needs('docs', docs='success')), [])

    def test_small(self):
        self.assertEqual(tl.gate(needs('small', 'true', docs='success', pwa='success', pwa_e2e='success')), [])
        self.assertTrue(tl.gate(needs('small', small_backend='true', docs='success', pwa='success')))

    def test_full_needs_every_job(self):
        self.assertEqual(tl.gate(needs('full', **self.FULL)), [])
        for job in self.FULL:
            with self.subTest(job):
                self.assertTrue(tl.gate(needs('full', **{**self.FULL, job: 'skipped'})))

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
        self.assertNotIn('latest', (ROOT / '.github/workflows/docker.yml').read_text().split('\njobs:', 1)[1].split('cache', 1)[0])

    def test_nightly_starts_the_ci_workflow(self):
        nightly = (ROOT / '.github/workflows/nightly.yml').read_text()
        self.assertIn('schedule:', nightly)
        self.assertIn('scripts/test_level.py nightly', nightly)


if __name__ == '__main__':
    unittest.main()
