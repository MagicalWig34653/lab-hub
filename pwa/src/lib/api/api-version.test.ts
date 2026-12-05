import { describe, expect, it } from 'vitest';
import { EXPECTED_API, checkApiVersion } from './api-version';

const answer = (body: unknown, status = 200) => async () => new Response(JSON.stringify(body), { status });

describe('AK-ST5-2 API version check', () => {
	it('is silent when the server speaks the expected API', async () => {
		expect(await checkApiVersion(answer({ server: '0.1.0', api: EXPECTED_API, schema: 3 }))).toBe('ok');
	});

	it('reports a different API major as mismatch', async () => {
		expect(await checkApiVersion(answer({ server: '9.0.0', api: '2', schema: 3 }))).toBe('mismatch');
	});

	it('does not claim a mismatch when the answer cannot be read', async () => {
		expect(await checkApiVersion(answer({}, 503))).toBe('unknown');
		expect(await checkApiVersion(async () => new Response('<html>proxy</html>'))).toBe('unknown');
		expect(await checkApiVersion(answer({ server: 'x' }))).toBe('unknown');
		expect(await checkApiVersion(async () => Promise.reject(new TypeError('offline')))).toBe('unknown');
	});
});
