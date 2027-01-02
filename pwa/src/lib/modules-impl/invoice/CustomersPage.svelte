<script lang="ts">
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import { untrack } from 'svelte';
	import { page } from '$app/state';
	import { invoiceApi, type InvoiceCustomer } from '#lib/api/client';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import ListMore from '#lib/components/app/table/ListMore.svelte';
	import ListToolbar from '#lib/components/app/table/ListToolbar.svelte';
	import SortHeader from '#lib/components/app/table/SortHeader.svelte';
	import { tx } from '#lib/i18n/index.svelte';
	import { changeAddress } from '#lib/table/address';
	import { apiQuery, clearAll, sortChanges, sortOf, withSelected, type Category, type SortChoice } from '#lib/table/list-state';
	import { PagedList } from '#lib/table/paged-list.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import type { CustomerNotice } from './customers';
	import SameVatHint from './SameVatHint.svelte';
	import { canTakeOver } from './takeover';

	/** Page "Kunden": everyone offers and invoices are written for, with search, filters and order on the server. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	const canCreate = $derived(workspace.can('contact.contact.create'));
	const canEdit = $derived(workspace.can('contact.contact.update'));
	const canImport = $derived(canTakeOver((p) => workspace.can(p)));
	const notice = $derived((page.state as { customerNotice?: CustomerNotice }).customerNotice);

	// ---- the list: search, filters and order come from the address (card 841EB776) ----
	const canSeePayments = $derived(workspace.can('invoice.payment.read'));
	const list = new PagedList<InvoiceCustomer>((query) => invoiceApi.customers(tenantId, query));
	const params = $derived(page.url.searchParams);
	const sort = $derived(sortOf(params, { key: 'name', desc: false }));
	const NAMES = ['q', 'city', 'open'];
	const query = $derived(apiQuery(params, NAMES, sort).toString());
	$effect(() => {
		const next = query;
		untrack(() => void list.load(next));
	});

	const categories = $derived<Category[]>([
		{ type: 'options', key: 'city', label: tx('invoice.field.city'), options: withSelected(list.facets.city ?? [], params.getAll('city'), (value) => value) },
		...(canSeePayments
			? [
					{
						type: 'options' as const,
						key: 'open',
						label: tx('invoice.customers.col.open'),
						single: true,
						options: withSelected(list.facets.open ?? [], params.getAll('open'), (value) => value).map((o) => ({ ...o, label: tx('invoice.customers.filter.open') }))
					}
				]
			: [])
	]);
	const choices = $derived<SortChoice[]>([
		{ key: 'name', label: tx('invoice.customers.col.name') },
		{ key: 'city', label: tx('invoice.field.city') },
		{ key: 'email', label: tx('invoice.field.email') },
		...(canSeePayments ? [{ key: 'open', label: tx('invoice.customers.col.open'), desc: true }] : [])
	]);
	const searched = $derived(NAMES.some((name) => params.get(name)));
	const empty = $derived(list.items?.length === 0 && !searched);
	const failed = $derived(!!list.failed && list.items === null);
	const count = $derived(tx(list.total === 1 ? 'invoice.customers.countOne' : 'invoice.customers.count', { count: list.total }));
	const reset = () => changeAddress({ ...clearAll(categories), q: null });
	const openText = (n: number) => tx(n === 1 ? 'invoice.customers.openOne' : 'invoice.customers.openMany', { count: n });
</script>

<PageHeader title={tx('invoice.customers.title')} lead={tx('invoice.customers.lead')} testid="customers-title">
	{#snippet actions()}
		{#if canImport && !empty && !failed}<Button href="/invoice/customers/import" variant="outline" data-testid="customers-take-over">{tx('invoice.takeover.open')}</Button>{/if}
		{#if canCreate && !empty && !failed}<Button href="/invoice/customers/new" data-testid="customer-new">{tx('invoice.customers.new')}</Button>{/if}
	{/snippet}
</PageHeader>

{#if notice}
	<div class="mb-4 space-y-1" role="status" data-testid="customers-notice">
		<p class="text-sm font-medium">{notice.kind === 'saved' ? tx('invoice.saved') : tx(`invoice.customers.${notice.kind}`, { name: notice.name })}</p>
		<SameVatHint others={notice.others ?? []} />
	</div>
{/if}

{#if failed}
	<LoadError title={tx('invoice.customers.loadError')} text={tx('invoice.retryText')} testid="customers-error" onretry={() => list.load(query)} />
{:else if empty}
	<section class="panel max-w-2xl space-y-3" data-testid="customers-empty" aria-labelledby="customers-empty-title">
		<h2 id="customers-empty-title" class="panel-title">{tx('invoice.customers.empty.title')}</h2>
		<p class="text-muted-foreground text-sm">{tx(canCreate ? 'invoice.customers.empty.text' : 'invoice.customers.empty.readonly')}</p>
		<div class="flex flex-wrap gap-2">
			{#if canCreate}<Button href="/invoice/customers/new" data-testid="customer-new">{tx('invoice.customers.first')}</Button>{/if}
			{#if canImport}<Button href="/invoice/customers/import" variant="outline" data-testid="customers-take-over">{tx('invoice.takeover.open')}</Button>{/if}
		</div>
	</section>
{:else}
	<ListToolbar
		{params}
		{categories}
		sorts={choices}
		{sort}
		onchange={changeAddress}
		total={list.total}
		search={tx('invoice.customers.search')}
		searchHint={tx('invoice.customers.searchHint')}
		resultLabel={count}
		testid="customers"
	/>
	{#if list.failed}<p role="alert" class="text-destructive mb-3 text-sm">{tx('invoice.customers.loadError')} {tx('invoice.retryText')}</p>{/if}
	{#if list.items === null}
		<div class="panel space-y-4" aria-busy="true" data-testid="customers-loading">
			<p class="sr-only" role="status">{tx('common.loading')}</p>
			{#each [1, 2, 3, 4] as row (row)}
				<div class="flex gap-4" aria-hidden="true">
					<span class="bg-muted h-6 flex-[2] animate-pulse rounded"></span><span class="bg-muted h-6 flex-1 animate-pulse rounded"></span><span class="bg-muted h-6 flex-[2] animate-pulse rounded max-sm:hidden"></span>
				</div>
			{/each}
		</div>
	{:else if list.items.length === 0}
		<div class="panel space-y-3" data-testid="customers-no-hit">
			<p class="text-sm">{tx('table.noHit')}</p>
			<Button type="button" variant="outline" class="min-h-11" onclick={reset} data-testid="customers-reset">{tx('table.reset')}</Button>
		</div>
	{:else}
		<!-- phone: the whole row opens the customer -->
		<ul class="panel divide-y !py-1 sm:hidden" data-testid="customers-cards">
			{#each list.items as c (c.id)}
				<li>
					<a class="flex min-h-14 items-center gap-3 py-2 text-sm" href={`/invoice/customers/${c.id}`}>
						<span class="min-w-0 flex-1">
							<strong class="block break-words">{c.name}</strong>
							{#if c.city}<span class="text-muted-foreground block">{c.city}</span>{/if}
							{#if c.open_invoices}<span class="block">{openText(c.open_invoices)}</span>{/if}
						</span>
						<ChevronRight class="text-muted-foreground size-4 shrink-0" aria-hidden="true" />
					</a>
				</li>
			{/each}
		</ul>
		<div class="panel !py-2 max-sm:hidden" aria-busy={list.loading}>
			<table class="w-full text-sm" data-testid="customers-list">
				<thead class="text-left">
					<tr>
						{#each choices as choice (choice.key)}
							<SortHeader {choice} {sort} onsort={(next) => changeAddress(sortChanges(next))} class={choice.key === 'open' ? 'py-2 pr-3 text-right' : 'py-2 pr-3'} />
						{/each}
						<th scope="col" class="py-2"><span class="sr-only">{tx('invoice.customers.col.actions')}</span></th>
					</tr>
				</thead>
				<tbody>
					{#each list.items as c (c.id)}
						<tr class="border-t" data-testid="customer-row">
							<th scope="row" class="py-2 pr-3 text-left font-semibold break-words">{c.name}</th>
							<td class="py-2 pr-3 break-words">{c.city ?? ''}</td>
							<td class="py-2 pr-3 [overflow-wrap:anywhere]">{c.email ?? ''}</td>
							{#if canSeePayments}<td class="py-2 pr-3 text-right tabular-nums">{c.open_invoices || '–'}</td>{/if}
							<td class="py-2 text-right">
								<Button href={`/invoice/customers/${c.id}`} variant="outline" aria-label={tx(canEdit ? 'invoice.customers.editLabel' : 'invoice.customers.viewLabel', { name: c.name })} data-testid="customer-edit">
									{tx(canEdit ? 'invoice.customers.edit' : 'invoice.customers.view')}
								</Button>
							</td>
						</tr>
					{/each}
				</tbody>
			</table>
		</div>
		<ListMore shown={list.items.length} total={list.total} hasMore={list.next !== null} busy={list.moreBusy} failed={list.moreFailed} onmore={() => list.more()} testid="customers" />
	{/if}
{/if}
