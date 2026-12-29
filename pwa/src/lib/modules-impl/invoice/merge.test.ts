import { describe, expect, it } from 'vitest';
import { emptyLine, mergeForm, type DraftForm } from './documents';

const base: DraftForm = { contactId: 'a', issueDate: '2026-12-05', deliveryDate: '', dueDate: '', buyerReference: '', headerText: '', footerText: '', note: '', lines: [emptyLine()] };

describe('mergeForm (save conflict)', () => {
	it('puts only the own changes on the stored version', () => {
		const result = mergeForm({ base, mine: { ...base, note: 'mine' } }, { ...base, deliveryDate: '2026-12-09' });
		expect(result.form).toEqual({ ...base, note: 'mine', deliveryDate: '2026-12-09' });
		expect(result.mine).toEqual(['note']);
		expect(result.both).toEqual([]);
	});

	it('names fields both sides changed differently', () => {
		const result = mergeForm({ base, mine: { ...base, note: 'mine' } }, { ...base, note: 'theirs' });
		expect(result.form.note).toBe('mine');
		expect(result.both).toEqual(['note']);
	});

	it('reports nothing when the stored version already has the change', () => {
		expect(mergeForm({ base, mine: { ...base, note: 'x' } }, { ...base, note: 'x' }).mine).toEqual([]);
	});
});
