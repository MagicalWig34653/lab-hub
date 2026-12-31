// node --test scripts/collect-licenses.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const script = join(dirname(fileURLToPath(import.meta.url)), 'collect-licenses.mjs');

function fixture(files) {
	const dir = mkdtempSync(join(tmpdir(), 'licenses-'));
	for (const [path, text] of Object.entries(files)) {
		mkdirSync(dirname(join(dir, path)), { recursive: true });
		writeFileSync(join(dir, path), typeof text === 'string' ? text : JSON.stringify(text));
	}
	return dir;
}

const swiftFiles = {
	'Package.resolved': { pins: [{ identity: 'demo', location: 'https://example.com/x/Demo.git', state: { version: '1.0.0' } }] },
	'checkouts/Demo/LICENSE.txt': 'demo licence',
	'checkouts/Demo/NOTICE.txt': 'demo notice',
	'checkouts/Demo/Sources/CVendored/LICENSE': 'vendored licence',
	'checkouts/Demo/Tests/data/LICENSE': 'test data licence'
};
const npmFiles = {
	'pwa/package-lock.json': {
		packages: {
			'': {},
			'node_modules/ui': { version: '2.0.0', license: 'MIT', dev: true },
			'node_modules/@s/bare': { version: '3.0.0', license: 'ISC' },
			'node_modules/native-linux': { version: '1.0.0', license: 'MIT', optional: true }
		}
	},
	'pwa/node_modules/ui/LICENSE-MIT.txt': 'ui licence',
	'pwa/node_modules/@s/bare/index.js': '',
	'texts/@s/bare.txt': 'kept text for bare'
};

function run(dir, npm = true) {
	const args = ['--resolved', join(dir, 'Package.resolved'), '--checkouts', join(dir, 'checkouts'), '--out', join(dir, 'out.txt')];
	if (npm) args.push('--npm', join(dir, 'pwa'), '--texts', join(dir, 'texts'));
	const r = spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });
	const out = r.status === 0 ? readFileSync(join(dir, 'out.txt'), 'utf8') : '';
	rmSync(dir, { recursive: true, force: true });
	return { ...r, out };
}

test('collects licence and notice texts of all shipped packages', () => {
	const r = run(fixture({ ...swiftFiles, ...npmFiles }));
	assert.equal(r.status, 0, r.stderr);
	for (const text of ['demo licence', 'demo notice', 'vendored licence', 'ui licence', 'kept text for bare']) assert.match(r.out, new RegExp(text));
	assert.match(r.out, /Demo 1\.0\.0/);
	assert.match(r.out, /@s\/bare 3\.0\.0/);
	assert.doesNotMatch(r.out, /test data licence|native-linux/);
});

test('swift only (worker image)', () => {
	const r = run(fixture(swiftFiles), false);
	assert.equal(r.status, 0, r.stderr);
	assert.doesNotMatch(r.out, /npm/);
});

test('fails when a swift package has no licence text', () => {
	const files = { ...swiftFiles };
	delete files['checkouts/Demo/LICENSE.txt'];
	const r = run(fixture(files), false);
	assert.equal(r.status, 1);
	assert.match(r.stderr, /Demo/);
});

test('a notice file alone does not count as licence text', () => {
	const r = run(fixture({ 'Package.resolved': swiftFiles['Package.resolved'], 'checkouts/Demo/NOTICE.txt': 'only notice' }), false);
	assert.equal(r.status, 1);
});

test('fails when an npm package has no licence text', () => {
	const files = { ...swiftFiles, ...npmFiles };
	delete files['texts/@s/bare.txt'];
	const r = run(fixture(files));
	assert.equal(r.status, 1);
	assert.match(r.stderr, /@s\/bare/);
});

test('fails when a required npm package is not installed', () => {
	const files = { ...swiftFiles, ...npmFiles };
	delete files['pwa/node_modules/ui/LICENSE-MIT.txt'];
	const r = run(fixture(files));
	assert.equal(r.status, 1);
	assert.match(r.stderr, /ui/);
});
