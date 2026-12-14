// Card 22D52A15: shared number handling of the document settings forms (operator card and tenant page).
export const MIB = 1024 * 1024;
export const GIB = 1024 * MIB;

const round2 = (n: number) => Math.round(n * 100) / 100;

/** Exact enough to read back (two decimals); unchanged fields are never sent, so a rounded display cannot change a stored value. */
export const mibText = (bytes: number | null) => (bytes === null ? '' : String(round2(bytes / MIB)));
export const gibText = (bytes: number | null) => (bytes === null ? '' : String(round2(bytes / GIB)));
/** For a ceiling shown as placeholder: rounded down, so the shown value is never above what is allowed. */
export const mibFloorText = (bytes: number) => String(Math.floor((bytes / MIB) * 100) / 100);

export const text = (value: string | number | null | undefined) => String(value ?? '').trim();

export type Amount = number | null | 'invalid' | 'positive';

/**
 * Empty = no own value (`null`). Otherwise a number times `factor`, whole bytes. `bind:value` on a number input yields a number or null.
 * `positive`: zero is refused (sizes), retention years allow 0.
 */
export function parseAmount(value: string | number | null | undefined, factor: number, options: { decimals?: boolean; zero?: boolean } = {}): Amount {
	const trimmed = text(value).replace(',', '.');
	if (trimmed === '') return null;
	const n = Number(trimmed);
	if (!Number.isFinite(n) || n < 0 || (!options.decimals && !Number.isInteger(n))) return 'invalid';
	const scaled = Math.round(n * factor);
	if (!options.zero && scaled <= 0) return 'positive';
	return scaled;
}

/** One reading of a number everywhere (field placeholder and hint): the locale's decimal sign, at most two decimals. */
export const localNumber = (value: string, locale: string) => (value === '' ? '' : new Intl.NumberFormat(locale, { maximumFractionDigits: 2 }).format(Number(value)));
