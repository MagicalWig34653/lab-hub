<script lang="ts">
	import { onDestroy } from 'svelte';
	import { invoiceApi, type InvoicePdfState } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';

	/** PDF of a final document from the server renderer (WP-R6): wait for the render job, then view or download. */
	let { tenant, id }: { tenant: string; id: string } = $props();

	const POLL_MS = 2000;
	const MAX_POLLS = 60;
	let status = $state<InvoicePdfState | 'checking' | 'slow'>('checking');
	let error = $state<string | null>(null);
	let busy = $state(false);
	let polls = 0;
	let timer: ReturnType<typeof setTimeout> | undefined;
	let gone = false;

	async function check() {
		clearTimeout(timer);
		try {
			const next = await invoiceApi.pdfState(tenant, id);
			if (gone) return;
			error = null;
			if (next !== 'pending') status = next;
			else if (++polls >= MAX_POLLS) status = 'slow';
			else {
				status = 'pending';
				timer = setTimeout(check, POLL_MS);
			}
		} catch (e) {
			error = errorMessage(e);
		}
	}

	function again() {
		polls = 0;
		status = 'checking';
		error = null;
		void check();
	}

	async function create() {
		busy = true;
		try {
			await invoiceApi.render(tenant, id);
			again();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	void check();
	onDestroy(() => {
		gone = true;
		clearTimeout(timer);
	});
</script>

<section class="panel mt-6 space-y-3" aria-labelledby="invoice-pdf-title" data-testid="invoice-pdf">
	<h2 id="invoice-pdf-title" class="panel-title">{tx('invoice.pdf.title')}</h2>
	{#if error}
		<p role="alert" class="text-destructive text-sm">{error}</p>
		<Button type="button" variant="outline" onclick={again}>{tx('invoice.pdf.retry')}</Button>
	{:else if status === 'ready'}
		<p class="text-muted-foreground text-sm">{tx('invoice.pdf.ready')}</p>
		<div class="flex flex-wrap gap-2">
			<Button href={invoiceApi.pdfUrl(tenant, id, 'inline')} target="_blank" rel="noopener" data-testid="invoice-pdf-view">{tx('invoice.pdf.view')}</Button>
			<Button href={invoiceApi.pdfUrl(tenant, id, 'attachment')} download="" variant="outline" data-testid="invoice-pdf-download">{tx('invoice.pdf.download')}</Button>
		</div>
	{:else}
		<p class="text-muted-foreground text-sm" role="status" data-testid="invoice-pdf-status">{tx(`invoice.pdf.${status}`)}</p>
		{#if status === 'slow'}
			<Button type="button" variant="outline" onclick={again}>{tx('invoice.pdf.retry')}</Button>
		{:else if status === 'failed' || status === 'not_started'}
			{#if workspace.can('invoice.document.finalize')}
				<Button working={busy} failed={!!error} type="button" variant="outline" disabled={busy} onclick={create} data-testid="invoice-pdf-create">{tx('invoice.pdf.create')}</Button>
			{:else}
				<p class="text-sm" data-testid="invoice-pdf-who">{tx('invoice.pdf.who')}</p>
				<Button type="button" variant="outline" onclick={again}>{tx('invoice.pdf.retry')}</Button>
			{/if}
		{/if}
	{/if}
</section>
