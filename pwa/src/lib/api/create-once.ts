import { ApiError } from './client';

/** No answer from the server itself (connection lost, gateway gave up): the request may have been carried out all the same. */
export const isUnclear = (e: unknown): boolean => !(e instanceof ApiError) || [0, 502, 503, 504].includes(e.status);

/** The server looked at the request and refused it: nothing was stored and the same request would be refused again.
 * `conflict`: it clashes with another entry (a number that is taken); a request still in work has a code of its own. */
const isRefused = (e: unknown): boolean => e instanceof ApiError && ([400, 404, 422].includes(e.status) || e.code === 'conflict');

/**
 * Creates one entry per form, also when an answer gets lost and the person saves again. The first request is repeated
 * unchanged under its key, so the server hands out what it stored then; input changed since goes into that entry (`change`).
 */
export class CreateOnce<Input, Result> {
	#open: { key: string; input: Input } | null = null;
	readonly #create: (input: Input, key: string) => Promise<Result>;
	readonly #change: (created: Result, input: Input) => Promise<Result>;

	constructor(create: (input: Input, key: string) => Promise<Result>, change: (created: Result, input: Input) => Promise<Result>) {
		this.#create = create;
		this.#change = change;
	}

	async run(input: Input): Promise<Result> {
		const earlier = this.#open;
		const same = JSON.stringify(earlier?.input) === JSON.stringify(input);
		if (earlier && !same) {
			let created: Result | undefined;
			try {
				created = await this.#send(earlier);
			} catch (e) {
				// refused: the earlier input was never stored, the new one starts afresh
				if (!isRefused(e)) throw e;
			}
			if (created !== undefined) return this.#change(created, input);
		}
		return this.#send(earlier && same ? earlier : { key: crypto.randomUUID(), input });
	}

	async #send(open: { key: string; input: Input }): Promise<Result> {
		this.#open = open;
		try {
			return await this.#create(open.input, open.key);
		} catch (e) {
			if (isRefused(e)) this.#open = null;
			throw e;
		}
	}
}
