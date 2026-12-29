import { mkdtempSync, existsSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import { crc32, deflateRawSync } from 'node:zlib';

// Invented databases in the layout of Core Data (Z_PRIMARYKEY, Z<ENTITY>, Z<ATTRIBUTE>), as the invoice program Totals writes them, and
// the ZIP that the Finder makes of them. For the tests of "Kunden übernehmen" (card 2197CF55).

/** Runs `write` on a new database and returns its files as they are while it is still open: `wal` holds what is not merged yet. */
export function sqliteFiles(write: (db: DatabaseSync) => void): { db: Uint8Array<ArrayBuffer>; wal?: Uint8Array<ArrayBuffer> } {
	const dir = mkdtempSync(join(tmpdir(), 'totals-store-'));
	const path = join(dir, 'store.db');
	const db = new DatabaseSync(path);
	const content = (file: string) => new Uint8Array(readFileSync(file));
	try {
		write(db);
		return { db: content(path), wal: existsSync(`${path}-wal`) ? content(`${path}-wal`) : undefined };
	} finally {
		db.close();
		rmSync(dir, { recursive: true, force: true });
	}
}

/** Entity → rows; the row number (Z_PK) counts from 1. */
export type Store = Record<string, Record<string, SQLInputValue>[]>;
export function writeStore(db: DatabaseSync, store: Store) {
	db.exec('BEGIN; CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER)');
	Object.entries(store).forEach(([entity, rows], i) => {
		const columns = [...new Set(rows.flatMap(Object.keys))];
		const names = ['Z_PK', 'Z_ENT', 'Z_OPT', ...columns.map((c) => `Z${c.toUpperCase()}`)];
		db.prepare('INSERT INTO Z_PRIMARYKEY VALUES (?, ?, 0, 0)').run(i + 1, entity);
		db.exec(`CREATE TABLE Z${entity.toUpperCase()} ( Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER${names.slice(3).map((n) => `, ${n} BLOB`).join('')} )`);
		const insert = db.prepare(`INSERT INTO Z${entity.toUpperCase()} (${names.join(', ')}) VALUES (${names.map(() => '?').join(', ')})`);
		rows.forEach((row, n) => insert.run(n + 1, i + 1, 1, ...columns.map((c) => row[c] ?? null)));
	});
	db.exec('COMMIT');
}

/** A ZIP as macOS makes it: packed content, sizes only in the directory at the end. */
export function zip(files: Record<string, Uint8Array>): Buffer {
	const parts: Buffer[] = [];
	const directory: Buffer[] = [];
	let offset = 0;
	for (const [path, content] of Object.entries(files)) {
		const [name, packed] = [Buffer.from(path), deflateRawSync(content)];
		const local = Buffer.alloc(30);
		local.writeUInt32LE(0x04034b50, 0);
		local.writeUInt16LE(8, 6);
		local.writeUInt16LE(8, 8);
		local.writeUInt16LE(name.length, 26);
		const entry = Buffer.alloc(46);
		entry.writeUInt32LE(0x02014b50, 0);
		entry.writeUInt16LE(8, 8);
		entry.writeUInt16LE(8, 10);
		entry.writeUInt32LE(crc32(content), 16);
		entry.writeUInt32LE(packed.length, 20);
		entry.writeUInt32LE(content.length, 24);
		entry.writeUInt16LE(name.length, 28);
		entry.writeUInt32LE(offset, 42);
		parts.push(local, name, packed);
		directory.push(entry, name);
		offset += local.length + name.length + packed.length;
	}
	const end = Buffer.alloc(22);
	end.writeUInt32LE(0x06054b50, 0);
	end.writeUInt16LE(directory.length / 2, 8);
	end.writeUInt16LE(directory.length / 2, 10);
	end.writeUInt32LE(Buffer.concat(directory).length, 12);
	end.writeUInt32LE(offset, 16);
	return Buffer.concat([...parts, ...directory, end]);
}

/** The compressed package `Beispiel.totalsdb3` with the database in it. */
export function totalsZip(store: Store): Buffer {
	const { db } = sqliteFiles((d) => writeStore(d, { Client: [], Item: [], ...store }));
	return zip({ 'Beispiel.totalsdb3/Info.plist': Buffer.from('<plist/>'), 'Beispiel.totalsdb3/Totals.db': db, '__MACOSX/Beispiel.totalsdb3/._Totals.db': Buffer.from('x') });
}
