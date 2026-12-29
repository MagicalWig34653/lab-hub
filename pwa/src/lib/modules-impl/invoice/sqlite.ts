/**
 * Reads whole tables from an SQLite file, in the browser and without a query language (card 2197CF55, page "Kunden übernehmen").
 * Own code instead of sql.js: that needs about 1 MB more to load and `wasm-unsafe-eval` in the content security policy, for a page that
 * only copies five small tables. The tests compare it with the real SQLite. File format: https://www.sqlite.org/fileformat2.html
 */
export type SqlValue = null | number | string | Uint8Array;

const bytesOf = (view: Uint8Array) => new DataView(view.buffer, view.byteOffset, view.byteLength);
export const isSqlite = (head: Uint8Array) => new TextDecoder('latin1').decode(head.subarray(0, 16)) === 'SQLite format 3\0';

export class SqliteFile {
	#db: Uint8Array;
	#wal = new Map<number, Uint8Array>();
	#pageSize: number;
	#usable: number;
	#text: TextDecoder;
	/** Table name → first page and column names. */
	#tables = new Map<string, { root: number; columns: string[]; rowid: string | null }>();

	/** `wal`: the file `…-wal` next to the database, with what the program has not merged into it yet. */
	constructor(db: Uint8Array, wal?: Uint8Array) {
		if (db.length < 512 || !isSqlite(db)) throw new Error('not a database');
		this.#db = db;
		const size = bytesOf(db).getUint16(16);
		this.#pageSize = size === 1 ? 65536 : size;
		if (this.#pageSize < 512) throw new Error('page size');
		if (wal) this.#readWal(wal);
		const first = this.#page(1);
		this.#usable = this.#pageSize - first[20];
		this.#text = new TextDecoder(['utf-8', 'utf-8', 'utf-16le', 'utf-16be'][bytesOf(first).getUint32(56)] ?? 'utf-8');
		for (const { values } of this.#walk(1, [0, 1, 3, 4])) {
			const [type, name, root, sql] = values;
			if (type === 'table' && typeof name === 'string' && typeof root === 'number' && typeof sql === 'string') this.#tables.set(name, { root, ...columnsOf(sql) });
		}
	}

	columns(table: string): string[] {
		return this.#tables.get(table)?.columns ?? [];
	}

	/** All rows with the named columns; nothing else is decoded. */
	*rows(table: string, wanted: string[]): Generator<Record<string, SqlValue>> {
		const info = this.#tables.get(table);
		if (!info) return;
		const names = wanted.filter((name) => info.columns.includes(name));
		for (const { rowid, values } of this.#walk(info.root, names.map((name) => info.columns.indexOf(name))))
			yield Object.fromEntries(names.map((name, i) => [name, name === info.rowid ? rowid : values[i]]));
	}

	#page(number: number): Uint8Array {
		const fromWal = this.#wal.get(number);
		if (fromWal) return fromWal;
		const page = this.#db.subarray((number - 1) * this.#pageSize, number * this.#pageSize);
		if (number < 1 || page.length < this.#pageSize) throw new Error('page missing');
		return page;
	}

	/** Every page counts up to the last finished transaction; a torn end is left out, as SQLite does. */
	#readWal(wal: Uint8Array) {
		if (wal.length < 32) return;
		const view = bytesOf(wal);
		const magic = view.getUint32(0);
		if (magic >>> 1 !== 0x377f0682 >>> 1 || view.getUint32(8) !== this.#pageSize) return;
		const little = (magic & 1) === 0;
		let [a, b] = [0, 0];
		const sum = (from: number, to: number) => {
			for (let i = from; i < to; i += 8) {
				a = (a + view.getUint32(i, little) + b) >>> 0;
				b = (b + view.getUint32(i + 4, little) + a) >>> 0;
			}
		};
		sum(0, 24);
		if (a !== view.getUint32(24) || b !== view.getUint32(28)) return;
		let open: [number, Uint8Array][] = [];
		for (let at = 32; at + 24 + this.#pageSize <= wal.length; at += 24 + this.#pageSize) {
			sum(at, at + 8);
			sum(at + 24, at + 24 + this.#pageSize);
			const salted = view.getUint32(at + 8) === view.getUint32(16) && view.getUint32(at + 12) === view.getUint32(20);
			if (!salted || a !== view.getUint32(at + 16) || b !== view.getUint32(at + 20)) return;
			open.push([view.getUint32(at), wal.subarray(at + 24, at + 24 + this.#pageSize)]);
			if (view.getUint32(at + 4) !== 0) {
				for (const [number, page] of open) this.#wal.set(number, page);
				open = [];
			}
		}
	}

	/** Table b-tree from left to right. */
	*#walk(root: number, wanted: number[]): Generator<{ rowid: number; values: SqlValue[] }> {
		const todo = [root];
		const seen = new Set<number>();
		while (todo.length > 0) {
			const number = todo.pop()!;
			if (seen.has(number)) throw new Error('page loop');
			seen.add(number);
			const page = this.#page(number);
			const view = bytesOf(page);
			const start = number === 1 ? 100 : 0;
			const kind = page[start];
			const cells = view.getUint16(start + 3);
			if (kind === 5) {
				const children: number[] = [];
				for (let i = 0; i < cells; i++) children.push(view.getUint32(view.getUint16(start + 12 + 2 * i)));
				todo.push(view.getUint32(start + 8), ...children.reverse());
			} else if (kind === 13) {
				for (let i = 0; i < cells; i++) {
					const [length, afterLength] = varint(page, view.getUint16(start + 8 + 2 * i));
					const [rowid, at] = varint(page, afterLength);
					yield { rowid, values: this.#record(this.#payload(page, at, length), wanted) };
				}
			} else throw new Error('page type');
		}
	}

	#payload(page: Uint8Array, at: number, length: number): Uint8Array {
		const most = this.#usable - 35;
		if (length <= most) return page.subarray(at, at + length);
		const least = Math.floor(((this.#usable - 12) * 32) / 255) - 23;
		const rest = least + ((length - least) % (this.#usable - 4));
		let filled = rest <= most ? rest : least;
		if (length > this.#db.length + this.#wal.size * this.#pageSize) throw new Error('payload');
		const all = new Uint8Array(length);
		all.set(page.subarray(at, at + filled));
		let next = bytesOf(page).getUint32(at + filled);
		while (filled < length) {
			const more = this.#page(next);
			const part = more.subarray(4, 4 + Math.min(this.#usable - 4, length - filled));
			all.set(part, filled);
			filled += part.length;
			next = bytesOf(more).getUint32(0);
		}
		return all;
	}

	#record(record: Uint8Array, wanted: number[]): SqlValue[] {
		const [headerLength, first] = varint(record, 0);
		const out: SqlValue[] = wanted.map(() => null);
		let body = headerLength;
		// Columns added to the table later are missing at the end of older rows: they stay null.
		for (let at = first, column = 0; at < headerLength; column++) {
			let type: number;
			[type, at] = varint(record, at);
			const size = type >= 12 ? (type - 12 - (type % 2)) / 2 : [0, 1, 2, 3, 4, 6, 8, 8, 0, 0, 0, 0][type];
			const slot = wanted.indexOf(column);
			if (slot >= 0) out[slot] = this.#value(type, record.subarray(body, body + size));
			body += size;
		}
		return out;
	}

	#value(type: number, data: Uint8Array): SqlValue {
		if (type === 0) return null;
		if (type >= 12) return type % 2 ? this.#text.decode(data) : data;
		if (type >= 8) return type - 8;
		if (type === 7) return bytesOf(data).getFloat64(0);
		let value = data[0] >= 128 ? -1 : 0;
		for (const byte of data) value = value * 256 + byte;
		return value;
	}
}

/** 1 to 9 bytes, 7 bits each; the ninth carries 8, which only negative row numbers need. */
function varint(data: Uint8Array, at: number): [value: number, next: number] {
	let value = 0;
	for (let i = 0; i < 8; i++) {
		const byte = data[at + i];
		if (byte === undefined) throw new Error('cut off');
		value = value * 128 + (byte & 127);
		if (byte < 128) return [value, at + i + 1];
	}
	const all = data.subarray(at, at + 8).reduce((sum, byte) => (sum << 7n) | BigInt(byte & 127), 0n);
	return [Number(BigInt.asIntN(64, (all << 8n) | BigInt(data[at + 8]))), at + 9];
}

/** Column names from `CREATE TABLE`; enough for the plain tables that Core Data writes. */
function columnsOf(sql: string): { columns: string[]; rowid: string | null } {
	const parts = sql.slice(sql.indexOf('(') + 1, sql.lastIndexOf(')')).split(/,(?![^(]*\))/).map((part) => part.trim());
	const columns = parts.map((part) => part.split(/\s/, 1)[0].replace(/^["'`[]|["'`\]]$/g, ''));
	const key = parts.findIndex((part) => /\sINTEGER\s+PRIMARY\s+KEY/i.test(part));
	return { columns, rowid: key < 0 ? null : columns[key] };
}
