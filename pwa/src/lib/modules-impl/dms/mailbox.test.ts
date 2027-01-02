import type { DmsSource } from '#lib/api/client';
import { describe, expect, it } from 'vitest';
import { emptyMailbox, folderName, folderSentence, folderSettings, mailboxConfig, mailboxFromSource, mailboxProblems, newFolder } from './mailbox';

const source = (config: Record<string, unknown>) => ({ kind: 'mail', name: 'x', enabled: true, config }) as unknown as DmsSource;
const old = (config: Record<string, unknown> = {}) => mailboxFromSource(source({ host: 'imap.example.org', port: 993, username: 'u', mailbox: 'INBOX', ...config })).folders;

describe('card 96C2AA27 mailbox form', () => {
	it('the inbox takes new attachments only, any other folder also the mail and older ones; neither changes the mailbox', () => {
		expect(folderSettings(newFolder('INBOX', { since: '2027-01-01' }))).toEqual({ path: 'INBOX', pdf: true, images: false, mail_pdf: 'never', original: false, after: 'keep', since: '2027-01-01' });
		expect(folderSettings(newFolder('Steuer'))).toEqual({ path: 'Steuer', pdf: true, images: false, mail_pdf: 'always', original: false, after: 'keep' });
	});

	it('only what is chosen is sent', () => {
		const folder = newFolder('A', { after: 'read', flag_color: 'red', move_to: 'B', mail_pdf: 'never', original: true, only: true });
		expect(folderSettings(folder)).toEqual({ path: 'A', pdf: true, images: false, mail_pdf: 'never', original: false, after: 'read' });
	});

	it('the config never carries the password or the name', () => {
		const config = mailboxConfig({ ...emptyMailbox(), name: 'n', host: ' IMAP.Example.org ', username: 'u', password: 'secret', folders: [newFolder('INBOX')] });
		expect(config).toMatchObject({ host: 'imap.example.org', port: 993, username: 'u', interval_seconds: 300 });
		expect(JSON.stringify(config)).not.toContain('secret');
	});

	it('a source without folders is shown as it runs today: from now on, mails marked as read or moved', () => {
		const [inbox] = old();
		expect(inbox).toMatchObject({ path: 'INBOX', pdf: true, images: true, mail_pdf: 'rule', older: false, after: 'read' });
		expect(inbox.rule.conditions).toEqual([{ type: 'business', value: 'document' }]);
		expect(old({ processed_mailbox: 'Erledigt', keep_mail: 'never' })[0]).toMatchObject({ after: 'move', move_to: 'Erledigt', mail_pdf: 'never', original: false });
		expect(old({ sender_contains: 'a', subject_contains: 'b' })[0].filter).toMatchObject({ match: 'all', conditions: [{ type: 'sender', value: 'a' }, { type: 'subject', value: 'b' }] });
		expect(old({ include_body: true })[0].mail_pdf).toBe('always');
	});

	it('folders named by the old rule become folders of their own', () => {
		const folders = old({ body_rule: { match: 'any', conditions: [{ type: 'folder', value: 'Steuer' }, { type: 'sender', value: 'amt' }] } });
		expect(folders.map((f) => f.path)).toEqual(['INBOX', 'Steuer']);
		expect(folders[0].rule.conditions).toEqual([{ type: 'sender', value: 'amt' }]);
		expect(folders[1]).toMatchObject({ mail_pdf: 'always', older: true, after: 'keep', pdf: false });
		expect(folderName('Entw&APw-rfe &- mehr')).toBe('Entwürfe & mehr');
	});

	it('names what stands in the way of saving', () => {
		const folder = newFolder('A', { mail_pdf: 'rule', rule: { match: 'any', conditions: [{ type: 'sender', value: ' ' }] }, older: false, since: '', after: 'move', move_to: 'A' });
		const mailbox = { ...emptyMailbox(), name: 'n', host: 'h.example.org', username: 'u', folders: [folder] };
		expect(mailboxProblems(mailbox, true).map((p) => p.key)).toEqual(['dms.mailbox.problem.noCondition', 'dms.mailbox.problem.noDate', 'dms.mailbox.problem.noTarget']);
		expect(mailboxProblems({ ...mailbox, folders: [] }, false).map((p) => p.key)).toEqual(['dms.sources.problem.passwordRequired', 'dms.mailbox.problem.noFolder']);
	});

	it('"only certain mails" without a filled condition must not be saved as "every mail"', () => {
		const mailbox = { ...emptyMailbox(), name: 'n', host: 'h.example.org', username: 'u', folders: [newFolder('INBOX', { only: true })] };
		expect(mailboxProblems(mailbox, true).map((p) => p.key)).toEqual(['dms.mailbox.problem.noCondition']);
	});

	it('says in sentences what a folder does', () => {
		// Texts are not registered here, so the keys show which sentences are picked.
		expect(folderSentence(newFolder('Steuer', { after: 'flag' }), 'de').split(' ')).toEqual(['pdf.every', 'mailAlways', 'anyAge', 'flag'].map((k) => `dms.mailbox.say.${k}`));
	});
});
