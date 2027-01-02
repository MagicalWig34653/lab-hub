import type { ApiError } from '#lib/api/client';
import { einvoiceDe } from './messages-einvoice';

/** Code lists of EN 16931 (UN/ECE) in plain words; what is not listed here falls back to something readable. */

const known = (key: string): string | null => (key in einvoiceDe ? key : null);

export const typeKey = (code: string | undefined): string => known(`dms.einvoice.type.${code}`) ?? 'dms.einvoice.type.380';

const UNITS: Record<string, string> = {
	H87: 'piece', C62: 'piece', EA: 'piece', XPP: 'piece', PCE: 'piece', NAR: 'piece',
	HUR: 'hour', MIN: 'minute', DAY: 'day', WEE: 'week', MON: 'month', ANN: 'year', LS: 'flat', SET: 'set', XPK: 'pack', PK: 'pack'
};
const SYMBOLS: Record<string, string> = { KGM: 'kg', GRM: 'g', TNE: 't', LTR: 'l', MLT: 'ml', MTR: 'm', CMT: 'cm', KMT: 'km', MTK: 'm²', MTQ: 'm³', KWH: 'kWh', P1: '%' };

/** Unit in plain words; an unknown code is the supplier's own text and stays. */
export function unitText(code: string | undefined, t: (key: string) => string): string {
	if (!code) return '';
	if (Object.hasOwn(UNITS, code)) return t(`dms.einvoice.unit.${UNITS[code]}`);
	return Object.hasOwn(SYMBOLS, code) ? SYMBOLS[code] : code;
}

/** Tax category without a rate of its own, e.g. reverse charge; `null` for the ordinary rate. */
export const taxKey = (category: string | undefined): string | null => known(`dms.einvoice.tax.${category}`);

export function meansKey(code: string | undefined): string {
	if (['30', '31', '42', '57', '58'].includes(code ?? '')) return 'dms.einvoice.means.transfer';
	if (['49', '59'].includes(code ?? '')) return 'dms.einvoice.means.debit';
	if (['48', '54', '55'].includes(code ?? '')) return 'dms.einvoice.means.card';
	return code === '10' ? 'dms.einvoice.means.cash' : 'dms.einvoice.means.other';
}

/** What an XML file was taken for that is no invoice (`errors: [{ field: 'recognized', code }]`). */
export function recognizedKey(error: ApiError): string {
	return known(`dms.einvoice.kind.${error.fieldErrors.find((f) => f.field === 'recognized')?.code}`) ?? 'dms.einvoice.kind.other';
}

/** An embedded file the browser may show: the same kinds the server delivers for display. */
export const canOpen = (a: { mime?: string; filename?: string }): boolean =>
	/^(application\/pdf|image\/(png|jpeg|webp))$/.test(a.mime ?? '') || /\.(pdf|png|jpe?g|webp)$/i.test(a.filename ?? '');
