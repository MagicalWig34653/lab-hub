<script lang="ts">
	import { onDestroy } from 'svelte';
	import { ApiError, invoiceLayoutApi } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { tx } from '#lib/i18n/index.svelte';

	/** A sample invoice in this layout, made by the server when the page opens and after every saved change (the parent keys by version). */
	let { tenant, id, name }: { tenant: string; id: string; name: string } = $props();

	const POLL_MS = 1500;
	const MAX_POLLS = 60;
	type State = 'working' | 'ready' | 'failed' | 'slow' | 'expired' | 'tooMany';
	let status = $state<State>('working');
	let blobUrl = $state<string | null>(null);
	let link = $state('');
	let timer: ReturnType<typeof setTimeout> | undefined;
	let gone = false;
	// a browser that cannot show a PDF inside a page gets the button only
	const inline = navigator.pdfViewerEnabled !== false;

	async function start() {
		clearTimeout(timer);
		status = 'working';
		try {
			const asked = await invoiceLayoutApi.preview(tenant, id);
			await poll(asked.id, new Date(asked.expires_at).getTime(), 0);
		} catch (e) {
			if (!gone) status = e instanceof ApiError && e.status === 429 ? 'tooMany' : 'failed';
		}
	}

	async function poll(previewId: string, expires: number, round: number) {
		try {
			const pdf = await invoiceLayoutApi.previewPdf(tenant, previewId);
			if (gone) return;
			if (pdf) {
				if (blobUrl) URL.revokeObjectURL(blobUrl);
				blobUrl = URL.createObjectURL(pdf);
				link = invoiceLayoutApi.previewUrl(tenant, previewId);
				status = 'ready';
				timer = setTimeout(() => (status = 'expired'), Math.max(0, expires - Date.now()));
			} else if (round >= MAX_POLLS) status = 'slow';
			else timer = setTimeout(() => void poll(previewId, expires, round + 1), POLL_MS);
		} catch {
			if (!gone) status = 'failed';
		}
	}

	void start();
	onDestroy(() => {
		gone = true;
		clearTimeout(timer);
		if (blobUrl) URL.revokeObjectURL(blobUrl);
	});
</script>

<section class="panel space-y-3" aria-labelledby="layout-preview-title" data-testid="layout-preview">
	<div class="flex flex-wrap items-center justify-between gap-3">
		<h2 id="layout-preview-title" class="panel-title">{tx('invoice.layouts.preview')}</h2>
		{#if status === 'ready'}
			<Button href={link} target="_blank" rel="noopener" variant="outline" data-testid="layout-preview-open">{tx('invoice.layouts.preview.open')}</Button>
		{/if}
	</div>
	<p class="text-muted-foreground text-sm">{tx('invoice.layouts.preview.text')}</p>
	{#if status === 'working'}
		<p class="text-sm" role="status" data-testid="layout-preview-working">{tx('invoice.layouts.preview.working')}</p>
		<div class="bg-muted aspect-[210/297] w-full animate-pulse rounded-lg max-md:hidden" aria-hidden="true"></div>
	{:else if status === 'ready'}
		{#if inline && blobUrl}
			<iframe src={`${blobUrl}#toolbar=0&navpanes=0&view=FitH`} title={tx('invoice.layouts.preview.frame', { name })} class="aspect-[210/297] w-full rounded-lg border bg-white max-md:hidden" data-testid="layout-preview-frame"></iframe>
		{/if}
	{:else}
		<p role="alert" class="text-sm font-medium" data-testid={`layout-preview-${status}`}>{tx(`invoice.layouts.preview.${status}`)}</p>
		<Button type="button" variant="outline" onclick={start} data-testid="layout-preview-again">{tx('invoice.layouts.preview.again')}</Button>
	{/if}
</section>
