<script lang="ts">
	import { invoiceItemApi, type InvoiceItem } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { itemPrice } from './items';

	/** Choosing an article for a document, in a sheet over the form; only articles that are offered. */
	let { tenant, currency, gross, onchoose }: { tenant: string; currency: string; gross: boolean; onchoose: (item: InvoiceItem) => void } = $props();

	let items = $state<InvoiceItem[] | null>(null);
	let hasMore = $state(false);
	let failed = $state(false);
	let query = $state('');
	let shown = $state('');
	let run = 0;

	async function load(q: string) {
		const mine = ++run;
		failed = false;
		try {
			const found = await invoiceItemApi.list(tenant, { q, active: true });
			if (mine !== run) return;
			items = found.items;
			hasMore = found.has_more;
			shown = q;
		} catch {
			if (mine === run) failed = true;
		}
	}
	void load('');
	let timer: ReturnType<typeof setTimeout> | undefined;
	function search() {
		clearTimeout(timer);
		timer = setTimeout(() => void load(query.trim()), 250);
	}
	const none = $derived(items?.length === 0 && !shown && !query.trim());
</script>

<div class="space-y-3 text-sm">
	{#if !none}
		<Input
			type="search"
			bind:value={query}
			oninput={search}
			onkeydown={(event) => event.key === 'Enter' && event.preventDefault()}
			placeholder={tx('invoice.items.searchHint')}
			aria-label={tx('invoice.items.search')}
			data-testid="item-picker-search"
		/>
	{/if}
	{#if failed}
		<div role="alert" class="space-y-2" data-testid="item-picker-error">
			<p>{tx('invoice.items.loadError')} {tx('invoice.retryText')}</p>
			<Button type="button" variant="outline" onclick={() => void load(query.trim())}>{tx('common.retry')}</Button>
		</div>
	{:else if !items}
		<p class="sr-only" role="status">{tx('invoice.items.loading')}</p>
		{#each [1, 2, 3] as row (row)}<div class="bg-muted h-10 animate-pulse rounded" aria-hidden="true"></div>{/each}
	{:else if none}
		<p data-testid="item-picker-empty">{tx(workspace.can('invoice.master.manage') ? 'invoice.items.picker.none' : 'invoice.items.picker.noneReadonly')}</p>
	{:else if items.length === 0}
		<p role="status">{tx('invoice.items.noHit', { q: shown })}</p>
	{:else}
		<p class="text-muted-foreground">{tx(gross ? 'invoice.items.picker.gross' : 'invoice.items.picker.net')}</p>
		<ul class="divide-y">
			{#each items as item (item.id)}
				<li>
					<button type="button" class="hover:bg-muted flex min-h-11 w-full items-center gap-3 rounded-md px-2 py-2 text-left" onclick={() => onchoose(item)} data-testid="item-option">
						<span class="min-w-0 flex-1 break-words">
							<span class="font-medium">{item.name}</span>
							{#if item.sku}<span class="text-muted-foreground"> · {item.sku}</span>{/if}
						</span>
						<span class="shrink-0 text-right tabular-nums">
							{itemPrice(gross ? item.gross_unit_price : item.net_unit_price, currency, i18n.locale)}
							{#if item.unit}<span class="text-muted-foreground"> / {item.unit}</span>{/if}
						</span>
					</button>
				</li>
			{/each}
		</ul>
		{#if hasMore}<p class="text-muted-foreground">{tx('invoice.items.hasMore')}</p>{/if}
	{/if}
</div>
