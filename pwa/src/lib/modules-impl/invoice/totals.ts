import type { InvoiceTakeover } from '#lib/api/client';
import { isSqlite, SqliteFile, type SqlValue } from './sqlite';
import { readZip } from './zip';

/**
 * Customers, suppliers and articles from a database of the invoice program Totals 2 or 3 (card 2197CF55). Everything happens in the
 * browser; documents and all other content of the database stay on the device. What has no field of its own here goes into the note.
 */
export type MasterData = Pick<InvoiceTakeover, 'format' | 'version'> & { customers: NonNullable<InvoiceTakeover['customers']>; items: NonNullable<InvoiceTakeover['items']> };
type Customer = MasterData['customers'][number];
type Item = MasterData['items'][number];

/** `file`: the database, compressed in the Finder. `null`: no Totals database in it. */
export async function readTotalsZip(file: Blob): Promise<MasterData | null> {
	const entries = (await readZip(file)) ?? [];
	// Backups may lie deeper in the package: the database nearest to the top is the one in use.
	const depth = (name: string) => name.split('/').length;
	const candidates = entries.filter((e) => !/-(wal|shm)$/.test(e.name)).sort((a, b) => depth(a.name) - depth(b.name) || (a.name < b.name ? -1 : 1));
	for (const entry of candidates) {
		if (!isSqlite(await entry.read(16))) continue;
		const wal = entries.find((e) => e.name === `${entry.name}-wal`);
		const data = readTotals(new SqliteFile(await entry.read(), await wal?.read()));
		if (data) return data;
	}
	return null;
}

type Row = { pk: number; get(attribute: string): SqlValue; text(attribute: string): string; number(attribute: string): number | null; yes(attribute: string): boolean };

/** Rows of one Core Data entity: table `Z<ENTITY>`, columns `Z<ATTRIBUTE>`; sub-entities live in the table of their root entity. */
function entityReader(db: SqliteFile) {
	const entities = [...db.rows('Z_PRIMARYKEY', ['Z_ENT', 'Z_NAME', 'Z_SUPER'])].map((r) => ({ id: Number(r.Z_ENT), name: String(r.Z_NAME), parent: Number(r.Z_SUPER ?? 0) }));
	const rows = (name: string, attributes: string[]): Row[] => {
		const own = entities.find((e) => e.name === name);
		if (!own) return [];
		let root = own;
		for (let parent; (parent = entities.find((e) => e.id === root.parent && e !== root)); ) root = parent;
		const ids = new Set([own.id]);
		for (let before = 0; before !== ids.size; ) {
			before = ids.size;
			for (const e of entities) if (ids.has(e.parent)) ids.add(e.id);
		}
		const table = `Z${root.name.toUpperCase()}`;
		// Attributes of the same name in several sub-entities get numbered columns (ZNAME, ZNAME1): the one that is filled counts.
		const candidates = new Map(attributes.map((a) => [a, db.columns(table).filter((c) => new RegExp(`^Z${a.toUpperCase()}\\d*$`).test(c)).sort((x, y) => x.length - y.length || (x < y ? -1 : 1))]));
		const all = [...db.rows(table, ['Z_PK', 'Z_ENT', ...[...candidates.values()].flat()])].filter((r) => ids.has(Number(r.Z_ENT)));
		const filled = (column: string) => all.reduce((n, r) => n + (r[column] === null ? 0 : 1), 0);
		const column = new Map([...candidates].map(([a, names]) => [a, names.length > 1 ? names.reduce((best, c) => (filled(c) > filled(best) ? c : best)) : names[0]]));
		return all.map((r) => {
			const get = (a: string) => r[column.get(a) ?? ''] ?? null;
			const number = (a: string) => (typeof get(a) === 'number' ? (get(a) as number) : null);
			const text = (a: string) => (typeof get(a) === 'string' ? (get(a) as string).replaceAll('\0', '').trim() : '');
			return { pk: Number(r.Z_PK), get, text, number, yes: (a) => !!number(a) };
		});
	};
	return { rows, has: (name: string) => entities.some((e) => e.name === name) };
}

function readTotals(db: SqliteFile): MasterData | null {
	const { rows, has } = entityReader(db);
	if (!has('Client') || !has('Item')) return null;
	const byOwner = (list: Row[]) => Map.groupBy(list, (r) => r.number('client'));
	const addresses = byOwner(rows('Address', ['label', 'recipient', 'streetNr', 'zip', 'city', 'state', 'country', 'client']));
	const people = byOwner(rows('ClientContact', ['firstName', 'lastName', 'email', 'phone', 'mobile', 'fax', 'client']));
	const customers = rows('Client', ['uniqueID', 'company', 'nr', 'isClient', 'isSupplier', 'dueDays', 'taxId', 'comments', 'website', 'bankAccountNr', 'bankCode', 'bankName', 'bankSwiftBic', 'bankAccountOwner', 'bankSepa', 'defaultContact', 'defaultAddress'])
		.map((c) => customer(c, first(addresses.get(c.pk), c.number('defaultAddress')), first(people.get(c.pk), c.number('defaultContact'))));
	return { format: 'lab-hub-master-data', version: 1, customers, items: articles(rows) };
}

/** The marked entry first. */
const first = (list: Row[] = [], pk: number | null) => [...list.filter((r) => r.pk === pk), ...list.filter((r) => r.pk !== pk)];

/** Row numbers repeat in every database, so the name goes into the key: another database must never look like this one. */
const originRef = (kind: string, row: Row, name: string) => `totals:${kind}:${row.text('uniqueID') || `pk:${row.pk}:${name}`}`.slice(0, 200);

function customer(row: Row, addresses: Row[], people: Row[]): Customer {
	const fullName = (p: Row) => [p.text('firstName'), p.text('lastName')].filter(Boolean).join(' ');
	const company = row.text('company');
	const name = company || (people[0] ? fullName(people[0]) : '');
	const person = !company && people[0]?.text('firstName') && people[0].text('lastName') ? people[0] : undefined;
	const note: string[] = [];
	const remark = (label: string, value: string | number | null) => value && note.push(`${label}: ${value}`);

	remark('Kundennummer', row.text('nr'));
	const vat = row.text('taxId').replace(/[\s./-]/g, '').toUpperCase();
	const vatFits = /^[A-Z]{2}(?=.*\d)[A-Z0-9]{2,12}$/.test(vat);
	if (!vatFits) remark('Steuernummer', row.text('taxId'));
	remark('Zahlungsziel in Tagen', row.number('dueDays'));
	remark('Website', row.text('website'));

	const emails: NonNullable<Customer['emails']> = [];
	for (const p of people) {
		const email = p.text('email');
		if (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) && email.length <= 254) {
			if (!emails.some((e) => e.email.toLowerCase() === email.toLowerCase())) emails.push({ email, label: fullName(p).slice(0, 80) || undefined });
		} else remark('E-Mail', email);
		const reach = [['Telefon', 'phone'], ['Mobil', 'mobile'], ['Fax', 'fax']].filter(([, a]) => p.text(a)).map(([label, a]) => `${label} ${p.text(a)}`);
		const details = [p === person ? '' : fullName(p), ...reach].filter(Boolean).join(', ');
		if (details) note.push(p === person ? details : `Ansprechpartner: ${details}`);
	}

	const places = addresses.map((a) => {
		const country = countryCode(a.text('country'));
		if (!country) remark('Land', a.text('country'));
		remark('Adresszusatz', a.text('recipient'));
		remark('Bundesland', a.text('state'));
		return { label: a.text('label').slice(0, 80) || undefined, street: a.text('streetNr') || undefined, postal_code: a.text('zip') || undefined, city: a.text('city') || undefined, country };
	});

	const iban = [row.text('bankSepa'), row.text('bankAccountNr')].map((v) => v.replace(/\s/g, '').toUpperCase()).find(isIban);
	const bic = row.text('bankSwiftBic').replace(/\s/g, '').toUpperCase();
	if (!iban) remark('Bankverbindung', ['bankAccountOwner', 'bankSepa', 'bankAccountNr', 'bankCode', 'bankName', 'bankSwiftBic'].map(row.text).filter(Boolean).join(', '));
	remark('Bemerkung', row.text('comments'));

	return {
		origin_ref: originRef('client', row, name),
		kind: person ? 'person' : 'organization',
		name,
		first_name: person?.text('firstName'),
		last_name: person?.text('lastName'),
		vat_id: vatFits ? vat : undefined,
		note: note.join('\n') || undefined,
		is_customer: row.yes('isClient') || !row.yes('isSupplier'),
		is_supplier: row.yes('isSupplier'),
		addresses: places.filter((p) => p.street || p.postal_code || p.city),
		emails,
		bank_accounts: iban ? [{ iban, bic: /^[A-Z0-9]{8}([A-Z0-9]{3})?$/.test(bic) ? bic : undefined, holder: row.text('bankAccountOwner') || undefined }] : []
	};
}

function articles(rows: ReturnType<typeof entityReader>['rows']): Item[] {
	// Version 3: article group → tax group → one rule per customer group. It counts only when every customer group has the same rate.
	const taxGroup = new Map(rows('ItemGroup', ['taxGroup']).map((g) => [g.pk, g.number('taxGroup')]));
	const rules = Map.groupBy(rows('TaxRule', ['taxGroup', 'tax1Rate']), (r) => r.number('taxGroup'));
	const units = new Map(rows('Unit', ['displayString']).map((u) => [u.pk, u.text('displayString')]));
	return rows('Item', ['uniqueID', 'title', 'desc', 'nr', 'unit', 'price', 'tax', 'itemGroup']).map((i) => {
		const [title, sku, description] = [i.text('title'), i.text('nr'), i.text('desc')];
		const name = title || sku || description.split('\n')[0].slice(0, 200);
		const group = taxGroup.get(i.number('itemGroup') ?? -1);
		const rates = group ? [...new Set(rules.get(group)?.map((r) => r.number('tax1Rate')))] : [];
		// Version 2 keeps the rate at the article.
		const rate = i.number('tax') ?? (rates.length === 1 ? rates[0] : null);
		return {
			origin_ref: originRef('item', i, name),
			name,
			sku: sku || undefined,
			description: description && description !== name ? description : undefined,
			unit: i.text('unit') || units.get(i.number('unit') ?? -1) || undefined,
			unit_price: decimal(i.number('price') ?? 0),
			price_includes_tax: false,
			tax_rate: rate !== null && rate >= 0 && rate <= 100 ? decimal(rate) : undefined
		};
	});
}

/** Core Data keeps decimals as floating point numbers: 15 digits are exact, LAB hub has four decimal places. */
const decimal = (value: number) => String(Number(Number(value.toPrecision(15)).toFixed(4)));

let countries: Map<string, string> | undefined;
export function countryCode(name: string): string | undefined {
	if (!countries) {
		countries = new Map([['d', 'DE'], ['brd', 'DE'], ['a', 'AT'], ['uk', 'GB'], ['england', 'GB'], ['holland', 'NL'], ['usa', 'US']]);
		const letters = [...'ABCDEFGHIJKLMNOPQRSTUVWXYZ'];
		for (const language of ['de', 'en']) {
			const names = new Intl.DisplayNames([language], { type: 'region', fallback: 'none' });
			for (const code of letters.flatMap((a) => letters.map((b) => a + b))) {
				const known = names.of(code);
				// former codes (DD) lead to the one of today
				const today = new Intl.Locale(`und-${code}`).region!;
				if (known) for (const key of [code, known]) if (!countries.has(key.toLowerCase())) countries.set(key.toLowerCase(), today);
			}
		}
	}
	return countries.get(name.toLowerCase());
}

/** Check digits: the number, letters as 10 to 35, leaves 1 when divided by 97. */
export const isIban = (iban: string) =>
	/^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/.test(iban) && [...(iban.slice(4) + iban.slice(0, 4))].reduce((rest, c) => Number(`${rest}${parseInt(c, 36)}`) % 97, 0) === 1;
