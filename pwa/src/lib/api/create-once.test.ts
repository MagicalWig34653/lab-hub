import { describe, expect, it } from 'vitest';
import { ApiError } from './client';
import { CreateOnce, isUnclear } from './create-once';

type Entry = { id: number; name: string };

/** A server that stores by key; `fail` says what happens to the next requests: the answer or the request itself gets lost, or it is refused. */
function setup() {
	const stored: Entry[] = [];
	const answers = new Map<string, { name: string; entry: Entry }>();
	const fail: ('answer' | 'request' | 'refuse' | null)[] = [];
	/** Names another entry carries already: the server refuses them every time. */
	const taken = new Set<string>();
	let changeFails: ApiError | null = null;
	const entries = new CreateOnce<{ name: string }, Entry>(
		async ({ name }, key) => {
			const now = fail.shift();
			if (now === 'request') throw new ApiError(0, 'network_error');
			if (now === 'refuse') throw new ApiError(422, 'validation_failed');
			if (taken.has(name)) throw new ApiError(409, 'conflict');
			const before = answers.get(key);
			if (before && before.name !== name) throw new ApiError(422, 'idempotency_key_reused');
			const entry = before?.entry ?? { id: stored.length + 1, name };
			if (!before) {
				stored.push(entry);
				answers.set(key, { name, entry });
			}
			if (now === 'answer') throw new ApiError(0, 'network_error');
			return entry;
		},
		async (created, { name }) => {
			if (changeFails) throw changeFails;
			created.name = name;
			return created;
		}
	);
	return { stored, fail, taken, entries, refuseChange: (e: ApiError | null) => (changeFails = e) };
}

describe('CreateOnce', () => {
	it('creates one entry when the answer got lost and the same input is saved again', async () => {
		const { stored, fail, entries } = setup();
		fail.push('answer', 'answer');
		await expect(entries.run({ name: 'a' })).rejects.toThrow();
		await expect(entries.run({ name: 'a' })).rejects.toThrow();
		await expect(entries.run({ name: 'a' })).resolves.toEqual({ id: 1, name: 'a' });
		expect(stored).toHaveLength(1);
	});

	it('puts input changed since then into that entry, whether or not the first request had arrived', async () => {
		for (const lost of ['answer', 'request'] as const) {
			const { stored, fail, entries } = setup();
			fail.push(lost);
			await expect(entries.run({ name: 'a' })).rejects.toThrow();
			await expect(entries.run({ name: 'b' })).resolves.toEqual({ id: 1, name: 'b' });
			expect(stored).toEqual([{ id: 1, name: 'b' }]);
		}
	});

	it('starts afresh after a refusal', async () => {
		const { stored, fail, entries } = setup();
		fail.push('refuse');
		await expect(entries.run({ name: '' })).rejects.toThrow();
		await entries.run({ name: 'b' });
		expect(stored).toEqual([{ id: 1, name: 'b' }]);
	});

	it('starts afresh after a clash with another entry, such as a number that is taken', async () => {
		const { stored, taken, entries } = setup();
		taken.add('a');
		await expect(entries.run({ name: 'a' })).rejects.toThrow();
		await entries.run({ name: 'b' });
		expect(stored).toEqual([{ id: 1, name: 'b' }]);
	});

	it('starts afresh when the lost request turns out to have been refused', async () => {
		const { stored, fail, entries } = setup();
		fail.push('request', 'refuse');
		await expect(entries.run({ name: '' })).rejects.toThrow();
		await entries.run({ name: 'b' });
		expect(stored).toEqual([{ id: 1, name: 'b' }]);
	});

	it('keeps to the entry when the changed input is refused', async () => {
		const { stored, fail, entries, refuseChange } = setup();
		fail.push('answer');
		await expect(entries.run({ name: 'a' })).rejects.toThrow();
		refuseChange(new ApiError(422, 'validation_failed'));
		await expect(entries.run({ name: '' })).rejects.toThrow();
		refuseChange(null);
		await entries.run({ name: 'c' });
		expect(stored).toEqual([{ id: 1, name: 'c' }]);
	});
});

it('only an answer of the server itself makes clear whether something was stored', () => {
	for (const e of [new ApiError(0, 'network_error'), new ApiError(502, 'http_502'), new ApiError(504, 'http_504'), new SyntaxError('cut off')]) expect(isUnclear(e)).toBe(true);
	for (const status of [400, 403, 409, 422, 500]) expect(isUnclear(new ApiError(status, 'x'))).toBe(false);
});
