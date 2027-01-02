<script lang="ts">
	import { onDestroy, untrack } from 'svelte';
	import { dmsApi, type DmsDocument } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';

	/** The picture of one document, used by the document page and beside the list (card 62A39513). */
	let { tenant, doc, class: cls = 'min-h-64', height = 'h-[32rem]' }: { tenant: string; doc: DmsDocument; class?: string; height?: string } = $props();

	let previewUrl = $state<string | null>(null);
	let previewKind = $state<'image' | 'pdf' | 'html' | 'none'>('none');
	let previewError = $state<string | null>(null);
	let previewLoading = $state(false);
	let run = 0;
	// A new set of files (processing finished) or another document loads again; an edit of the fields does not.
	const filesKey = $derived(`${doc.id}:${(doc.files ?? []).map((f) => f.id ?? f.role).join(',')}`);

	function release() {
		if (previewUrl && previewKind !== 'html') URL.revokeObjectURL(previewUrl);
		previewUrl = null;
		previewKind = 'none';
	}

	/** Preview source: the archive version, else the original (only with the download right), else a thumbnail. */
	function previewRole(d: DmsDocument): 'archive' | 'original' | 'thumbnail' | null {
		const roles = new Set((d.files ?? []).map((f) => f.role));
		if (roles.has('archive')) return 'archive';
		if (roles.has('original') && workspace.can('dms.document.download_original')) return 'original';
		if (roles.has('thumbnail')) return 'thumbnail';
		return null;
	}

	async function load(d: DmsDocument) {
		const mine = ++run;
		release();
		previewError = null;
		// A mail is kept as .eml (no preview); its protected HTML part is shown in a sandboxed frame straight from the file route,
		// whose answer carries CSP `default-src 'none'; sandbox` and nosniff. Never inserted as markup into this page.
		const isMail = (d.files ?? []).some((f) => f.role === 'original' && f.mime === 'message/rfc822');
		if (isMail && (d.files ?? []).some((f) => f.role === 'derivative' && f.mime.startsWith('text/html'))) {
			previewKind = 'html';
			previewUrl = dmsApi.fileUrl(tenant, d.id, 'derivative', 'inline');
			return;
		}
		const role = previewRole(d);
		if (!role) return;
		previewLoading = true;
		try {
			const blob = await dmsApi.fileBlob(tenant, d.id, role);
			if (mine !== run) return;
			if (blob.type === 'application/pdf') previewKind = 'pdf';
			else if (['image/png', 'image/jpeg', 'image/webp', 'image/gif'].includes(blob.type)) previewKind = 'image';
			else return;
			previewUrl = URL.createObjectURL(blob);
		} catch (e) {
			if (mine === run) previewError = errorMessage(e);
		} finally {
			if (mine === run) previewLoading = false;
		}
	}
	$effect(() => {
		void filesKey;
		untrack(() => void load(doc));
	});
	onDestroy(() => {
		run++;
		release();
	});
</script>

<div class="bg-muted/40 flex items-center justify-center rounded-md border {cls}" data-testid="dms-preview">
	{#if previewUrl && previewKind === 'image'}
		<img src={previewUrl} alt={doc.title} class="max-h-[32rem] max-w-full" data-testid="dms-preview-image" />
	{:else if previewUrl && previewKind === 'pdf'}
		<iframe src={previewUrl} title={tx('dms.preview.frame', { title: doc.title })} class="w-full {height}" data-testid="dms-preview-pdf"></iframe>
	{:else if previewUrl && previewKind === 'html'}
		<iframe src={previewUrl} sandbox="" referrerpolicy="no-referrer" title={tx('dms.preview.mailFrame', { title: doc.title })} class="bg-background w-full {height}" data-testid="dms-preview-mail"></iframe>
	{:else if previewError}
		<div class="flex flex-col items-center gap-3 p-4 text-center">
			<p role="alert" class="text-destructive text-sm">{previewError}</p>
			<Button type="button" size="sm" variant="outline" onclick={() => load(doc)}>{tx('common.retry')}</Button>
		</div>
	{:else if previewLoading}
		<p role="status" class="text-muted-foreground p-4 text-sm" data-testid="dms-preview-loading">{tx('dms.preview.loading')}</p>
	{:else}
		<p class="text-muted-foreground p-4 text-sm" data-testid="dms-preview-none">{tx('dms.preview.none')}</p>
	{/if}
</div>
