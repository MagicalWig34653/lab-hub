<script lang="ts">
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import { invoiceApi, type InvoiceDocument } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { formatDate } from '#lib/format';
	import { i18n, t, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';

	/** Start page card (card 3388EE4C): the five documents changed last. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let items = $state<InvoiceDocument[] | null>(null);
	let failed = $state(false);
	async function load() {
		failed = false;
		try {
			const all = (await invoiceApi.list(tenantId)).items;
			items = [...all].sort((a, b) => (b.updated_at ?? '').localeCompare(a.updated_at ?? '')).slice(0, 5);
		} catch {
			failed = true;
		}
	}
	void load();
</script>

<Card.Root class="h-full" data-testid="recent-documents">
	<Card.Header><Card.Title><h2 class="panel-title">{t('dashboard.recent.title')}</h2></Card.Title></Card.Header>
	<Card.Content class="flex flex-1 flex-col">
		{#if failed}
			<p class="text-sm" role="alert">{t('dashboard.recent.error')}</p>
			<Button variant="outline" size="sm" class="mt-2 self-start" onclick={load}>{t('common.retry')}</Button>
		{:else if items === null}
			{#each [1, 2, 3] as row (row)}<p class="bg-muted mb-3 h-6 animate-pulse rounded" aria-hidden="true"></p>{/each}
		{:else if items.length === 0}
			<p class="text-muted-foreground text-sm">{t(workspace.can('invoice.document.create') ? 'dashboard.recent.empty' : 'dashboard.recent.emptyReadonly')}</p>
		{:else}
			<ul class="divide-y">
				{#each items as doc (doc.id)}
					<li>
						<a class="hover:bg-muted/60 -mx-2 flex min-h-11 items-center gap-3 rounded-md px-2 text-sm" href={`/invoice/${doc.id}`}>
							<span class="min-w-0 flex-1 break-words">{tx(`invoice.kind.${doc.kind}`)} {doc.number ?? tx('invoice.number.none')}</span>
							<span class="text-muted-foreground tabular-nums">{formatDate(doc.updated_at?.slice(0, 10), i18n.locale)}</span>
							<ChevronRight class="text-muted-foreground size-4 shrink-0" aria-hidden="true" />
						</a>
					</li>
				{/each}
			</ul>
			<Button variant="outline" class="mt-auto self-start max-sm:w-full" href="/invoice">{t('dashboard.recent.all')}</Button>
		{/if}
	</Card.Content>
</Card.Root>
