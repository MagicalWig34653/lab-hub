<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { ApiError, contactApi, invoiceApi, invoiceMasterApi, type InvoiceDocument, type InvoiceDocumentType } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { formatDate, formatDecimal, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { CONVERSIONS, orderStateKey, typeForKind } from './documents';
	import ForeignOrdersBlock from './ForeignOrdersBlock.svelte';
	import PdfBlock from './PdfBlock.svelte';
	import Totals from './Totals.svelte';

	let { tenant, id }: { tenant: string; id: string } = $props();

	let doc = $state<InvoiceDocument | null>(null);
	let types = $state<InvoiceDocumentType[]>([]);
	let contactName = $state('');
	let error = $state<string | null>(null);
	let busy = $state(false);
	// finalize needs the tenant's sender data, which the PWA cannot edit yet (WP-F6m acceptance B2): say so instead of "invalid input".
	// Who may read the settings sees it before the click; for everyone else the first failed finalize says it. Either way the
	// button stays locked, a second click would fail the same way (acceptance round 2, N6).
	let missingSender = $state(false);

	async function checkSender() {
		if (!workspace.can('invoice.master.read')) return;
		try {
			missingSender = !(await invoiceMasterApi.settings(tenant)).configured;
		} catch {
			// unknown: finalize reports it if it is missing
		}
	}

	async function load() {
		try {
			const [d, t] = await Promise.all([invoiceApi.get(tenant, id), invoiceApi.types(tenant)]);
			doc = d;
			types = t.items;
			error = null;
			if (d.status === 'draft') void checkSender();
			if (d.contact_id) {
				const c = await contactApi.list(tenant, { limit: 200 });
				contactName = c.items.find((x) => x.id === d.contact_id)?.display_name ?? '';
			}
		} catch (e) {
			error = errorMessage(e);
		}
	}
	void load();

	const stateKey = $derived(doc ? orderStateKey(doc) : null);
	const targets = $derived(doc && doc.status === 'final' ? (CONVERSIONS[doc.kind] ?? []) : []);

	async function finalize() {
		busy = true;
		error = null;
		missingSender = false;
		try {
			doc = await invoiceApi.finalize(tenant, id);
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'settings')) missingSender = true;
			else error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	async function convert(kind: (typeof targets)[number]) {
		const type = typeForKind(types, kind);
		if (!type) {
			error = tx('invoice.detail.noType', { kind: tx(`invoice.kind.${kind}`) });
			return;
		}
		busy = true;
		error = null;
		try {
			const created = await invoiceApi.convert(tenant, id, type.id);
			await goto(`/invoice/${created.id}`);
		} catch (e) {
			error = errorMessage(e);
			busy = false;
		}
	}
</script>

<ErrorBanner message={error} />
{#if missingSender}
	<p role="alert" class="mb-4 rounded-lg border border-amber-600/40 bg-amber-50 px-3 py-2 text-sm text-amber-900 dark:bg-amber-950/40 dark:text-amber-200" data-testid="invoice-missing-sender">
		{tx('invoice.detail.missingSender')}
	</p>
{/if}

{#if doc}
	<PageHeader title={`${tx(`invoice.kind.${doc.kind}`)} ${doc.number ?? ''}`.trim()} testid="invoice-detail-title">
		{#snippet actions()}
			<Button href="/invoice" variant="outline">{tx('invoice.detail.back')}</Button>
		{/snippet}
	</PageHeader>

	<div class="mb-4 flex flex-wrap items-center gap-2 text-sm" data-testid="invoice-detail-meta">
		<span class="bg-secondary text-secondary-foreground rounded-md px-1.5 py-0.5 text-xs font-medium" data-testid="invoice-detail-status">
			{stateKey ? tx(stateKey) : tx(`invoice.status.${doc.status}`)}
		</span>
		{#if doc.order_origin}<span class="text-muted-foreground" data-testid="invoice-origin">{tx(`invoice.order.origin.${doc.order_origin}`)}</span>{/if}
		<span class="text-muted-foreground">{tx('invoice.col.date')}: {formatDate(doc.issue_date, i18n.locale)}</span>
		{#if doc.delivery_date}<span class="text-muted-foreground">{tx('invoice.detail.deliveryDate')}: {formatDate(doc.delivery_date, i18n.locale)}</span>{/if}
		{#if contactName}<span class="text-muted-foreground">{tx('invoice.detail.customer')}: {contactName}</span>{/if}
	</div>

	{#if doc.status === 'draft' && (page.state as { invoiceSaved?: boolean }).invoiceSaved}
		<p role="status" class="mb-3 text-sm font-medium" data-testid="invoice-saved">{tx('invoice.detail.saved')}</p>
	{/if}
	<div class="overflow-x-auto rounded-lg border">
		<table class="w-full text-xs sm:text-sm" data-testid="invoice-detail-lines">
			<caption class="sr-only">{tx('invoice.detail.lines')}</caption>
			<thead class="bg-muted/50 text-left">
				<tr>
					<th scope="col" class="px-2 py-2 font-medium sm:px-3">{tx('invoice.form.line.description')}</th>
					<th scope="col" class="px-2 py-2 text-right font-medium whitespace-nowrap sm:px-3">{tx('invoice.form.line.quantity')}</th>
					<th scope="col" class="px-2 py-2 text-right font-medium whitespace-nowrap sm:px-3">{tx('invoice.form.line.unitPrice')}</th>
					<th scope="col" class="px-2 py-2 text-right font-medium whitespace-nowrap sm:px-3">{tx('invoice.form.line.taxRate')}</th>
				</tr>
			</thead>
			<tbody>
				{#each doc.lines ?? [] as line (line.id)}
					<tr class="border-t">
						<td class="px-2 py-2 sm:px-3">{line.description}</td>
						<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatDecimal(line.quantity, i18n.locale)}</td>
						<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatMoney(line.unit_price, doc.currency, i18n.locale)}</td>
						<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatDecimal(line.tax_rate, i18n.locale)}</td>
					</tr>
				{/each}
			</tbody>
		</table>
	</div>
	<div class="mt-3">
		<Totals totals={doc} currency={doc.currency} testid="invoice-detail-totals" />
	</div>

	<div class="mt-6 flex flex-wrap items-center gap-2">
		{#if doc.status === 'draft' && workspace.can('invoice.document.update')}
			<Button href={`/invoice/${doc.id}/edit`} variant="outline" data-testid="invoice-edit">{tx('invoice.detail.edit')}</Button>
		{/if}
		{#if doc.status === 'draft' && workspace.can('invoice.document.finalize')}
			<Button type="button" disabled={busy || missingSender} onclick={finalize} data-testid="invoice-finalize">{tx('invoice.detail.finalize')}</Button>
			<span class="text-muted-foreground text-sm">{tx('invoice.detail.finalizeHint')}</span>
		{/if}
		{#if targets.length > 0 && workspace.can('invoice.document.create')}
			<span class="text-sm font-medium">{tx('invoice.detail.convert')}:</span>
			{#each targets as target (target)}
				<Button type="button" variant="outline" disabled={busy} onclick={() => void convert(target)} data-testid={`invoice-convert-${target}`}>
					{tx(`invoice.detail.convertTo.${target}`)}
				</Button>
			{/each}
		{/if}
	</div>
	{#if doc.status === 'final'}
		<PdfBlock {tenant} id={doc.id} />
	{/if}
	{#if doc.kind === 'order_confirmation' && doc.status === 'final'}
		<ForeignOrdersBlock {tenant} documentId={doc.id} />
	{/if}
{:else if !error}
	<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
{/if}
