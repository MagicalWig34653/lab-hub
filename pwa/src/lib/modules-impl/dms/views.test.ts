import { describe, expect, it } from 'vitest';
import { bulkOutcome, bulkPayload, sameFilter, skippedSummary, viewFilter, viewHref } from './views';

describe('WP-PA5 saved views', () => {
	it('AK-PA5-1: keeps only the overview filter keys with a value', () => {
		const sp = new URLSearchParams('q=Strom&tags=a,b&sort=amount&order=desc&utm=x&type=&open=1');
		expect(viewFilter(sp)).toEqual({ q: 'Strom', tags: 'a,b', sort: 'amount', order: 'desc', open: '1' });
	});

	it('AK-PA5-1: a view opens as a stable URL, and the active view is found regardless of key order', () => {
		expect(viewHref({ sort: 'amount', q: 'Strom' })).toBe('?q=Strom&sort=amount');
		expect(viewHref({})).toBe('?');
		expect(sameFilter({ q: 'Strom', sort: 'amount' }, { sort: 'amount', q: 'Strom' })).toBe(true);
		expect(sameFilter({ q: 'Strom' }, { q: 'Strom', open: '1' })).toBe(false);
	});
});

describe('WP-PA5 bulk edit', () => {
	it('AK-PA5-2: only chosen changes go into the request; "clear" sends null, "keep" sends nothing', () => {
		expect(bulkPayload({ type: 'keep', corr: 'keep', addTag: '', removeTag: '' })).toBeNull();
		expect(bulkPayload({ type: 't1', corr: 'clear', addTag: 'g1', removeTag: '' })).toEqual({ document_type_id: 't1', correspondent_id: null, add_tag_ids: ['g1'] });
		expect(bulkPayload({ type: 'keep', corr: 'keep', addTag: '', removeTag: 'g2' })).toEqual({ remove_tag_ids: ['g2'] });
	});

	it('AK-PA5-2: the outcome counts changed and skipped documents and keeps the skipped ones selected', () => {
		const out = bulkOutcome({
			updated: 2,
			results: [
				{ id: 'a', status: 'updated', rev: 3 },
				{ id: 'b', status: 'conflict' },
				{ id: 'c', status: 'updated', rev: 2 },
				{ id: 'd', status: 'not_found' }
			]
		});
		expect(out).toEqual({
			updated: 2,
			total: 4,
			skipped: ['b', 'd'],
			details: [
				{ id: 'b', status: 'conflict' },
				{ id: 'd', status: 'not_found' }
			]
		});
	});

	it('AK-PA5-2: the skipped documents are named with their reason', () => {
		const title = (id: string) => ({ b: 'Rechnung B', d: '' })[id] ?? id;
		const reason = (status: string) => ({ conflict: 'inzwischen geändert', not_found: 'nicht mehr vorhanden' })[status] ?? status;
		expect(
			skippedSummary(
				[
					{ id: 'b', status: 'conflict' },
					{ id: 'd', status: 'not_found' }
				],
				title,
				reason
			)
		).toBe('„Rechnung B“ (inzwischen geändert), „d“ (nicht mehr vorhanden)');
	});
});
