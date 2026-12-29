import { describe, expect, it } from 'vitest';
import type { InvoiceTakeoverReport } from '#lib/api/client';
import { fieldLabel, noteGroups, readTakeoverFile } from './takeover';

describe('takeover file', () => {
	const file = { format: 'lab-hub-master-data', version: 1, customers: [{ origin_ref: 'a:1', name: 'Beispiel GmbH' }] };
	it('takes the file and leaves out what does not belong to it', () => {
		expect(readTakeoverFile(JSON.stringify({ ...file, dry_run: false, default_tax_rate: '19' }))).toEqual({ ...file, items: [] });
	});
	it('names foreign and empty files', () => {
		for (const text of ['', 'Name;Ort', 'null', '[]', '"x"', JSON.stringify({ ...file, format: 'x' }), JSON.stringify({ ...file, version: 2 }), JSON.stringify({ ...file, customers: 'x' })]) expect(readTakeoverFile(text), text).toBe('foreign');
		expect(readTakeoverFile(JSON.stringify({ ...file, customers: [] }))).toBe('empty');
	});
	it('groups the notes, problems first, and names the field', () => {
		const notes = (['linked', 'rejected', 'linked'] as const).map((code, i) => ({ kind: 'customer', name: `N${i}`, code })) as InvoiceTakeoverReport['notes'];
		expect(noteGroups(notes).map((g) => [g.code, g.notes.length])).toEqual([['rejected', 1], ['linked', 2]]);
		expect(fieldLabel('addresses[0].country')).toBe('invoice.takeover.field.address');
		expect(fieldLabel('emails.email')).toBe('invoice.field.email');
		expect(fieldLabel(null)).toBeUndefined();
	});
});
