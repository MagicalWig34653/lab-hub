<script lang="ts">
	import { foreignOrderApi, type InvoiceForeignOrderSummary } from '#lib/api/client';
	import * as Card from '#lib/components/ui/card';
	import { tx } from '#lib/i18n/index.svelte';

	/** Dashboard card "Fremdaufträge" (WP-FA1): open, overdue and soon due, linking to the board. A failing route only hides the card. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let summary = $state<InvoiceForeignOrderSummary | null>(null);
	async function load() {
		try {
			summary = await foreignOrderApi.summary(tenantId);
		} catch {
			summary = null;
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

{#if summary}
	<Card.Root data-testid="fo-card-dashboard">
		<Card.Header><Card.Title><h2 class="panel-title">{tx('invoice.fo.card.title')}</h2></Card.Title></Card.Header>
		<Card.Content>
			<ul class="divide-y">
				{#each rows as row (row.id)}
					<li class="flex min-h-11 items-center justify-between gap-3 text-sm" data-testid={`fo-card-${row.id}`}>
						<span>{tx(row.label)}</span>
						<span class="rounded-full px-2.5 py-0.5 text-xs font-semibold tabular-nums {row.alert ? 'bg-red-100 text-red-950 dark:bg-red-950 dark:text-red-100' : 'bg-muted'}">{row.count}</span>
					</li>
				{/each}
			</ul>
			<a class="text-primary mt-3 inline-block text-sm underline-offset-2 hover:underline" href="/invoice/foreign-orders" data-testid="fo-card-link">{tx('invoice.fo.card.link')}</a>
		</Card.Content>
	</Card.Root>
{/if}
