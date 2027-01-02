<script lang="ts">
	import { dmsSourcesApi } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import MailConditions from './MailConditions.svelte';
	import Switch from './Switch.svelte';
	import { colorKeys, colors, folderLabel, folderSentence, folderSettings, shortDate, type Folder } from './mailbox';
	import { sourceErrorKey } from './sources';

	type Login = { source?: string; host: string; port: number; username: string; password?: string };
	type Preview = Awaited<ReturnType<typeof dmsSourcesApi.mailPreview>>;

	/** The settings of one folder, with a sentence and the newest mails showing what they would do, before saving. */
	let {
		tenant,
		folder = $bindable(),
		targets,
		keywords,
		login,
		onremove
	}: { tenant: string; folder: Folder; targets: string[]; keywords: boolean; login: Login; onremove: () => void } = $props();

	const select = 'border-input bg-background min-h-11 max-w-full rounded-md border px-2 text-sm';
	const row = 'border-border flex min-h-12 flex-wrap items-center justify-between gap-x-4 gap-y-1 border-b py-2 text-sm';
	const heading = 'mt-3 mb-1 text-sm font-semibold';

	let preview = $state<Preview | null>(null);
	let previewError = $state<string | null>(null);
	let loading = $state(true);

	const request = $derived(JSON.stringify({ ...login, folder: folderSettings(folder) }));

	// what the preview shows follows the settings, without asking the mail server on every keystroke
	$effect(() => {
		const body = JSON.parse(request);
		loading = true;
		let stale = false;
		const timer = setTimeout(async () => {
			try {
				const next = await dmsSourcesApi.mailPreview(tenant, body);
				if (stale) return;
				preview = next;
				previewError = next.ok ? null : tx(sourceErrorKey(next.error ?? ''), { code: next.error ?? '' });
			} catch (e) {
				if (stale) return;
				preview = null;
				previewError = errorMessage(e);
			}
			loading = false;
		}, 600);
		return () => {
			stale = true;
			clearTimeout(timer);
		};
	});

	type Mail = NonNullable<Preview['mails']>[number];
	function outcome(mail: Mail): { text: string; taken: boolean } {
		if (mail.filtered) return { text: tx('dms.mailbox.preview.filtered'), taken: false };
		const parts: string[] = [];
		if (mail.mail_pdf) parts.push(tx('dms.mailbox.preview.mailPdf'));
		if (mail.business_check) parts.push(tx('dms.mailbox.preview.mailPdfIfBusiness'));
		if (mail.pdfs) parts.push(tx(mail.pdfs === 1 ? 'dms.mailbox.preview.onePdf' : 'dms.mailbox.preview.pdfs', { count: mail.pdfs }));
		if (mail.images) parts.push(tx(mail.images === 1 ? 'dms.mailbox.preview.oneImage' : 'dms.mailbox.preview.images', { count: mail.images }));
		return parts.length ? { text: parts.join(' + '), taken: true } : { text: tx('dms.mailbox.preview.nothing'), taken: false };
	}
</script>

<div class="grid gap-x-8 pt-2 pb-3 lg:grid-cols-2">
	<div>
		<h3 class={heading}>{tx('dms.mailbox.what')}</h3>
		<div class={row}><span class="min-w-0 flex-1">{tx('dms.mailbox.pdf')}</span><Switch bind:checked={folder.pdf} label={tx('dms.mailbox.pdf')} testid="folder-pdf" /></div>
		<div class={row}>
			<span class="min-w-0 flex-1">{tx('dms.mailbox.images')}<span class="text-muted-foreground block text-xs">{tx('dms.mailbox.imagesHint')}</span></span>
			<Switch bind:checked={folder.images} label={tx('dms.mailbox.images')} testid="folder-images" />
		</div>
		<label class={row}>
			<span>{tx('dms.mailbox.mailPdf')}<span class="text-muted-foreground block text-xs">{tx('dms.mailbox.mailPdfHint')}</span></span>
			<select class={select} bind:value={folder.mail_pdf} data-testid="folder-mail-pdf">
				<option value="never">{tx('dms.mailbox.never')}</option>
				<option value="always">{tx('dms.mailbox.always')}</option>
				<option value="rule">{tx('dms.mailbox.byCondition')}</option>
			</select>
		</label>
		{#if folder.mail_pdf === 'rule'}
			<div class="py-2">
				<MailConditions {keywords} bind:rule={folder.rule} types={['flag', 'sender', 'subject', 'business']} testid="folder-rule" alwaysMatch onempty={() => (folder.mail_pdf = 'never')} />
			</div>
		{/if}
		{#if folder.mail_pdf !== 'never'}
			<div class={row}>
				<span class="min-w-0 flex-1">{tx('dms.mailbox.original')}<span class="text-muted-foreground block text-xs">{tx('dms.mailbox.originalHint')}</span></span>
				<Switch bind:checked={folder.original} label={tx('dms.mailbox.original')} testid="folder-original" />
			</div>
		{/if}

		<h3 class={heading}>{tx('dms.mailbox.which')}</h3>
		<div class={row}>
			<span class="min-w-0 flex-1">{tx('dms.mailbox.older')}<span class="text-muted-foreground block text-xs">{tx('dms.mailbox.olderHint')}</span></span>
			<Switch bind:checked={folder.older} label={tx('dms.mailbox.older')} testid="folder-older" />
		</div>
		{#if !folder.older}
			<label class={row}><span>{tx('dms.mailbox.since')}</span><Input type="date" class="min-h-11 w-auto" bind:value={folder.since} data-testid="folder-since" /></label>
		{/if}
		<div class={row}>
			<span class="min-w-0 flex-1">{tx('dms.mailbox.only')}<span class="text-muted-foreground block text-xs">{tx('dms.mailbox.onlyHint')}</span></span>
			<Switch bind:checked={folder.only} label={tx('dms.mailbox.only')} testid="folder-only" />
		</div>
		{#if folder.only}
			<div class="py-2"><MailConditions {keywords} bind:rule={folder.filter} types={['sender', 'subject', 'flag']} testid="folder-filter" onempty={() => (folder.only = false)} /></div>
		{/if}
	</div>

	<div class="min-w-0">
		<h3 class={heading}>{tx('dms.mailbox.after')}</h3>
		<label class={row}>
			<span>{tx('dms.mailbox.afterLabel')}</span>
			<select class={select} bind:value={folder.after} data-testid="folder-after">
				<option value="keep">{tx('dms.mailbox.afterKeep')}</option>
				<option value="read">{tx('dms.mailbox.afterRead')}</option>
				<option value="flag">{tx('dms.mailbox.afterFlag')}</option>
				<option value="move">{tx('dms.mailbox.afterMove')}</option>
			</select>
		</label>
		{#if folder.after === 'flag' && keywords}
			<label class={row}>
				<span>{tx('dms.mailbox.flagColor')}</span>
				<select class={select} bind:value={folder.flag_color} data-testid="folder-color">
					<option value="">{tx('dms.mailbox.noColor')}</option>
					{#each colors as color (color)}<option value={color}>{tx(colorKeys[color])}</option>{/each}
				</select>
			</label>
		{/if}
		{#if folder.after === 'move'}
			<label class={row}>
				<span>{tx('dms.mailbox.moveTo')}</span>
				<select class={select} bind:value={folder.move_to} data-testid="folder-move-to">
					<option value="">{tx('dms.mailbox.chooseFolder')}</option>
					<!-- the saved folder stays visible while the list is not loaded -->
					{#each folder.move_to && !targets.includes(folder.move_to) ? [folder.move_to, ...targets] : targets as target (target)}<option value={target}>{folderLabel(target)}</option>{/each}
				</select>
			</label>
		{/if}

		<p class="bg-muted mt-3 rounded-md p-3 text-sm break-words" role="status" data-testid="folder-sentence">{folderSentence(folder, i18n.locale)}</p>

		<h3 class={heading}>{tx('dms.mailbox.preview.title')}</h3>
		{#if previewError}
			<p class="text-destructive text-sm" role="alert" data-testid="folder-preview-error">{previewError}</p>
		{:else if !preview}
			<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
		{:else if !preview.mails?.length}
			<p class="text-muted-foreground text-sm" data-testid="folder-preview-empty">{folder.older ? tx('dms.mailbox.preview.empty') : tx('dms.mailbox.preview.emptySince', { date: shortDate(folder.since, i18n.locale) })}</p>
		{:else}
			<ul class="divide-border divide-y" aria-busy={loading} class:opacity-60={loading} data-testid="folder-preview">
				{#each preview.mails as mail, i (i)}
					{@const result = outcome(mail)}
					<li class="grid grid-cols-[1fr_auto] gap-x-3 py-2 text-sm" data-testid="folder-preview-mail">
						<span class="font-medium break-words">{mail.subject || tx('dms.mailbox.noSubject')}</span>
						<span class="text-right {result.taken ? '' : 'text-muted-foreground'}" data-testid="folder-preview-result">{result.text}</span>
						<span class="text-muted-foreground col-span-2 text-xs break-words">{[mail.sender, mail.date ? formatDateTime(mail.date, i18n.locale) : '', mail.flagged ? tx('dms.mailbox.flagged') : ''].filter(Boolean).join(', ')}</span>
					</li>
				{/each}
			</ul>
		{/if}
		<Button type="button" variant="link" class="text-destructive mt-2 h-auto min-h-11 px-0" onclick={onremove} data-testid="folder-remove">{tx('dms.mailbox.removeFolder')}</Button>
	</div>
</div>
