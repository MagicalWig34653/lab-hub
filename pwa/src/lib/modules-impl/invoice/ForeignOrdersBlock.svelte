<script lang="ts">
	import { foreignOrderApi, type InvoiceForeignOrder } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { LIGHT_CLASS, dueText } from './foreign-orders';

	/** Block "Fremdaufträge (n)" in a finalized customer order (WP-FA1): traffic lights and a jump to the detail. */
	let { tenant, documentId }: { tenant: string; documentId: string } = $props();

	let items = $state<InvoiceForeignOrder[] | null>(null);

	async function load() {
		try {
			items = (await foreignOrderApi.list(tenant, { document_id: documentId })).items;
		} catch {
			items = null; // without the right to read, the block stays hidden
		}
	}
	void load();
</script>

{#if items}
	<section class="mt-8 max-w-3xl" aria-labelledby="fo-block-title" data-testid="fo-block">
		<div class="mb-2 flex flex-wrap items-center justify-between gap-2">
			<h2 id="fo-block-title" class="font-medium">{tx('invoice.fo.block.title', { count: items.length })}</h2>
			{#if workspace.can('invoice.document.update')}
				<Button href={`/invoice/foreign-orders/new?document_id=${documentId}`} variant="outline" data-testid="fo-block-new">{tx('invoice.fo.block.new')}</Button>
			{/if}
		</div>
		{#if items.length === 0}
			<p class="text-muted-foreground text-sm">{tx('invoice.fo.block.none')}</p>
		{:else}
			<ul class="divide-y rounded-lg border text-sm">
				{#each items as o (o.id)}
					{@const due = dueText(o)}
					<li class="flex flex-wrap items-center justify-between gap-2 px-3 py-2" data-testid="fo-block-row" data-light={o.due_light}>
						<a class="min-w-0 underline-offset-2 hover:underline" href={`/invoice/foreign-orders/${o.id}`}>{o.supplier_name}: {o.what}</a>
						<span class="flex items-center gap-2">
							<span class="bg-secondary text-secondary-foreground rounded-md px-1.5 py-0.5 text-xs font-medium">{tx(`invoice.fo.status.${o.status}`)}</span>
							{#if due}<span class="rounded-md px-1.5 py-0.5 text-xs font-medium {LIGHT_CLASS[o.due_light]}">{tx(due.key, due.params)}</span>{/if}
						</span>
					</li>
				{/each}
			</ul>
		{/if}
	</section>
{/if}
