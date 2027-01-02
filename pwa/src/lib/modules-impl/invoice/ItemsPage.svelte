<script lang="ts">
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import { untrack } from 'svelte';
	import { page } from '$app/state';
	import { invoiceItemApi, invoiceMasterApi, type InvoiceItem } from '#lib/api/client';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import ListMore from '#lib/components/app/table/ListMore.svelte';
	import ListToolbar from '#lib/components/app/table/ListToolbar.svelte';
	import SortHeader from '#lib/components/app/table/SortHeader.svelte';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import { changeAddress } from '#lib/table/address';
	import { apiQuery, clearAll, sortChanges, sortOf, withSelected, type Category, type SortChoice } from '#lib/table/list-state';
	import { PagedList } from '#lib/table/paged-list.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { plainDecimal } from './documents';
	import { itemPrice } from './items';

	/** Page "Artikel" (card 3FC0EF22): everything that can be inserted into a document, with search, filters and order on the server. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	const canManage = $derived(workspace.can('invoice.master.manage'));
	const notice = $derived((page.state as { itemNotice?: { deleted?: string } }).itemNotice);

	// ---- the list: search, filters and order come from the address (card 841EB776) ----
	const list = new PagedList<InvoiceItem>((query) => invoiceItemApi.table(tenantId, query));
	const params = $derived(page.url.searchParams);
	const sort = $derived(sortOf(params, { key: 'name', desc: false }));
	const NAMES = ['q', 'unit', 'tax_rate', 'active'];
	const query = $derived(apiQuery(params, NAMES, sort).toString());
	$effect(() => {
		const next = query;
		untrack(() => void list.load(next));
	});
	let currency = $state('EUR');
	// prices carry the currency of the company; without the answer the list still shows
	void invoiceMasterApi.settings(tenantId).then((s) => (currency = s.currency || 'EUR'), () => {});

	const options = (key: string, label: string, text: (value: string) => string, single = false): Category => ({
		type: 'options',
		key,
		label,
		single,
		options: withSelected(list.facets[key] ?? [], params.getAll(key), text).map((o) => ({ ...o, label: text(o.value) }))
	});
	const categories = $derived<Category[]>([
		options('unit', tx('invoice.items.col.unit'), (value) => value),
		options('tax_rate', tx('invoice.items.col.tax'), (value) => `${plainDecimal(value)} %`),
		options('active', tx('invoice.items.filter.offered'), (value) => tx(value === 'true' ? 'invoice.items.filter.active' : 'invoice.items.inactive'), true)
	]);
	const choices = $derived<SortChoice[]>([
		{ key: 'sku', label: tx('invoice.items.col.sku') },
		{ key: 'name', label: tx('invoice.items.col.name') },
		{ key: 'unit', label: tx('invoice.items.col.unit') },
		{ key: 'price', label: tx('invoice.items.col.price') },
		{ key: 'tax', label: tx('invoice.items.col.tax') }
	]);
	const searched = $derived(NAMES.some((name) => params.get(name)));
	const empty = $derived(list.items?.length === 0 && !searched);
	const failed = $derived(!!list.failed && list.items === null);
	const count = $derived(tx(list.total === 1 ? 'invoice.items.countOne' : 'invoice.items.count', { count: list.total }));
	const reset = () => changeAddress({ ...clearAll(categories), q: null });

	const kind = (item: InvoiceItem) => tx(item.price_includes_tax ? 'invoice.items.gross' : 'invoice.items.net');
	const price = (item: InvoiceItem) => `${itemPrice(item.unit_price, currency, i18n.locale)} ${kind(item)}`;
</script>

<PageHeader title={tx('invoice.items.title')} lead={[tx('invoice.items.lead'), canManage ? '' : tx('invoice.items.leadReadonly')].filter(Boolean).join(' ')} testid="items-title">
	{#snippet actions()}
		{#if canManage && !empty && !failed}<Button href="/invoice/items/new" data-testid="item-new">{tx('invoice.items.new')}</Button>{/if}
	{/snippet}
</PageHeader>

{#if notice && !searched}
	<p class="mb-4 text-sm font-medium" role="status" data-testid="items-notice">
		{notice.deleted ? tx('invoice.items.deleted', { name: notice.deleted }) : tx('invoice.saved')}
	</p>
{/if}

{#snippet hidden(item: InvoiceItem)}
	{#if !item.active}<span class="text-muted-foreground block text-sm font-normal">{tx('invoice.items.inactive')}</span>{/if}
{/snippet}
{#snippet open(item: InvoiceItem)}
	<Button href={`/invoice/items/${item.id}`} variant="outline" aria-label={tx(canManage ? 'invoice.items.editLabel' : 'invoice.items.viewLabel', { name: item.name })} data-testid="item-open">
		{tx(canManage ? 'invoice.items.edit' : 'invoice.items.view')}
	</Button>
{/snippet}

{#if failed}
	<LoadError title={tx('invoice.items.loadError')} text={tx('invoice.retryText')} testid="items-error" onretry={() => list.load(query)} />
{:else if empty}
	<section class="panel max-w-2xl space-y-3" data-testid="items-empty" aria-labelledby="items-empty-title">
		<h2 id="items-empty-title" class="panel-title">{tx('invoice.items.empty.title')}</h2>
		<p class="text-muted-foreground text-sm">
			{tx(canManage ? 'invoice.items.empty.text' : 'invoice.items.empty.readonly')}
			{#if canManage}<a class="text-ui-accent-ink underline underline-offset-2" href="/invoice/customers">{tx('invoice.items.empty.customers')}</a>{/if}
		</p>
		{#if canManage}<Button href="/invoice/items/new" data-testid="item-new">{tx('invoice.items.first')}</Button>{/if}
	</section>
{:else}
	<ListToolbar
		{params}
		{categories}
		sorts={choices}
		{sort}
		onchange={changeAddress}
		total={list.total}
		search={tx('invoice.items.search')}
		searchHint={tx('invoice.items.searchHint')}
		resultLabel={count}
		testid="items"
	/>
	{#if list.failed}<p role="alert" class="text-destructive mb-3 text-sm">{tx('invoice.items.loadError')} {tx('invoice.retryText')}</p>{/if}
	{#if list.items === null}
		<div class="panel space-y-3" data-testid="items-loading">
			<p class="sr-only" role="status">{tx('invoice.items.loading')}</p>
			{#each [1, 2, 3, 4] as row (row)}<div class="bg-muted h-10 animate-pulse rounded" aria-hidden="true"></div>{/each}
		</div>
	{:else if list.items.length === 0}
		<div class="panel space-y-3" data-testid="items-no-hit">
			<p class="text-sm">{tx('table.noHit')}</p>
			<Button type="button" variant="outline" class="min-h-11" onclick={reset} data-testid="items-reset">{tx('table.reset')}</Button>
		</div>
	{:else}
		<!-- phone: the whole row opens the article; larger screens: a table -->
		<ul class="panel divide-y !py-1 sm:hidden" data-testid="items-cards">
			{#each list.items as item (item.id)}
				<li>
					<a class="flex min-h-14 items-center gap-3 py-2 text-sm" href={`/invoice/items/${item.id}`}>
						<span class="min-w-0 flex-1">
							<strong class="block break-words">{item.name}</strong>
							{#if item.sku || item.unit || !item.active}<span class="text-muted-foreground block break-words">{[item.sku, item.unit, item.active ? '' : tx('invoice.items.inactive')].filter(Boolean).join(' · ')}</span>{/if}
						</span>
						<span class="text-right tabular-nums">{itemPrice(item.unit_price, currency, i18n.locale)}<span class="text-muted-foreground block">{kind(item)}</span></span>
						<ChevronRight class="text-muted-foreground size-4 shrink-0" aria-hidden="true" />
					</a>
				</li>
			{/each}
		</ul>
		<div class="panel !py-2 max-sm:hidden" aria-busy={list.loading}>
			<table class="w-full text-sm" data-testid="items-list">
				<thead class="text-left">
					<tr>
						{#each choices as choice (choice.key)}
							<SortHeader {choice} {sort} onsort={(next) => changeAddress(sortChanges(next))} class={choice.key === 'price' || choice.key === 'tax' ? 'py-2 pr-3 text-right' : 'py-2 pr-3'} />
						{/each}
						<th scope="col" class="py-2"><span class="sr-only">{tx('invoice.customers.col.actions')}</span></th>
					</tr>
				</thead>
				<tbody>
					{#each list.items as item (item.id)}
						<tr class="border-t" data-testid="item-row">
							<td class="py-2 pr-3 break-words">{item.sku ?? ''}</td>
							<th scope="row" class="py-2 pr-3 text-left font-semibold break-words">{item.name}{@render hidden(item)}</th>
							<td class="py-2 pr-3">{item.unit ?? ''}</td>
							<td class="py-2 pr-3 text-right whitespace-nowrap tabular-nums">{price(item)}</td>
							<td class="py-2 pr-3 text-right whitespace-nowrap tabular-nums">{plainDecimal(item.tax_rate)} %</td>
							<td class="py-2 text-right">{@render open(item)}</td>
						</tr>
					{/each}
				</tbody>
			</table>
		</div>
		<ListMore shown={list.items.length} total={list.total} hasMore={list.next !== null} busy={list.moreBusy} failed={list.moreFailed} onmore={() => list.more()} testid="items" />
	{/if}
{/if}
