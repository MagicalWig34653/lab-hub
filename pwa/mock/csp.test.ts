import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { contentSecurityPolicy } from './csp.ts';

// The mock server must send the CSP the backend sends (PWAStaticMiddleware), so the mock E2E run proves AK-ST4-2 "CSP compatible".
const swift = readFileSync('../backend/Sources/HubCore/Middleware/PWAStaticMiddleware.swift', 'utf8'); // vitest runs in pwa/

/** The directive list of `contentSecurityPolicy(indexHTML:)` in Swift, with `\(script)` as placeholder. */
function backendDirectives(): string[] {
	const body = swift.slice(swift.indexOf('static func contentSecurityPolicy'));
	const list = body.slice(body.indexOf('return ['), body.indexOf('].joined'));
	return [...list.matchAll(/"([^"]+)"/g)].map((m) => m[1]);
}

describe('mock CSP', () => {
	const html = '<html><head><script src="/theme-init.js"></script><script>\n\tstart();\n</script></head></html>';
	const hash = createHash('sha256').update('\n\tstart();\n').digest('base64');

	it('AK-ST4-2 allows only own scripts plus the hash of the one inline start script', () => {
		const script = contentSecurityPolicy(html)
			.split('; ')
			.find((d) => d.startsWith('script-src '));
		expect(script).toBe(`script-src 'self' 'sha256-${hash}'`);
	});

	it('matches the directives of the backend', () => {
		const expected = backendDirectives().map((d) => d.replace('\\(script)', `'self' 'sha256-${hash}'`));
		expect(expected.length).toBeGreaterThan(10);
		expect(contentSecurityPolicy(html).split('; ')).toEqual(expected);
	});
});
