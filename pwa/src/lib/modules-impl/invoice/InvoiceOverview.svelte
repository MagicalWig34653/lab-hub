<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { ApiError, invoiceApi, type InvoiceDocument, type InvoiceDocumentType, type OpenItemFilter } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { page } from '$app/state';
	import { formatDate, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { ENTRY_KINDS, orderStateKey, stateBadge, typeForKind } from './documents';

	/** `filter` (card 3388EE4C): only unpaid invoices, as linked from the start page. */
	let { tenant, filter = null }: { tenant: string; filter?: OpenItemFilter | null } = $props();

	let items = $state<InvoiceDocument[]>([]);
	let hasMore = $state(false);
	let loading = $state(true);
	let error = $state<{ message: string; canRetry: boolean } | null>(null);

	async function load() {
		loading = true;
		error = null;
		try {
			const result = await (filter ? invoiceApi.openItems(tenant, filter) : invoiceApi.list(tenant));
			items = result.items;
			hasMore = result.has_more === true;
		} catch (e) {
			const forbidden = e instanceof ApiError && e.status === 403;
			const reference = e instanceof ApiError && e.status >= 500 && e.requestId ? ` ${tx('error.reference', { id: e.requestId })}` : '';
			error = { message: forbidden ? errorMessage(e) : `${tx('invoice.list.loadError')}${reference}`, canRetry: !forbidden };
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
				<Button href={`/invoice/new?kind=${kind}`} variant={kind === 'invoice' && !needsSetup ? 'default' : 'outline'} data-testid={`invoice-new-${kind}`}>
					{tx(`invoice.new.${kind}`)}
				</Button>
			{/each}
		{/if}
	{/snippet}
</PageHeader>

{#if (page.state as { draftDeleted?: boolean }).draftDeleted}
	<p role="status" class="mb-3 text-sm font-medium" data-testid="invoice-draft-deleted">{tx('invoice.delete.done')}</p>
{/if}

{#if needsSetup && !error}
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
	<div role="status" data-testid="invoice-loading">
		<span class="sr-only">{tx('common.loading')}</span>
		<div class="divide-y rounded-lg border" aria-hidden="true">
			{#each [1, 2, 3] as row (row)}
				<div class="flex items-center justify-between gap-4 px-3 py-4 motion-safe:animate-pulse">
					<div class="bg-muted h-4 w-2/5 rounded"></div>
					<div class="bg-muted h-4 w-1/5 rounded"></div>
				</div>
			{/each}
		</div>
	</div>
{:else if error}
	<ErrorBanner message={error.message} />
	{#if error.canRetry}
		<Button type="button" variant="outline" onclick={load}>{tx('common.retry')}</Button>
	{/if}
{:else if items.length === 0}
	<p class="text-muted-foreground" data-testid="invoice-empty">{tx(filter ? `invoice.open.${filter}.empty` : needsSetup || !canCreate ? 'invoice.list.emptySetup' : 'invoice.list.empty')}</p>
{:else}
	{#if hasMore}
		<p class="mb-2 text-sm font-medium" role="status" data-testid="invoice-list-limit">
			{tx(filter ? 'invoice.open.listLimit' : 'invoice.list.limit', { count: items.length })}
		</p>
	{:else}
		<p class="text-muted-foreground mb-2 text-sm" data-testid="invoice-count">{tx(items.length === 1 ? 'invoice.list.countOne' : 'invoice.list.count', { count: items.length })}</p>
	{/if}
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
					{@const stateKey = doc.payment_state ? `invoice.pay.status.${doc.payment_state}` : orderStateKey(doc) ?? `invoice.status.${doc.status}`}
					<tr class="border-t" data-testid="invoice-row" data-kind={doc.kind}>
						<td class="px-3 py-2 font-medium">{tx(`invoice.kind.${doc.kind}`)}</td>
						<td data-label={tx('invoice.col.number')} class="px-3 py-2">
							<a class="text-ui-accent-ink underline-offset-2 hover:underline" href={`/invoice/${doc.id}`} data-touch data-testid="invoice-open">
								{doc.number ?? tx('invoice.number.none')}
							</a>
						</td>
						<td data-label={tx('invoice.detail.customer')} class="min-w-32 px-3 py-2 break-words">{doc.contact_name ?? '–'}</td>
						<td data-label={tx('invoice.col.date')} class="px-3 py-2">{formatDate(doc.issue_date, i18n.locale)}</td>
						{#if filter}<td data-label={tx('invoice.col.due')} class="px-3 py-2">{doc.due_date ? formatDate(doc.due_date, i18n.locale) : '–'}</td>{/if}
						<td data-label={tx('invoice.col.total')} class="px-3 py-2 text-right tabular-nums">{formatMoney(doc.gross_total, doc.currency, i18n.locale)}</td>
						<td data-label={tx('invoice.col.state')} class="px-3 py-2">
							<span class="rounded-md px-1.5 py-0.5 text-xs font-medium {stateBadge(doc.payment_state)}" data-testid="invoice-state">
								{tx(stateKey)}
							</span>
						</td>
					</tr>
				{/each}
			</tbody>
		</table>
	</div>
{/if}
