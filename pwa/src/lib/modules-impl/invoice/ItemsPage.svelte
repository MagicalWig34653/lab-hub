<script lang="ts">
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import { page } from '$app/state';
	import { invoiceItemApi, invoiceMasterApi, type InvoiceItem } from '#lib/api/client';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { plainDecimal } from './documents';
	import { itemPrice } from './items';

	/** Page "Artikel" (card 3FC0EF22): everything that can be inserted into a document, sorted by name, with a search on the server. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	const canManage = $derived(workspace.can('invoice.master.manage'));
	const notice = $derived((page.state as { itemNotice?: { deleted?: string } }).itemNotice);

	let items = $state<InvoiceItem[] | null>(null);
	let hasMore = $state(false);
	let failed = $state(false);
	let query = $state('');
	/** The search the list on screen belongs to. */
	let shown = $state('');
	let currency = $state('EUR');
	let run = 0;

	async function load(q: string) {
		const mine = ++run;
		try {
			const found = await invoiceItemApi.list(tenantId, { q });
			if (mine !== run) return;
			items = found.items;
			hasMore = found.has_more;
			shown = q;
			failed = false;
		} catch {
			if (mine === run) failed = true;
		}
	}
	function retry() {
		failed = false;
		items = null;
		void load(query.trim());
	}
	let timer: ReturnType<typeof setTimeout> | undefined;
	/** A notice about the last save is over once somebody searches. */
	let searched = $state(false);
	function search() {
		searched = true;
		clearTimeout(timer);
		timer = setTimeout(() => void load(query.trim()), 250);
	}
	function clear() {
		query = '';
		void load('');
	}
	void load('');
	// prices carry the currency of the company; without the answer the list still shows
	void invoiceMasterApi.settings(tenantId).then((s) => (currency = s.currency || 'EUR'), () => {});

	const empty = $derived(items?.length === 0 && !shown && !query.trim());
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
	<LoadError title={tx('invoice.items.loadError')} text={tx('invoice.retryText')} testid="items-error" onretry={retry} />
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
	<Input type="search" class="bg-card mb-4 max-w-md" bind:value={query} oninput={search} placeholder={tx('invoice.items.searchHint')} aria-label={tx('invoice.items.search')} data-testid="item-search" />
	{#if !items}
		<div class="panel space-y-3" data-testid="items-loading">
			<p class="sr-only" role="status">{tx('invoice.items.loading')}</p>
			{#each [1, 2, 3, 4] as row (row)}<div class="bg-muted h-10 animate-pulse rounded" aria-hidden="true"></div>{/each}
		</div>
	{:else if items.length === 0}
		<div class="panel space-y-3" data-testid="items-no-hit">
			<p class="text-sm" role="status">{tx('invoice.items.noHit', { q: shown })}</p>
			<Button type="button" variant="outline" onclick={clear}>{tx('invoice.items.clear')}</Button>
		</div>
	{:else}
		<!-- phone: the whole row opens the article; larger screens: a table -->
		<ul class="panel divide-y !py-1 sm:hidden" data-testid="items-cards">
			{#each items as item (item.id)}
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
		<div class="panel !py-2 max-sm:hidden">
			<table class="w-full text-sm" data-testid="items-list">
				<thead class="text-left">
					<tr>
						<th scope="col" class="py-2 pr-3 font-semibold">{tx('invoice.items.col.sku')}</th>
						<th scope="col" class="py-2 pr-3 font-semibold">{tx('invoice.items.col.name')}</th>
						<th scope="col" class="py-2 pr-3 font-semibold">{tx('invoice.items.col.unit')}</th>
						<th scope="col" class="py-2 pr-3 text-right font-semibold">{tx('invoice.items.col.price')}</th>
						<th scope="col" class="py-2 pr-3 text-right font-semibold">{tx('invoice.items.col.tax')}</th>
						<th scope="col" class="py-2"><span class="sr-only">{tx('invoice.customers.col.actions')}</span></th>
					</tr>
				</thead>
				<tbody>
					{#each items as item (item.id)}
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
		{#if hasMore}<p class="text-muted-foreground mt-3 text-sm" data-testid="items-has-more">{tx('invoice.items.hasMore')}</p>{/if}
	{/if}
{/if}
