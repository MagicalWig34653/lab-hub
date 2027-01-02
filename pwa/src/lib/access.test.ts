import { describe, expect, it } from 'vitest';
import { accessTitle, splitByReach } from './access';
import { de } from './i18n/de';
import { en } from './i18n/en';

// Card CFEFB4A7 (acceptance): consent page and client list word every access of an AI client and say how far it reaches.
const scopes = [
	'backup.read', 'backup.run', 'dms.read', 'dms.suggest', 'dms.write', 'dms.folders.write', 'contact.contact.read', 'contact.contact.update',
	'invoice.items.read', 'invoice.items.write', 'invoice.customers.read', 'invoice.customers.write', 'invoice.layouts.read', 'invoice.layouts.write',
	'invoice.sender.read', 'invoice.sender.write',
	'invoice.documents.read', 'invoice.documents.write', 'invoice.documents.finalize',
	'invoice.payments.read', 'invoice.payments.write',
	'tenant.webhook.read', 'tenant.webhook.manage',
	'user.read', 'user.manage', 'tenant.member.read', 'tenant.member.invite', 'account.invitation.answer'
];

describe('access of AI clients', () => {
	it('has a plain title and explanation for every scope, in both languages', () => {
		for (const catalogue of [de, en] as Record<string, string>[]) {
			for (const scope of scopes) {
				for (const key of [`access.${scope}.title`, `access.${scope}.text`]) {
					expect(catalogue[key], key).toBeTruthy();
				expect(catalogue[key]).not.toMatch(/\b(backup|contact|dms|invoice|tenant)[._][a-z]/);
				}
			}
		}
		expect(accessTitle('backup.run', (key) => (de as Record<string, string>)[key]!)).toBe('Sicherung starten');
	});

	it('separates instance-wide access from access limited to a tenant', () => {
		expect(splitByReach(['backup.read', 'dms.read', 'backup.run', 'tenant.webhook.read', 'user.manage', 'tenant.member.read'])).toEqual({
			instance: ['backup.read', 'backup.run', 'user.manage'], tenant: ['dms.read', 'tenant.webhook.read', 'tenant.member.read']
		});
	});
});
