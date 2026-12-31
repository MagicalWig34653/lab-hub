#!/usr/bin/env node
// Writes the licence and notice texts of all shipped SwiftPM and npm packages into one file. Runs in the image builds
// (Dockerfile, Dockerfile.worker) and fails when a package has no licence text.
//
//   node collect-licenses.mjs --resolved Package.resolved --checkouts <dir> --out <file> [--npm <pwa dir> --texts <dir>]
//
// --texts: <name>.txt for npm packages that publish no licence file (legal/npm-texts).
// Tests: node --test scripts/collect-licenses.test.mjs
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';

const args = process.argv.slice(2);
const opt = (n) => (args.includes(n) ? args[args.indexOf(n) + 1] : undefined);
const [resolved, checkouts, out, npm, texts] = ['--resolved', '--checkouts', '--out', '--npm', '--texts'].map(opt);

const LICENCE = /^(licen[cs]e|copying|unlicense)([._-](txt|md|apache|mit|bsd))*$/i;
const NOTICE = /^(notices?|copyright)([._-](txt|md))*$/i;
const problems = [];
const sections = [];

function add(title, dir, files) {
	for (const file of files) sections.push(`${'='.repeat(78)}\n${title}: ${relative(dir, file)}\n${'='.repeat(78)}\n${readFileSync(file, 'utf8').trim()}\n`);
}

// Licence files of a directory tree, vendored code included; test fixtures are not shipped.
function find(dir, recursive) {
	return readdirSync(dir, { withFileTypes: true })
		.flatMap((e) => {
			const path = join(dir, e.name);
			if (e.isDirectory()) return recursive && !['.git', 'Tests'].includes(e.name) ? find(path, true) : [];
			return e.isFile() && (LICENCE.test(e.name) || NOTICE.test(e.name)) ? [path] : [];
		})
		.sort();
}
const hasLicence = (dir, files) => files.some((f) => dirname(f) === dir && LICENCE.test(f.slice(dir.length + 1)));

const pins = JSON.parse(readFileSync(resolved, 'utf8')).pins;
for (const pin of [...pins].sort((a, b) => a.identity.localeCompare(b.identity))) {
	const name = pin.location.replace(/\.git$/, '').split('/').pop();
	const dir = join(checkouts, name);
	const files = existsSync(dir) ? find(dir, true) : [];
	if (!hasLicence(dir, files)) problems.push(`swift package ${name}: no licence text in ${dir}`);
	add(`swift: ${name} ${pin.state.version ?? pin.state.revision}`, dir, files);
}

let npmCount = 0;
if (npm) {
	const lock = JSON.parse(readFileSync(join(npm, 'package-lock.json'), 'utf8'));
	const seen = new Set();
	for (const [path, info] of Object.entries(lock.packages).sort(([a], [b]) => a.localeCompare(b))) {
		// Optional packages are native binaries of the build tools; none of them reaches the browser bundle.
		if (!path || info.optional) continue;
		const name = path.replace(/^.*node_modules\//, '');
		if (seen.has(`${name}@${info.version}`)) continue;
		seen.add(`${name}@${info.version}`);
		const dir = join(npm, path);
		if (!existsSync(dir)) {
			problems.push(`npm package ${name}: not installed in ${dir}`);
			continue;
		}
		let files = find(dir, false);
		let base = dir;
		if (!hasLicence(dir, files) && texts && existsSync(join(texts, `${name}.txt`))) {
			files = [...files, join(texts, `${name}.txt`)];
			base = texts;
		} else if (!hasLicence(dir, files)) {
			problems.push(`npm package ${name}: no licence text (add legal/npm-texts/${name}.txt with the upstream text)`);
		}
		add(`npm: ${name} ${info.version} (${info.license ?? 'see text'})`, base, files);
		npmCount++;
	}
}

if (problems.length) {
	for (const p of problems) console.error(`ERROR: ${p}`);
	process.exit(1);
}
const summary = `${pins.length} Swift packages${npm ? `, ${npmCount} npm packages` : ''}`;
mkdirSync(dirname(out), { recursive: true });
writeFileSync(out, `Licence and notice texts of the third-party packages in this lab-hub image (${summary}).\n\n${sections.join('\n')}`);
console.log(`${out}: ${summary}`);
