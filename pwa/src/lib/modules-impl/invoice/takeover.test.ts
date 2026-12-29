import { describe, expect, it } from 'vitest';
import type { InvoiceTakeoverReport } from '#lib/api/client';
import { fieldLabel, noteGroups } from './takeover';

describe('takeover notes', () => {
	it('groups the notes, problems first, and names the field', () => {
		const notes = (['linked', 'rejected', 'linked'] as const).map((code, i) => ({ kind: 'customer', name: `N${i}`, code })) as InvoiceTakeoverReport['notes'];
		expect(noteGroups(notes).map((g) => [g.code, g.notes.length])).toEqual([['rejected', 1], ['linked', 2]]);
		expect(fieldLabel('addresses[0].country')).toBe('invoice.takeover.field.address');
		expect(fieldLabel('emails.email')).toBe('invoice.field.email');
		expect(fieldLabel(null)).toBeUndefined();
	});
});
