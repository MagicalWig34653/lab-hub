<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { invoiceApi, type InvoiceDocument } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import DocumentForm from './DocumentForm.svelte';
	import DocumentSkeleton from './DocumentSkeleton.svelte';
	import type { Carry } from './documents';

	/** Loads a draft and opens it in the document form; a finalized document cannot be edited. */
	let { tenant, id }: { tenant: string; id: string } = $props();

	let doc = $state<InvoiceDocument | null>(null);
	let error = $state<string | null>(null);

	let carry = $state.raw<Carry | undefined>(undefined);

	async function load() {
		doc = null;
		error = null;
		try {
			doc = await invoiceApi.get(tenant, id);
		} catch (e) {
			error = errorMessage(e);
		}
	}
	void load();
</script>

{#if error}
	<PageHeader title={tx('invoice.form.loadTitle')} />
	<div class="panel max-w-2xl space-y-3" data-testid="invoice-load-error">
		<p role="alert" class="text-destructive text-sm">{tx('invoice.form.loadFailed')} {error}</p>
		<div class="flex flex-wrap gap-2">
			<Button type="button" onclick={load} data-testid="invoice-load-retry">{tx('common.retry')}</Button>
			<Button href={`/invoice/${id}`} variant="outline">{tx('invoice.form.toDocument')}</Button>
			<Button href="/invoice" variant="outline">{tx('invoice.detail.back')}</Button>
		</div>
	</div>
{/if}
{#if doc?.status === 'draft'}
	<DocumentForm
		{tenant}
		draft={doc}
		{carry}
		onreload={(next) => {
			carry = next;
			void load();
		}}
	/>
{:else if doc}
	<div class="panel max-w-2xl space-y-3" data-testid="invoice-not-draft">
		<p>{tx('invoice.form.notDraft')}</p>
		{#if carry}<p>{tx('invoice.conflict.lost')}</p>{/if}
		<Button href={`/invoice/${doc.id}`}>{tx('invoice.form.toDocument')}</Button>
	</div>
{:else if !error}
	<PageHeader title={tx('invoice.form.loadTitle')} testid="invoice-form-title" />
	<DocumentSkeleton shape="form" testid="invoice-form-loading" />
{/if}
