<script lang="ts">
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { invoiceApi, type InvoiceDocument } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import DocumentForm from './DocumentForm.svelte';

	/** Loads a draft and opens it in the document form; a finalized document cannot be edited. */
	let { tenant, id }: { tenant: string; id: string } = $props();

	let doc = $state<InvoiceDocument | null>(null);
	let error = $state<string | null>(null);

	async function load() {
		try {
			doc = await invoiceApi.get(tenant, id);
		} catch (e) {
			error = errorMessage(e);
		}
	}
	void load();
</script>

<ErrorBanner message={error} />
{#if doc?.status === 'draft'}
	<DocumentForm {tenant} draft={doc} />
{:else if doc}
	<div class="panel max-w-2xl space-y-3" data-testid="invoice-not-draft">
		<p>{tx('invoice.form.notDraft')}</p>
		<Button href={`/invoice/${doc.id}`}>{tx('invoice.form.toDocument')}</Button>
	</div>
{:else if !error}
	<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
{/if}
