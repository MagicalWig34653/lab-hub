import type { DmsSource } from '#lib/api/client';
import { describe, expect, it } from 'vitest';
import { createInput, emptyFolder, fieldErrorKey, folderConfig, sourceErrorKey, validateFolder } from './sources';


describe('WP-F5b source drafts', () => {
	it('a folder source is created enabled, with a trimmed name and no password', () => {
		const input = createInput(' f ', { ...emptyFolder(), path: 'inbox' });
		expect(input).toMatchObject({ kind: 'folder', name: 'f', enabled: true });
		expect(input).not.toHaveProperty('password');
	});

	it('folder paths are relative, limited to the allowed characters and free of dot segments', () => {
		expect(validateFolder({ ...emptyFolder(), path: 'scans/2026' }, 'f')).toEqual([]);
		for (const path of ['', '/abs', '../x', 'a/../b', 'a//b', 'a;b', './a']) {
			expect(validateFolder({ ...emptyFolder(), path }, 'f').length, path).toBeGreaterThan(0);
		}
		expect(folderConfig({ path: ' scans ', interval_seconds: '60', stable_seconds: '0' })).toEqual({ path: 'scans', interval_seconds: 60, stable_seconds: 0 });
	});

	it('maps error codes to texts and unknown ones to a generic text', () => {
		expect(sourceErrorKey('imap_tls_failed')).toBe('dms.sources.error.imap_tls_failed');
		expect(sourceErrorKey('something_new')).toBe('dms.sources.error.unknown');
		expect(sourceErrorKey('folder_timeout')).toBe('dms.sources.error.folder_timeout');
		expect(sourceErrorKey('run_aborted')).toBe('dms.sources.error.run_aborted');
		expect(fieldErrorKey('password', 'secret_key_missing')).toBe('dms.sources.error.secret_key_missing');
		expect(fieldErrorKey('config.host', 'invalid')).toBe('dms.sources.fieldError.host');
		expect(fieldErrorKey('config.host', 'ip_literal_not_allowed')).toBe('dms.sources.fieldError.hostIp');
		expect(fieldErrorKey('config.host', 'target_not_allowed')).toBe('dms.sources.error.target_not_allowed');
		expect(fieldErrorKey('config.host', 'host_not_allowed')).toBe('dms.sources.error.host_not_allowed');
		expect(fieldErrorKey('config.port', 'port_not_allowed')).toBe('dms.sources.fieldError.portNotAllowed');
		expect(sourceErrorKey('target_not_allowed')).toBe('dms.sources.error.target_not_allowed');
		expect(sourceErrorKey('local_network_blocked')).toBe('dms.sources.error.local_network_blocked');
		expect(fieldErrorKey('config.host', 'local_network_blocked')).toBe('dms.sources.error.local_network_blocked');
		expect(sourceErrorKey('host_not_allowed')).toBe('dms.sources.error.host_not_allowed');
		expect(sourceErrorKey('port_not_allowed')).toBe('dms.sources.fieldError.portNotAllowed');
		expect(sourceErrorKey('imap_response_too_large')).toBe('dms.sources.error.imap_response_too_large');
	});
});
