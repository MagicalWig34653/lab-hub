<script lang="ts">
	import { foreignOrderApi, type InvoiceForeignOrderSummary } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { t, tx } from '#lib/i18n/index.svelte';

	/** Dashboard card "Fremdaufträge" (WP-FA1): open, overdue and soon due, linking to the board. A failing route is named, with a retry. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let summary = $state<InvoiceForeignOrderSummary | null>(null);
	let failed = $state(false);
	async function load() {
		failed = false;
		try {
			summary = await foreignOrderApi.summary(tenantId);
		} catch {
			failed = true;
		}
	}
	void load();

	const rows = $derived(
		summary
			? [
					{ id: 'open', label: 'invoice.fo.card.open', count: summary.open, alert: false },
					{ id: 'overdue', label: 'invoice.fo.card.overdue', count: summary.overdue, alert: summary.overdue > 0 },
					{ id: 'dueSoon', label: 'invoice.fo.card.dueSoon', count: summary.due_soon, alert: false }
				]
			: []
	);
</script>

<Card.Root class="h-full" data-testid="fo-card-dashboard">
	<Card.Header><Card.Title><h2 class="panel-title">{tx('invoice.fo.card.title')}</h2></Card.Title></Card.Header>
	<Card.Content class="flex flex-1 flex-col">
		{#if failed}
			<p class="text-sm" role="alert">{tx('invoice.fo.card.error')}</p>
			<Button variant="outline" size="sm" class="mt-2 self-start" onclick={load}>{t('common.retry')}</Button>
		{:else if !summary}
			{#each [1, 2, 3] as row (row)}<p class="bg-muted mb-3 h-6 animate-pulse rounded" aria-hidden="true"></p>{/each}
		{:else}
			<ul class="mb-3 divide-y">
				{#each rows as row (row.id)}
					<li class="flex min-h-11 items-center justify-between gap-3 text-sm" data-testid={`fo-card-${row.id}`}>
						<span>{tx(row.label)}</span>
						<span class="rounded-full px-2.5 py-0.5 text-xs font-semibold tabular-nums {row.alert ? 'bg-red-100 text-red-950 dark:bg-red-950 dark:text-red-100' : 'bg-muted'}">{row.count}</span>
					</li>
				{/each}
			</ul>
			<Button variant="outline" class="mt-auto self-start max-sm:w-full" href="/invoice/foreign-orders" data-testid="fo-card-link">{tx('invoice.fo.card.link')}</Button>
		{/if}
	</Card.Content>
</Card.Root>
