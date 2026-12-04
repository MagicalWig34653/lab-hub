// WP-H1: Tests der Lizenzprüfung (scripts/generate-sbom.mjs) gegen ein synthetisches Mini-Repo mit echten Git-Checkouts.
// Aufruf: node --test scripts/generate-sbom.test.mjs   (Teil von scripts/ci.sh und der GitHub-CI)
import { execFileSync, spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { after, test } from 'node:test';
import assert from 'node:assert/strict';

const script = join(dirname(fileURLToPath(import.meta.url)), 'generate-sbom.mjs');
const base = mkdtempSync(join(tmpdir(), 'labhub-sbom-test-'));
after(() => rmSync(base, { recursive: true, force: true }));

const APACHE = 'Apache License\nVersion 2.0, January 2004\nTERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION\n';
const MIT = 'MIT License\nPermission is hereby granted, free of charge, to any person obtaining a copy\n';
const GPL = 'GNU GENERAL PUBLIC LICENSE\nVersion 3, 29 June 2007\n';
const BSSL_NIO = '1111111111111111111111111111111111111111';
const BSSL_CRYPTO = '2222222222222222222222222222222222222222';
const MARKERS = '<!-- inventar:start -->\n<!-- inventar:end -->\n';

let n = 0;
function write(file, text) {
	mkdirSync(dirname(file), { recursive: true });
	writeFileSync(file, text);
}
function gitRepo(dir, files) {
	for (const [f, t] of Object.entries(files)) write(join(dir, f), t);
	const g = (...a) => execFileSync('git', ['-C', dir, ...a], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
	g('init', '-q');
	g('add', '-A');
	g('-c', 'user.name=t', '-c', 'user.email=t@example.org', 'commit', '-qm', 'x');
	return g('rev-parse', 'HEAD');
}

// Mini-Repo: swift-nio-ssl und swift-crypto mit gebündeltem BoringSSL, ein MIT-Paket, zwei npm-Pakete.
// opts verändert einzelne Teile, damit jeder Test genau einen Fehler einbaut.
function fixture(opts = {}) {
	const root = join(base, `repo${n++}`);
	const co = join(root, 'checkouts');
	const header = opts.opensslHeader ? '/* Licensed under the OpenSSL license (the "License"). */\n' : '/* Licensed under the Apache License, Version 2.0 */\n';
	const pins = [
		['swift-nio-ssl', { 'LICENSE.txt': APACHE, 'Sources/CNIOBoringSSL/hash.txt': `derived from BoringSSL at revision ${BSSL_NIO}\n`, 'Sources/CNIOBoringSSL/a.c': header }],
		['swift-crypto', { 'LICENSE.txt': APACHE, 'Sources/CCryptoBoringSSL/hash.txt': `derived from BoringSSL at revision ${BSSL_CRYPTO}\n`, 'Sources/CCryptoBoringSSL/b.c': '/* Licensed under the Apache License, Version 2.0 */\n' }],
		['small-kit', { LICENSE: opts.swiftLicense ?? MIT }],
		// Identity klein, Checkout-Verzeichnis wie in der URL (Linux unterscheidet Groß-/Kleinschreibung)
		['CaseKit', { 'LICENSE.md': MIT }]
	].map(([id, files]) => ({
		identity: id.toLowerCase(), kind: 'remoteSourceControl', location: `https://github.com/example/${id}.git`,
		state: { revision: gitRepo(join(co, id), files), version: '1.0.0' }
	}));
	write(join(root, 'scripts/generate-sbom.mjs'), readFileSync(script, 'utf8'));
	write(join(root, 'backend/Package.resolved'), JSON.stringify({ pins, version: 3 }));
	write(join(root, 'pwa/package-lock.json'), JSON.stringify({
		lockfileVersion: 3,
		packages: {
			'': { name: 'pwa' },
			'node_modules/left-pad': { version: '1.3.0', license: 'MIT', dev: true, integrity: 'sha512-AAAA' },
			'node_modules/dual': { version: '2.0.0', license: opts.npmLicense ?? '(MIT OR CC0-1.0)' }
		}
	}));
	write(join(root, 'legal/THIRD-PARTY-NOTICES.md'), `BoringSSL at revision \`${BSSL_NIO}\`\n`);
	write(join(root, 'docs/LIZENZEN.md'), `# Lizenzen\n\n${MARKERS}\nEnde\n`);
	if (opts.overrides) write(join(root, 'legal/sbom/license-overrides.json'), JSON.stringify({ overrides: opts.overrides }));
	return { root, co };
}

function run(fx, ...extra) {
	const r = spawnSync('node', [join(fx.root, 'scripts/generate-sbom.mjs'), '--checkouts', fx.co, ...extra], { encoding: 'utf8' });
	return { code: r.status, out: r.stdout + r.stderr };
}
const sbom = (fx) => JSON.parse(readFileSync(join(fx.root, 'legal/sbom/lab-hub.cdx.json'), 'utf8'));
const doc = (fx) => readFileSync(join(fx.root, 'docs/LIZENZEN.md'), 'utf8');

test('erlaubte Lizenzen: erzeugen, danach --check grün und byte-gleich', () => {
	const fx = fixture();
	const first = run(fx);
	assert.equal(first.code, 0, first.out);
	const bytes = readFileSync(join(fx.root, 'legal/sbom/lab-hub.cdx.json'), 'utf8');
	assert.equal(run(fx).code, 0);
	assert.equal(readFileSync(join(fx.root, 'legal/sbom/lab-hub.cdx.json'), 'utf8'), bytes);
	const check = run(fx, '--check');
	assert.equal(check.code, 0, check.out);
	assert.match(check.out, /check-sbom: ok/);
});

test('gebündeltes BoringSSL beider Träger steht mit Revision aus hash.txt in der SBOM', () => {
	const fx = fixture();
	assert.equal(run(fx).code, 0);
	const purls = sbom(fx).components.map((c) => c.purl);
	assert.ok(purls.includes(`pkg:generic/boringssl@${BSSL_NIO}`), purls.join('\n'));
	assert.ok(purls.includes(`pkg:generic/boringssl@${BSSL_CRYPTO}`), purls.join('\n'));
});

test('Inventar in docs/LIZENZEN.md wird erzeugt und listet jede Abhängigkeit mit Lizenz', () => {
	const fx = fixture();
	assert.equal(run(fx).code, 0);
	const text = doc(fx);
	for (const row of ['| github.com/example/small-kit | 1.0.0 | MIT |', '| left-pad | 1.3.0 | MIT |', '| dual | 2.0.0 | (MIT OR CC0-1.0) |', BSSL_CRYPTO]) {
		assert.ok(text.includes(row), `fehlt: ${row}\n${text}`);
	}
	assert.match(text, /\nEnde\n$/, 'Text außerhalb der Marken bleibt erhalten');
});

test('Checkout-Verzeichnis folgt der URL, nicht der kleingeschriebenen Identity', () => {
	const fx = fixture();
	const r = run(fx);
	assert.equal(r.code, 0, r.out);
	assert.ok(doc(fx).includes('| github.com/example/CaseKit | 1.0.0 | MIT |'), doc(fx));
});

test('veraltetes Inventar in docs/LIZENZEN.md lässt --check scheitern', () => {
	const fx = fixture();
	assert.equal(run(fx).code, 0);
	writeFileSync(join(fx.root, 'docs/LIZENZEN.md'), doc(fx).replace('| left-pad | 1.3.0 | MIT |', '| left-pad | 1.2.0 | MIT |'));
	const r = run(fx, '--check');
	assert.equal(r.code, 1);
	assert.match(r.out, /LIZENZEN\.md.*nicht aktuell/);
});

test('unerlaubte npm-Lizenz (GPL-3.0-only) lässt die Prüfung scheitern', () => {
	const fx = fixture({ npmLicense: 'GPL-3.0-only' });
	const r = run(fx);
	assert.equal(r.code, 1);
	assert.match(r.out, /npm:dual@2\.0\.0: .*GPL-3\.0-only.*nicht erlaubt/);
});

test('unerlaubte Lizenz in einem Ausdruck mit OR scheitert ebenfalls', () => {
	const r = run(fixture({ npmLicense: '(MIT OR GPL-2.0-only)' }));
	assert.equal(r.code, 1);
	assert.match(r.out, /GPL-2\.0-only.*nicht erlaubt/);
});

test('SwiftPM-Paket mit nicht erkannter Lizenz (GPL-Text) scheitert', () => {
	const r = run(fixture({ swiftLicense: GPL }));
	assert.equal(r.code, 1);
	assert.match(r.out, /swiftpm:small-kit@1\.0\.0: Lizenz fehlt\/nicht zuordenbar/);
});

test('gebündeltes BoringSSL mit OpenSSL-Altheader scheitert (F-03)', () => {
	const r = run(fixture({ opensslHeader: true }));
	assert.equal(r.code, 1);
	assert.match(r.out, /OpenSSL-Lizenzheader/);
});

test('Ausnahme ohne Begründung und nicht mehr benötigte Ausnahme scheitern', () => {
	const r = run(fixture({ npmLicense: 'GPL-3.0-only', overrides: { 'npm:dual': { license: 'MIT' }, 'npm:weg': { license: 'MIT', reason: 'x' } } }));
	assert.equal(r.code, 1);
	assert.match(r.out, /Ausnahme npm:dual ohne license\/reason/);
	assert.match(r.out, /Ausnahme npm:weg wird nicht mehr gebraucht/);
});

test('veraltete SBOM lässt --check scheitern', () => {
	const fx = fixture();
	assert.equal(run(fx).code, 0);
	const bom = sbom(fx);
	bom.components.pop();
	writeFileSync(join(fx.root, 'legal/sbom/lab-hub.cdx.json'), JSON.stringify(bom, null, 2) + '\n');
	const r = run(fx, '--check');
	assert.equal(r.code, 1);
	assert.match(r.out, /lab-hub\.cdx\.json ist nicht aktuell/);
});
