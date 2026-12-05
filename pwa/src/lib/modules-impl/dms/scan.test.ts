import { describe, expect, it } from 'vitest';
import { de } from '#lib/i18n/de';
import { actionsFor, defaultChoice, deviceLabels, failureKey, isOpen, startBlock, statusKey } from './scan';
import { scanDe, scanEn } from './messages-scan';

const caps = { sources: ['flatbed', 'adf'], resolutions: [75, 150, 300], color_modes: ['color', 'gray'], formats: ['a4'] } as const;
const device = (over: object = {}) => ({ id: 'd', name: 'Test', bridge_name: 'B', online: true, busy: false, capabilities: caps, ...over }) as never;
const job = (state: string, over: object = {}) => ({ state, pages: 0, ...over }) as never;

describe('scan page logic (WP-BR3)', () => {
	it('preselects what the hub would default to, otherwise the first reported value', () => {
		expect(defaultChoice(device())).toEqual({ source: 'flatbed', resolution: 300, color: 'color' });
		expect(defaultChoice(device({ capabilities: { sources: ['adf'], resolutions: [75, 150], color_modes: ['bw'], formats: ['a4'] } }))).toEqual({
			source: 'adf',
			resolution: 75,
			color: 'bw'
		});
	});

	it('numbers devices that report the same name', () => {
		expect(deviceLabels([device({ id: 'a' }), device({ id: 'b' }), device({ id: 'c', name: 'Büro' })])).toEqual({ a: 'Test (1)', b: 'Test (2)', c: 'Büro' });
	});

	it('blocks the start for an offline bridge or a busy device', () => {
		expect(startBlock(device())).toBeNull();
		expect(startBlock(device({ online: false, busy: true }))).toBe('offline');
		expect(startBlock(device({ busy: true }))).toBe('busy');
	});

	it('offers only the commands the hub accepts in a state', () => {
		expect(actionsFor(job('waiting_for_page'))).toEqual({ next: true, finish: true, cancel: true });
		for (const state of ['queued', 'claimed', 'scanning']) expect(actionsFor(job(state))).toEqual({ next: false, finish: false, cancel: true });
		for (const state of ['uploading', 'done', 'failed', 'cancelled']) expect(actionsFor(job(state))).toEqual({ next: false, finish: false, cancel: false });
	});

	it('disables page commands while one is pending, cancel stays possible', () => {
		expect(actionsFor(job('waiting_for_page', { command: 'next_page' }))).toEqual({ next: false, finish: false, cancel: true });
		expect(actionsFor(job('waiting_for_page', { command: 'cancel' }))).toEqual({ next: false, finish: false, cancel: false });
		expect(statusKey(job('waiting_for_page', { command: 'cancel' }))).toBe('dms.scan.state.cancelling');
		expect(statusKey(job('scanning'))).toBe('dms.scan.state.scanning');
	});

	it('knows which jobs still need polling', () => {
		expect(isOpen(job('uploading'))).toBe(true);
		expect(isOpen(job('done'))).toBe(false);
	});

	it('has a German and English text for every error code and state', () => {
		const codes = ['bridge_lost', 'expired', 'device_unknown', 'params_invalid', 'scan_failed', 'scan_timeout', 'no_documents', 'too_many_pages', 'too_large', 'page_invalid', 'pdf_failed', 'upload_rejected', 'upload_expired', 'bridge_error'];
		const keys = [...codes.map(failureKey), failureKey('something_new'), ...['queued', 'claimed', 'scanning', 'waiting_for_page', 'uploading', 'done', 'failed', 'cancelled'].map((s) => statusKey(job(s)))];
		for (const key of keys) {
			expect(scanDe[key], key).toBeTruthy();
			expect(scanEn[key], key).toBeTruthy();
		}
		expect(failureKey('something_new')).toBe('dms.scan.error.unknown');
		expect(Object.keys(scanDe).sort()).toEqual(Object.keys(scanEn).sort());
		expect(de['error.scan_bridge_offline']).toBeTruthy();
	});
});
