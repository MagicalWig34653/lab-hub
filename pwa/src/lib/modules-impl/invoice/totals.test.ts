// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { sqliteFiles, totalsZip, writeStore, zip, type Store } from '../../../../e2e/totals-store';
import { SqliteFile } from './sqlite';
import { countryCode, isIban, readTotalsZip } from './totals';

const read = (store: Store) => readTotalsZip(new Blob([new Uint8Array(totalsZip(store))]));

describe('SQLite file', () => {
	const values = (n: number) => [n % 7 ? n * 1000 - 5000 : null, [0, 1, -1, 127, -128, 40000, -8_388_608, 2 ** 31, -(2 ** 40), 2 ** 50][n % 10], n / 8 + 0.1, 'ä€𝄞'.repeat(n % 50), 'lang '.repeat((n * 37) % 3000), new Uint8Array((n * 91) % 6000).fill(n)];
	const columns = ['a', 'b', 'c', 'd', 'e', 'f'];
	for (const [name, setup] of [['small pages', 'PRAGMA page_size = 512'], ['large pages', 'PRAGMA page_size = 65536'], ['UTF-16', "PRAGMA encoding = 'UTF-16le'"], ['auto vacuum', 'PRAGMA auto_vacuum = FULL']])
		it(`reads the same as SQLite: ${name}`, () => {
			let wanted: unknown[] = [];
			const { db } = sqliteFiles((d) => {
				d.exec(`${setup}; CREATE TABLE t (id INTEGER PRIMARY KEY, "a" INTEGER, b NUMERIC(10, 2), c REAL, d VARCHAR, e TEXT)`);
				d.exec('INSERT INTO t (id, a) VALUES (-3, 1); ALTER TABLE t ADD COLUMN f BLOB; BEGIN');
				const insert = d.prepare('INSERT INTO t (a, b, c, d, e, f) VALUES (?, ?, ?, ?, ?, ?)');
				for (let n = 0; n < 1500; n++) insert.run(...values(n));
				d.exec('COMMIT; DELETE FROM t WHERE id % 5 = 0');
				wanted = d.prepare('SELECT * FROM t ORDER BY id').all().map((r) => ({ ...r }));
			});
			expect(wanted.length).toBeGreaterThan(1000);
			expect([...new SqliteFile(db).rows('t', ['id', ...columns])]).toEqual(wanted);
			expect([...new SqliteFile(db).rows('t', ['e', 'missing'])][1]).toEqual({ e: '' });
		});

	it('takes the open changes, up to the last finished one', () => {
		const files = sqliteFiles((d) => {
			d.exec('PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0; CREATE TABLE t (v TEXT); INSERT INTO t VALUES (1)');
			d.exec('PRAGMA wal_checkpoint(TRUNCATE); INSERT INTO t VALUES (2); UPDATE t SET v = 9 WHERE v = 1; INSERT INTO t VALUES (3)');
		});
		const all = (wal?: Uint8Array) => [...new SqliteFile(files.db, wal).rows('t', ['v'])].map((r) => r.v);
		expect(all()).toEqual(['1']);
		expect(all(files.wal)).toEqual(['9', '2', '3']);
		expect(all(files.wal!.subarray(0, -100))).toEqual(['9', '2']);
		const broken = Uint8Array.from(files.wal!);
		broken[broken.length - 1] ^= 1;
		expect(all(broken)).toEqual(['9', '2']);
	});

	it('gives up on a damaged file instead of running on', () => {
		const { db } = sqliteFiles((d) => {
			d.exec('CREATE TABLE t (v TEXT)');
			for (let n = 0; n < 400; n++) d.prepare('INSERT INTO t VALUES (?)').run('x'.repeat(200));
		});
		expect(() => new SqliteFile(db.subarray(0, 100))).toThrow();
		expect(() => [...new SqliteFile(db.subarray(0, db.length / 2)).rows('t', ['v'])]).toThrow();
	});
});

describe('Totals database', () => {
	it('reads a customer with everything there is', async () => {
		const data = await read({
			Client: [{ uniqueID: 'u-1', company: ' Birkenhof GmbH ', nr: 'K-100', isClient: 1, isSupplier: 1, dueDays: 14, taxId: 'DE 123 456 789', comments: 'Liefert\nfrüh', bankSepa: 'DE89 3704 0044 0532 0130 00', bankSwiftBic: 'COBADEFFXXX', bankAccountOwner: 'Erika Beispiel', defaultContact: 2, defaultAddress: 2 }],
			Address: [
				{ label: 'Lager', city: 'Fernab', country: 'Atlantis', client: 1 },
				{ label: 'Rechnung', streetNr: 'Am Hang 3', zip: '12345', city: 'Musterstadt', country: 'Deutschland', recipient: 'Hof 2', client: 1 },
				{ city: 'Fremd', client: 9 }
			],
			ClientContact: [
				{ firstName: 'Max', lastName: 'Muster', email: 'kaputt', client: 1 },
				{ firstName: 'Erika', lastName: 'Beispiel', email: 'erika@example.org', phone: '0123 456', mobile: '0170 1', client: 1 }
			]
		});
		expect(data?.customers).toEqual([
			{
				origin_ref: 'totals:client:u-1', kind: 'organization', name: 'Birkenhof GmbH', vat_id: 'DE123456789', is_customer: true, is_supplier: true,
				note: 'Kundennummer: K-100\nZahlungsziel in Tagen: 14\nAnsprechpartner: Erika Beispiel, Telefon 0123 456, Mobil 0170 1\nE-Mail: kaputt\nAnsprechpartner: Max Muster\nAdresszusatz: Hof 2\nLand: Atlantis\nBemerkung: Liefert\nfrüh',
				addresses: [{ label: 'Rechnung', street: 'Am Hang 3', postal_code: '12345', city: 'Musterstadt', country: 'DE' }, { label: 'Lager', city: 'Fernab' }],
				emails: [{ email: 'erika@example.org', label: 'Erika Beispiel' }],
				bank_accounts: [{ iban: 'DE89370400440532013000', bic: 'COBADEFFXXX', holder: 'Erika Beispiel' }]
			}
		]);
	});

	it('knows people, suppliers and entries without a name or mark, and drops no detail silently', async () => {
		const { customers } = (await read({
			Client: [{ uniqueID: 'u-1', company: '', isClient: 1, taxId: '12/345/67890', bankAccountNr: '12345', bankCode: '10020030' }, { uniqueID: 'u-2', isClient: 1 }, { company: 'Ohne Kennung', isSupplier: 1 }, { uniqueID: 'u-4', company: 'Ohne Art' }],
			ClientContact: [{ firstName: 'Max', lastName: 'Beispiel', phone: '0123', client: 1 }]
		}))!;
		expect(customers[0]).toMatchObject({ kind: 'person', name: 'Max Beispiel', first_name: 'Max', last_name: 'Beispiel', bank_accounts: [], note: 'Steuernummer: 12/345/67890\nTelefon 0123\nBankverbindung: 12345, 10020030' });
		expect(customers[0].vat_id).toBeUndefined();
		expect(customers[1].name).toBe('');
		expect(customers[2]).toMatchObject({ origin_ref: 'totals:client:pk:3:Ohne Kennung', is_customer: false, is_supplier: true });
		expect(customers[3]).toMatchObject({ is_customer: true, is_supplier: false });
	});

	it('reads articles of version 2: unit and tax rate at the article', async () => {
		const { items } = (await read({ Item: [{ uniqueID: 'i-1', title: 'Brett', desc: 'gehobelt', nr: 'B-1', unit: 'm', price: 12.5, tax: 7 }, { uniqueID: 'i-2', title: 'Kleinteil', price: 0.123456 }, { uniqueID: 'i-3', desc: 'Nur Text', price: 0.30000000000000004, tax: 0 }] }))!;
		expect(items).toEqual([
			{ origin_ref: 'totals:item:i-1', name: 'Brett', sku: 'B-1', description: 'gehobelt', unit: 'm', unit_price: '12.5', price_includes_tax: false, tax_rate: '7' },
			{ origin_ref: 'totals:item:i-2', name: 'Kleinteil', unit_price: '0.1235', price_includes_tax: false },
			{ origin_ref: 'totals:item:i-3', name: 'Nur Text', unit_price: '0.3', price_includes_tax: false, tax_rate: '0' }
		]);
	});

	it('reads articles of version 3: unit and tax rate behind the article', async () => {
		const { items } = (await read({
			Item: [{ uniqueID: 'i-1', title: 'A', price: 1, unit: 2, itemGroup: 1 }, { uniqueID: 'i-2', title: 'B', price: 1, itemGroup: 2 }, { uniqueID: 'i-3', title: 'C', price: 1 }],
			Unit: [{ displayString: 'Stk.' }, { displayString: 'Std.' }],
			ItemGroup: [{ taxGroup: 10 }, { taxGroup: 20 }],
			// group 10 has one rate for everyone, group 20 depends on the customer
			TaxRule: [{ taxGroup: 10, tax1Rate: 19 }, { taxGroup: 10, tax1Rate: 19 }, { taxGroup: 20, tax1Rate: 19 }, { taxGroup: 20, tax1Rate: 0 }]
		}))!;
		expect(items.map((i) => [i.unit, i.tax_rate])).toEqual([['Std.', '19'], [undefined, undefined], [undefined, undefined]]);
	});

	it('finds the attributes of sub-entities in the table of their root', async () => {
		const { db } = sqliteFiles((d) => {
			d.exec(`CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
				INSERT INTO Z_PRIMARYKEY VALUES (1, 'Record', 0, 0), (2, 'Client', 1, 0), (3, 'Item', 1, 0);
				CREATE TABLE ZRECORD (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZUNIQUEID VARCHAR, ZNR VARCHAR, ZNR1 VARCHAR, ZCOMPANY VARCHAR, ZTITLE VARCHAR, ZPRICE DECIMAL);
				INSERT INTO ZRECORD VALUES (1, 2, 'c', 'K-1', NULL, 'Birkenhof GmbH', NULL, NULL), (2, 3, 'i', NULL, 'B-1', NULL, 'Brett', 2)`);
		});
		const data = await readTotalsZip(new Blob([new Uint8Array(zip({ 'Beispiel.totalsdb': db }))]));
		expect(data?.customers.map((c) => [c.name, c.note])).toEqual([['Birkenhof GmbH', 'Kundennummer: K-1']]);
		expect(data?.items.map((i) => [i.name, i.sku, i.unit_price])).toEqual([['Brett', 'B-1', '2']]);
	});

	it('takes the database in use, not a backup deeper in the package, with its open changes', async () => {
		const store = (name: string) => ({ Client: [{ company: name }], Item: [] });
		const now = sqliteFiles((d) => {
			d.exec('PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0');
			writeStore(d, store('Heute GmbH'));
		});
		const old = sqliteFiles((d) => writeStore(d, store('Früher GmbH')));
		const file = zip({ 'A.totalsdb/Backup/A.db': old.db, 'A.totalsdb/Totals.db': now.db, 'A.totalsdb/Totals.db-wal': now.wal! });
		expect((await readTotalsZip(new Blob([new Uint8Array(file)])))?.customers.map((c) => c.name)).toEqual(['Heute GmbH']);
	});

	it('says no to everything else', async () => {
		const other = sqliteFiles((d) => d.exec('CREATE TABLE t (v TEXT)')).db;
		for (const content of [Buffer.from(''), Buffer.from('Name;Ort'), zip({}), zip({ 'a.txt': Buffer.from('x') }), zip({ 'a.db': other })]) expect(await readTotalsZip(new Blob([new Uint8Array(content)]))).toBeNull();
	});

	it('knows countries by name and checks account numbers', () => {
		expect(['Deutschland', 'germany', 'AT', 'Schweiz', 'Frankreich', 'Vereinigtes Königreich', 'UK', 'D'].map(countryCode)).toEqual(['DE', 'DE', 'AT', 'CH', 'FR', 'GB', 'GB', 'DE']);
		expect([countryCode(''), countryCode('Atlantis')]).toEqual([undefined, undefined]);
		expect([isIban('DE89370400440532013000'), isIban('DE00370400440532013000'), isIban('')]).toEqual([true, false, false]);
	});
});
