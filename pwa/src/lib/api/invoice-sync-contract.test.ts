// @vitest-environment node
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { beforeAll, describe, expect, it } from 'vitest';
import Ajv, { type ValidateFunction } from '@redocly/ajv';

const contract = new URL('../../../../contracts/invoice-sync/v1/', import.meta.url);

function readJSON(file: string) {
	return JSON.parse(readFileSync(new URL(file, contract), 'utf8'));
}

describe('invoice-sync/v1 (AK-R4a-1)', () => {
	let validate: ValidateFunction;
	beforeAll(() => {
		validate = new Ajv({ allErrors: true }).compile(readJSON('manifest.schema.json'));
	});

	it('accepts two independent tenant snapshots with overlapping source identifiers', () => {
		const first = readJSON('examples/tenant-a.json');
		const second = readJSON('examples/tenant-b.json');
		for (const fixture of [first, second]) {
			expect(validate(fixture), JSON.stringify(validate.errors)).toBe(true);
		}
		expect(first.tenant_id).not.toBe(second.tenant_id);
		expect(first.documents[0].origin_ref).toBe(second.documents[0].origin_ref);
		expect(first.documents[0].number).toBe(second.documents[0].number);
		expect(first.series[0].source_id).toBe(second.series[0].source_id);
		expect(first.series[0].counters[0].last_value).not.toBe(second.series[0].counters[0].last_value);
	});

	it('describes the exact bytes of the synthetic attachment', () => {
		const manifest = readJSON('examples/tenant-a.json');
		const bytes = readFileSync(new URL('examples/attachment.txt', contract));
		expect(manifest.documents[0].attachments[0]).toMatchObject({
			sha256: createHash('sha256').update(bytes).digest('hex'),
			size_bytes: bytes.length
		});
	});

	it('rejects unknown versions, data of the wrong shape, and floating-point money', () => {
		const version = readJSON('examples/tenant-a.json');
		version.protocol = 'invoice-sync/v2';
		expect(validate(version)).toBe(false);

		const number = readJSON('examples/tenant-a.json');
		number.documents[0].lines[0].unit_price = 100.12;
		expect(validate(number)).toBe(false);

		const final = readJSON('examples/tenant-a.json');
		delete final.documents[0].finalized_at;
		expect(validate(final)).toBe(false);

		const origin = readJSON('examples/tenant-a.json');
		origin.documents[0].origin_ref = 'hub:123';
		expect(validate(origin)).toBe(false);

		const digest = readJSON('examples/tenant-a.json');
		digest.documents[0].attachments[0].sha256 = 'f'.repeat(63);
		expect(validate(digest)).toBe(false);

		const counter = readJSON('examples/tenant-a.json');
		counter.series[0].counters[0].period = '2026-01';
		expect(validate(counter)).toBe(false);
	});
});
