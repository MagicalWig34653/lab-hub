<script lang="ts">
	import { untrack } from 'svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import ListMore from '#lib/components/app/table/ListMore.svelte';
	import ListToolbar from '#lib/components/app/table/ListToolbar.svelte';
	import SortHeader from '#lib/components/app/table/SortHeader.svelte';
	import { ApiError, invoiceApi, type InvoiceDocument, type InvoiceDocumentType, type OpenItemFilter } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { page } from '$app/state';
	import { formatDate, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { changeAddress } from '#lib/table/address';
	import { apiQuery, clearAll, sortChanges, sortOf, withSelected, type Category, type Option, type SortChoice } from '#lib/table/list-state';
	import { PagedList } from '#lib/table/paged-list.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { ENTRY_KINDS, orderStateKey, stateBadge, typeForKind } from './documents';

	/** `filter` (card 3388EE4C): only unpaid invoices, as linked from the start page. */
	let { tenant, filter = null }: { tenant: string; filter?: OpenItemFilter | null } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	// ---- the list: search, filters and order come from the address (card 841EB776) ----
	const STATE_LABELS: Record<string, string> = {
		overdue: 'invoice.pay.status.overdue',
		open: 'invoice.pay.status.open',
		draft: 'invoice.status.draft',
		final: 'invoice.status.final',
		paid: 'invoice.pay.status.settled',
		cancelled: 'invoice.status.cancelled'
	};
	const list = new PagedList<InvoiceDocument>((query) => invoiceApi.table(tenantId, query));
	const params = $derived(page.url.searchParams);
	const sort = $derived(sortOf(params, filter ? { key: 'due', desc: false } : { key: 'date', desc: true }));

	const contactNames = new Map<string, string>();
	const categories = $derived.by((): Category[] => {
		const facet = (name: string): Option[] => list.facets[name] ?? [];
		const options = (key: string, facetName: string, label: string, text: (o: { value: string; label?: string }) => string): Category => ({
			type: 'options',
			key,
			label,
			options: withSelected(
				facet(facetName).map((o) => ({ ...o, label: text(o) })),
				params.getAll(key),
				(value) => text({ value })
			)
		});
		for (const o of facet('contact')) contactNames.set(o.value, o.label);
		const currencies = facet('currency');
		return [
			options('kind', 'kind', tx('invoice.col.kind'), (o) => tx(`invoice.kind.${o.value}`)),
			options('state', 'state', tx('invoice.col.state'), (o) => tx(STATE_LABELS[o.value] ?? o.value)),
			options('contact_id', 'contact', tx('invoice.detail.customer'), (o) => contactNames.get(o.value) ?? tx('invoice.filter.otherCustomer')),
			{ type: 'dates', key: 'period', label: tx('invoice.filter.period'), from: 'from', to: 'to', years: facet('year') },
			{ type: 'amount', key: 'amount', label: tx('invoice.filter.amount'), min: 'min', max: 'max' },
			// only worth asking where the company writes in more than one currency
			...(currencies.length > 1 || params.has('currency') ? [options('currency', 'currency', tx('invoice.filter.currency'), (o) => o.value)] : [])
		];
	});
	const NAMES = ['q', 'kind', 'state', 'contact_id', 'currency', 'from', 'to', 'min', 'max'];
	const query = $derived.by(() => {
		const q = apiQuery(params, NAMES, sort);
		if (filter) q.set('unpaid', filter);
		return q.toString();
	});
	$effect(() => {
		const next = query;
		untrack(() => void list.load(next));
	});

	const choices = $derived<SortChoice[]>([
		{ key: 'created', label: tx('invoice.sort.created'), desc: true },
		{ key: 'kind', label: tx('invoice.col.kind') },
		{ key: 'number', label: tx('invoice.col.number') },
		{ key: 'customer', label: tx('invoice.detail.customer') },
		{ key: 'date', label: tx('invoice.col.date'), desc: true },
		{ key: 'due', label: tx('invoice.col.due') },
		{ key: 'total', label: tx('invoice.col.total'), desc: true },
		{ key: 'state', label: tx('invoice.col.state') }
	]);
	/** "Zuletzt angelegt" has no column. */
	const columns = $derived(choices.slice(1));

	const searched = $derived(NAMES.some((name) => params.get(name)));
	const reset = () => changeAddress({ ...clearAll(categories), q: null, open: null });
	const count = $derived(tx(list.total === 1 ? 'invoice.list.countOne' : 'invoice.list.count', { count: list.total }));
	const error = $derived.by(() => {
		const e = list.failed;
		if (!e) return null;
		const forbidden = e instanceof ApiError && e.status === 403;
		const reference = e instanceof ApiError && e.status >= 500 && e.requestId ? ` ${tx('error.reference', { id: e.requestId })}` : '';
		return { message: forbidden ? errorMessage(e) : `${tx('invoice.list.loadError')}${reference}`, canRetry: !forbidden };
	});

	// a fresh tenant has no document types: say so before the user runs into the empty form (card 3E3CDA78)
	let types = $state<InvoiceDocumentType[] | null>(null);
	async function loadTypes() {
		if (!workspace.can('invoice.master.read')) return;
		try {
			types = (await invoiceApi.types(tenantId)).items;
		} catch {
			types = null;
		}
	}
	void loadTypes();
	const needsSetup = $derived(!filter && types !== null && ENTRY_KINDS.some((kind) => !typeForKind(types!, kind)));

	const canCreate = $derived(workspace.can('invoice.document.create'));
	/** Nothing there at all, as opposed to nothing that matches. */
	const empty = $derived(list.items?.length === 0 && !searched);
</script>

<PageHeader title={tx(filter ? `invoice.open.${filter}.title` : 'invoice.title')} lead={tx(filter ? `invoice.open.${filter}.lead` : 'invoice.lead')} testid="invoice-title">
	{#snippet actions()}
		{#if !filter}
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

{#if (!empty || filter) && !(error && !error.canRetry)}
	<ListToolbar
		{params}
		{categories}
		sorts={choices}
		{sort}
		onchange={changeAddress}
		total={list.total}
		search={tx('invoice.search')}
		searchHint={tx('invoice.searchHint')}
		resultLabel={count}
		extraChips={filter ? [{ id: 'open', text: tx(`invoice.open.${filter}.title`), clear: { open: null } }] : []}
		tableCards
		testid="invoice"
	/>
{/if}

{#if error}
	<ErrorBanner message={error.message} />
	{#if error.canRetry}
		<Button type="button" variant="outline" class="mb-3" onclick={() => list.load(query)}>{tx('common.retry')}</Button>
	{/if}
{/if}

{#if list.items === null}
	{#if !error}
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
	{/if}
{:else if empty}
	<p class="text-muted-foreground" data-testid="invoice-empty">{tx(filter ? `invoice.open.${filter}.empty` : needsSetup || !canCreate ? 'invoice.list.emptySetup' : 'invoice.list.empty')}</p>
{:else if list.items.length === 0}
	<div class="panel space-y-3" data-testid="invoice-no-hit">
		<p class="text-sm">{tx('table.noHit')}</p>
		<Button type="button" variant="outline" class="min-h-11" onclick={reset} data-testid="invoice-reset">{tx('table.reset')}</Button>
	</div>
{:else}
	<div class="overflow-x-auto rounded-lg border" aria-busy={list.loading}>
		<table class="table-cards w-full text-sm" data-testid="invoice-list">
			<thead class="bg-muted/50 text-left">
				<tr>
					{#each columns as choice (choice.key)}
						<SortHeader {choice} {sort} onsort={(next) => changeAddress(sortChanges(next))} class={choice.key === 'total' ? 'px-3 py-2 text-right' : 'px-3 py-2'} />
					{/each}
				</tr>
			</thead>
			<tbody>
				{#each list.items as doc (doc.id)}
					{@const stateKey = doc.payment_state ? `invoice.pay.status.${doc.payment_state}` : orderStateKey(doc) ?? `invoice.status.${doc.status}`}
					<tr class="border-t" data-testid="invoice-row" data-kind={doc.kind}>
						<td class="px-3 py-2 font-medium">{tx(`invoice.kind.${doc.kind}`)}</td>
						<td data-label={tx('invoice.col.number')} class="px-3 py-2">
							<a class="text-ui-accent-ink underline-offset-2 hover:underline" href={`/invoice/${doc.id}`} data-testid="invoice-open">
								{doc.number ?? tx('invoice.number.none')}
							</a>
						</td>
						<td data-label={tx('invoice.detail.customer')} class="min-w-32 px-3 py-2 break-words">{doc.contact_name ?? '–'}</td>
						<td data-label={tx('invoice.col.date')} class="px-3 py-2">{formatDate(doc.issue_date, i18n.locale)}</td>
						<td data-label={tx('invoice.col.due')} class="px-3 py-2">{doc.due_date ? formatDate(doc.due_date, i18n.locale) : '–'}</td>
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
	<ListMore shown={list.items.length} total={list.total} hasMore={list.next !== null} busy={list.moreBusy} failed={list.moreFailed} onmore={() => list.more()} testid="invoice" />
{/if}
