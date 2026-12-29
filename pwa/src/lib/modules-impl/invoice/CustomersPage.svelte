<script lang="ts">
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import { page } from '$app/state';
	import { contactApi, type Contact } from '#lib/api/client';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import type { CustomerNotice } from './customers';
	import SameVatHint from './SameVatHint.svelte';
	import { canTakeOver } from './takeover';

	/** Page "Kunden": everyone offers and invoices are written for, sorted by name, with a search on the server. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	const canCreate = $derived(workspace.can('contact.contact.create'));
	const canEdit = $derived(workspace.can('contact.contact.update'));
	const canImport = $derived(canTakeOver((p) => workspace.can(p)));
	const notice = $derived((page.state as { customerNotice?: CustomerNotice }).customerNotice);

	let items = $state<Contact[] | null>(null);
	let next = $state<string | null>(null);
	let failed = $state(false);
	let moreBusy = $state(false);
	let moreFailed = $state(false);
	let query = $state('');
	/** The search the list on screen belongs to. */
	let shown = $state('');
	let run = 0;

	async function load(q: string) {
		const mine = ++run;
		try {
			const found = await contactApi.list(tenantId, { role: 'customer', sort: 'name', limit: 50, q });
			if (mine !== run) return;
			items = found.items;
			next = found.next_cursor;
			shown = q;
			failed = false;
		} catch {
			if (mine === run) failed = true;
		}
	}
	async function more() {
		const mine = run;
		moreBusy = true;
		moreFailed = false;
		try {
			const found = await contactApi.list(tenantId, { role: 'customer', sort: 'name', limit: 50, q: shown, cursor: next });
			if (mine !== run) return;
			items = [...(items ?? []), ...found.items];
			next = found.next_cursor;
		} catch {
			moreFailed = true;
		} finally {
			moreBusy = false;
		}
	}
	function retry() {
		failed = false;
		items = null;
		void load(query.trim());
	}
	let timer: ReturnType<typeof setTimeout> | undefined;
	function search() {
		clearTimeout(timer);
		timer = setTimeout(() => void load(query.trim()), 250);
	}
	function clear() {
		query = '';
		void load('');
	}
	void load('');
	const empty = $derived(items?.length === 0 && !shown && !query.trim());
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
	<LoadError title={tx('invoice.customers.loadError')} text={tx('invoice.retryText')} testid="customers-error" onretry={retry} />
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
	<Input type="search" class="bg-card mb-4 max-w-md" bind:value={query} oninput={search} placeholder={tx('invoice.customers.searchHint')} aria-label={tx('invoice.customers.search')} data-testid="customers-search" />
	{#if items === null}
		<div class="panel space-y-4" aria-busy="true" data-testid="customers-loading">
			<p class="sr-only" role="status">{tx('common.loading')}</p>
			{#each [1, 2, 3, 4] as row (row)}
				<div class="flex gap-4" aria-hidden="true">
					<span class="bg-muted h-6 flex-[2] animate-pulse rounded"></span><span class="bg-muted h-6 flex-1 animate-pulse rounded"></span><span class="bg-muted h-6 flex-[2] animate-pulse rounded max-sm:hidden"></span>
				</div>
			{/each}
		</div>
	{:else if items.length === 0}
		<div class="panel space-y-3" role="status" data-testid="customers-no-hit">
			<p>{tx('invoice.customers.noHit', { q: shown })}</p>
			<Button type="button" variant="outline" onclick={clear} data-testid="customers-search-clear">{tx('invoice.customers.searchClear')}</Button>
		</div>
	{:else}
		<!-- phone: the whole row opens the customer -->
		<ul class="panel divide-y !py-1 sm:hidden" data-testid="customers-cards">
			{#each items as c (c.id)}
				<li>
					<a class="flex min-h-14 items-center gap-3 py-2 text-sm" href={`/invoice/customers/${c.id}`}>
						<span class="min-w-0 flex-1"><strong class="block break-words">{c.display_name}</strong>{#if c.city}<span class="text-muted-foreground">{c.city}</span>{/if}</span>
						<ChevronRight class="text-muted-foreground size-4 shrink-0" aria-hidden="true" />
					</a>
				</li>
			{/each}
		</ul>
		<div class="panel !py-2 max-sm:hidden">
			<table class="w-full text-sm" data-testid="customers-list">
				<thead class="text-left">
					<tr>
						<th scope="col" class="py-2 pr-3 font-semibold">{tx('invoice.customers.col.name')}</th>
						<th scope="col" class="py-2 pr-3 font-semibold">{tx('invoice.field.city')}</th>
						<th scope="col" class="py-2 pr-3 font-semibold">{tx('invoice.field.email')}</th>
						<th scope="col" class="py-2"><span class="sr-only">{tx('invoice.customers.col.actions')}</span></th>
					</tr>
				</thead>
				<tbody>
					{#each items as c (c.id)}
						<tr class="border-t" data-testid="customer-row">
							<th scope="row" class="py-2 pr-3 text-left font-semibold break-words">{c.display_name}</th>
							<td class="py-2 pr-3 break-words">{c.city ?? ''}</td>
							<td class="py-2 pr-3 [overflow-wrap:anywhere]">{c.email ?? ''}</td>
							<td class="py-2 text-right">
								<Button href={`/invoice/customers/${c.id}`} variant="outline" aria-label={tx(canEdit ? 'invoice.customers.editLabel' : 'invoice.customers.viewLabel', { name: c.display_name })} data-testid="customer-edit">
									{tx(canEdit ? 'invoice.customers.edit' : 'invoice.customers.view')}
								</Button>
							</td>
						</tr>
					{/each}
				</tbody>
			</table>
		</div>
		{#if next}
			<div class="mt-4 space-y-2">
				{#if moreFailed}<p role="alert" class="text-destructive text-sm">{tx('invoice.customers.moreError')} {tx('invoice.retryText')}</p>{/if}
				<Button type="button" variant="outline" class="max-sm:w-full" disabled={moreBusy} onclick={more} data-testid="customers-more">{tx('invoice.customers.more')}</Button>
			</div>
		{/if}
	{/if}
{/if}
