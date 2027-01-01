import { describe, expect, it } from 'vitest';
import type { DmsSource } from '#lib/api/client';
import { i18n, registerMessages } from '#lib/i18n/index.svelte';
import { folderLabel, ruleSentence, type MailRule } from './mail-rule';
import { sourcesDe, sourcesEn } from './messages-sources';
import { emptyMail, mailConfig, mailFromSource, validateMail } from './sources';

// Card 2769FC47: when the text of a mail becomes a PDF.
const rule = (match: MailRule['match'], ...conditions: [MailRule['conditions'][number]['type'], string][]): MailRule => ({ match, conditions: conditions.map(([type, value]) => ({ type, value })) });
const filled = { ...emptyMail(), host: 'imap.example.org', username: 'u', password: 'p' };
const source = (config: Record<string, unknown>) => ({ config: { host: 'imap.example.org', username: 'u', ...config } }) as unknown as DmsSource;

registerMessages({ de: sourcesDe, en: sourcesEn });
i18n.set('de'); // otherwise the language of the machine decides

describe('mail text rule', () => {
	it('says in plain words what happens', () => {
		expect(ruleSentence('never', rule('any'))).toBe('Der Mailtext wird nie aufgenommen.');
		expect(ruleSentence('always', rule('any'))).toBe('Der Text jeder neuen Mail wird als PDF aufgenommen.');
		expect(ruleSentence('rules', rule('any'))).toBe('Noch keine Bedingung: Es wird kein Mailtext aufgenommen.');
		expect(ruleSentence('rules', rule('any', ['folder', 'Belege'], ['flag', 'orange']))).toBe('Der Mailtext wird aufgenommen, wenn die Mail im Ordner „Belege“ liegt oder orange markiert ist.');
		expect(ruleSentence('rules', rule('all', ['flag', 'any'], ['sender', 'shop@example.org'], ['subject', 'Beleg']))).toBe(
			'Der Mailtext wird aufgenommen, wenn die Mail markiert ist und von „shop@example.org“ kommt und „Beleg“ im Betreff hat.'
		);
		expect(ruleSentence('rules', rule('any', ['sender', '']))).toBe('Der Mailtext wird aufgenommen, wenn die Mail von „…“ kommt.');
	});

	it('shows folders the way people know them', () => {
		expect(folderLabel('INBOX')).toBe('Posteingang');
		expect(folderLabel('INBOX.Büro', '.')).toBe('Posteingang / Büro');
		expect(folderLabel('Archiv/2026', '/')).toBe('Archiv / 2026');
		expect(folderLabel('Archiv/2026')).toBe('Archiv/2026');
	});

	it('keeps what existing sources do', () => {
		expect(mailFromSource(source({ include_body: false })).body_mode).toBe('never');
		expect(mailFromSource(source({ include_body: true })).body_mode).toBe('always');
		const saved = mailFromSource(source({ include_body: false, body_rule: rule('all', ['flag', 'red']) }));
		expect(saved.body_mode).toBe('rules');
		expect(saved.body_rule).toEqual(rule('all', ['flag', 'red']));
	});

	it('sends either the switch or the rule', () => {
		const conditions = rule('any', ['sender', ' shop@example.org ']);
		expect(mailConfig({ ...filled, body_mode: 'always', body_rule: conditions })).toMatchObject({ include_body: true });
		expect(mailConfig({ ...filled, body_mode: 'always', body_rule: conditions })).not.toHaveProperty('body_rule');
		expect(mailConfig({ ...filled, body_mode: 'rules', body_rule: conditions })).toMatchObject({ include_body: false, body_rule: rule('any', ['sender', 'shop@example.org']) });
	});

	it('finds empty conditions and two folders at once', () => {
		const check = (r: MailRule, mode: 'rules' | 'never' = 'rules') => validateMail({ ...filled, body_mode: mode, body_rule: r }, 'x', false);
		expect(check(rule('any', ['sender', ' ']))).toEqual(['ruleValueRequired']);
		expect(check(rule('any', ['sender', ' ']), 'never')).toEqual([]);
		expect(check(rule('all', ['folder', 'A'], ['folder', 'B']))).toEqual(['ruleTwoFolders']);
		expect(check(rule('any', ['folder', 'A'], ['folder', 'B'], ['subject', 'Kündigung']))).toEqual([]);
		expect(check(rule('any'))).toEqual([]);
	});
});
