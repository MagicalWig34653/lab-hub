import { describe, expect, it } from 'vitest';
import { ApiError } from '#lib/api/client';
import { canOpen, meansKey, recognizedKey, taxKey, typeKey, unitText } from './einvoice';
import { einvoiceDe, einvoiceEn } from './messages-einvoice';
import { classifyUploadError } from './upload.svelte';

const t = (key: string) => einvoiceDe[key];

describe('electronic invoices', () => {
	it('puts codes into plain words and keeps what it does not know readable', () => {
		expect([typeKey('381'), typeKey('999'), typeKey(undefined)].map(t)).toEqual(['Gutschrift', 'Rechnung', 'Rechnung']);
		expect([unitText('H87', t), unitText('KGM', t), unitText('ZZ9', t), unitText(undefined, t)]).toEqual(['Stück', 'kg', 'ZZ9', '']);
		expect([unitText('toString', t), unitText('constructor', t)]).toEqual(['toString', 'constructor']);
		expect(taxKey('S')).toBeNull();
		expect(t(taxKey('AE')!)).toContain('Reverse Charge');
		expect([meansKey('58'), meansKey('59'), meansKey('1')].map(t)).toEqual(['Überweisung', 'Lastschrift', 'Zahlungsart']);
	});

	it('names what a refused XML file is', () => {
		const order = new ApiError(415, 'xml_unsupported', 'x', undefined, [{ field: 'recognized', code: 'order' }]);
		expect(classifyUploadError(order)).toBe('not_invoice');
		expect(t(recognizedKey(order))).toBe('Bestellung');
		expect(recognizedKey(new ApiError(415, 'xml_unsupported'))).toBe('dms.einvoice.kind.other');
		for (const [status, code] of [[422, 'xml_unsafe'], [422, 'xml_invalid'], [413, 'xml_too_large']] as const) expect(classifyUploadError(new ApiError(status, code))).toBe('xml');
	});

	it('offers to open only what the server shows in the browser', () => {
		expect(canOpen({ mime: 'application/pdf' })).toBe(true);
		expect(canOpen({ filename: 'Foto.JPG' })).toBe(true);
		expect(canOpen({ mime: 'text/html', filename: 'x.html' })).toBe(false);
	});

	it('has the same texts in both languages', () => {
		expect(Object.keys(einvoiceEn).sort()).toEqual(Object.keys(einvoiceDe).sort());
	});
});
