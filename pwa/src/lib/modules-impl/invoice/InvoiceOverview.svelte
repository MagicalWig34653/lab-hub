<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { invoiceApi, type InvoiceDocument, type InvoiceDocumentType, type OpenItemFilter } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { formatDate, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { ENTRY_KINDS, orderStateKey, typeForKind } from './documents';

	/** `filter` (card 3388EE4C): only unpaid invoices, as linked from the start page. */
	let { tenant, filter = null }: { tenant: string; filter?: OpenItemFilter | null } = $props();

	let items = $state<InvoiceDocument[]>([]);
	let loading = $state(true);
	let error = $state<string | null>(null);

	async function load() {
		try {
			items = (await (filter ? invoiceApi.openItems(tenant, filter) : invoiceApi.list(tenant))).items;
			error = null;
		} catch (e) {
			error = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	void load();

	// a fresh tenant has no document types: say so before the user runs into the empty form (card 3E3CDA78)
	let types = $state<InvoiceDocumentType[] | null>(null);
	async function loadTypes() {
		if (!workspace.can('invoice.master.read')) return;
		try {
			types = (await invoiceApi.types(tenant)).items;
		} catch {
			types = null;
		}
	}
	void loadTypes();
	const needsSetup = $derived(!filter && types !== null && ENTRY_KINDS.some((kind) => !typeForKind(types!, kind)));

	const canCreate = $derived(workspace.can('invoice.document.create'));
</script>

<PageHeader title={tx(filter ? `invoice.open.${filter}.title` : 'invoice.title')} lead={tx(filter ? `invoice.open.${filter}.lead` : 'invoice.lead')} testid="invoice-title">
	{#snippet actions()}
		{#if filter}
			<Button href="/invoice" variant="outline" data-testid="invoice-filter-clear">{tx('invoice.open.clear')}</Button>
		{:else}
			<Button href="/invoice/foreign-orders" variant="outline" data-testid="invoice-fo-link">{tx('invoice.fo.link')}</Button>
		{/if}
		{#if canCreate && !filter}
			{#each ENTRY_KINDS as kind (kind)}
				<Button href={`/invoice/new?kind=${kind}`} variant={kind === 'order_confirmation' && !needsSetup ? 'default' : 'outline'} data-testid={`invoice-new-${kind}`}>
					{tx(`invoice.new.${kind}`)}
				</Button>
			{/each}
		{/if}
	{/snippet}
</PageHeader>

<ErrorBanner message={error} />

{#if needsSetup}
	<div class="panel mb-5 flex flex-wrap items-center justify-between gap-3" data-testid="invoice-setup-callout">
		{#if workspace.can('invoice.master.manage')}
			<p class="max-w-2xl text-sm">{tx('invoice.setup.callout')}</p>
			<Button href="/invoice/masters" data-testid="invoice-setup-callout-link">{tx('invoice.setup.link')}</Button>
		{:else}
			<p class="max-w-2xl text-sm">{tx('invoice.setup.calloutReadonly')}</p>
		{/if}
	</div>
{/if}

{#if loading}
	<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
{:else if items.length === 0 && !error}
	<p class="text-muted-foreground" data-testid="invoice-empty">{tx(filter ? `invoice.open.${filter}.empty` : needsSetup ? 'invoice.list.emptySetup' : 'invoice.list.empty')}</p>
{:else}
	<p class="text-muted-foreground mb-2 text-sm" data-testid="invoice-count">{tx(items.length === 1 ? 'invoice.list.countOne' : 'invoice.list.count', { count: items.length })}</p>
	<div class="overflow-x-auto rounded-lg border">
		<table class="table-cards w-full text-sm" data-testid="invoice-list">
			<thead class="bg-muted/50 text-left">
				<tr>
					<th scope="col" class="px-3 py-2 font-medium">{tx('invoice.col.kind')}</th>
					<th scope="col" class="px-3 py-2 font-medium">{tx('invoice.col.number')}</th>
					<th scope="col" class="px-3 py-2 font-medium">{tx('invoice.detail.customer')}</th>
					<th scope="col" class="px-3 py-2 font-medium">{tx('invoice.col.date')}</th>
					{#if filter}<th scope="col" class="px-3 py-2 font-medium">{tx('invoice.col.due')}</th>{/if}
					<th scope="col" class="px-3 py-2 text-right font-medium">{tx('invoice.col.total')}</th>
					<th scope="col" class="px-3 py-2 font-medium">{tx('invoice.col.state')}</th>
				</tr>
			</thead>
			<tbody>
				{#each items as doc (doc.id)}
					{@const stateKey = orderStateKey(doc)}
					<tr class="border-t" data-testid="invoice-row" data-kind={doc.kind}>
						<td class="px-3 py-2 font-medium">{tx(`invoice.kind.${doc.kind}`)}</td>
						<td data-label={tx('invoice.col.number')} class="px-3 py-2">
							<a class="text-ui-accent-ink underline-offset-2 hover:underline" href={`/invoice/${doc.id}`} data-testid="invoice-open">
								{doc.number ?? tx('invoice.number.none')}
							</a>
						</td>
						<td data-label={tx('invoice.detail.customer')} class="min-w-32 px-3 py-2 break-words">{doc.contact_name ?? '–'}</td>
						<td data-label={tx('invoice.col.date')} class="px-3 py-2">{formatDate(doc.issue_date, i18n.locale)}</td>
						{#if filter}<td data-label={tx('invoice.col.due')} class="px-3 py-2">{doc.due_date ? formatDate(doc.due_date, i18n.locale) : '–'}</td>{/if}
						<td data-label={tx('invoice.col.total')} class="px-3 py-2 text-right tabular-nums">{formatMoney(doc.gross_total, doc.currency, i18n.locale)}</td>
						<td data-label={tx('invoice.col.state')} class="px-3 py-2">
							<span class="bg-secondary text-secondary-foreground rounded-md px-1.5 py-0.5 text-xs font-medium" data-testid="invoice-state">
								{stateKey ? tx(stateKey) : tx(`invoice.status.${doc.status}`)}
							</span>
						</td>
					</tr>
				{/each}
			</tbody>
		</table>
	</div>
{/if}
