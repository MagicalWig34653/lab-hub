import { describe, expect, it } from 'vitest';
import { bulkOutcome, bulkPayload, sameFilter, runInBlocks, skippedSummary, viewFilter, viewHref } from './views';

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
				reason,
				(n) => `und ${n} weitere`
			)
		).toBe('„Rechnung B“ (inzwischen geändert), „d“ (nicht mehr vorhanden)');
	});

	it('E48E431C: only the first five skipped documents are named, the others are counted', () => {
		const many = Array.from({ length: 12 }, (_, i) => ({ id: `d${i}`, status: 'conflict' }));
		const text = skippedSummary(many, (id) => id, () => 'x', (n) => `und ${n} weitere`);
		expect(text).toBe('„d0“ (x), „d1“ (x), „d2“ (x), „d3“ (x), „d4“ (x) und 7 weitere');
	});
});

describe('E48E431C: bulk edit in blocks', () => {
	const targets = Array.from({ length: 251 }, (_, i) => ({ id: String(i) }));
	const ok = (block: { id: string }[]) => ({ results: block.map((x) => ({ id: x.id, status: 'updated' as const })), updated: block.length });

	it('sends every document once and reports the progress', async () => {
		const sizes: number[] = [];
		const progress: number[] = [];
		const r = await runInBlocks(targets, async (b) => (sizes.push(b.length), ok(b)), (done) => progress.push(done));
		expect(sizes).toEqual([100, 100, 51]);
		expect(progress).toEqual([100, 200, 251]);
		expect(r).toMatchObject({ rest: [], error: null, result: { updated: 251 } });
		expect(r.result.results.map((x) => x.id)).toEqual(targets.map((x) => x.id));
	});

	it('stops at a failed block and returns what was not processed', async () => {
		let call = 0;
		const r = await runInBlocks(
			targets,
			async (b) => {
				if (++call === 2) throw new Error('offline');
				return ok(b);
			},
			() => {}
		);
		expect(call).toBe(2);
		expect(r.result.updated).toBe(100);
		expect(r.rest).toHaveLength(151);
		expect(r.error).toBeInstanceOf(Error);
	});
	it('stops between two blocks when asked to', async () => {
		let done = 0;
		const r = await runInBlocks(targets, async (b) => ok(b), (d) => (done = d), () => done >= 100);
		expect(r.result.updated).toBe(100);
		expect(r.rest).toHaveLength(151);
		expect(r.error).toBeNull();
	});
});
