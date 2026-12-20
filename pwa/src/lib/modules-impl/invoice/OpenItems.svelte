<script lang="ts">
	import CircleAlert from '@lucide/svelte/icons/circle-alert';
	import Clock from '@lucide/svelte/icons/clock';
	import ReceiptText from '@lucide/svelte/icons/receipt-text';
	import { invoiceApi, type InvoiceOpenItemsSummary } from '#lib/api/client';
	import KpiCard from '#lib/components/app/KpiCard.svelte';
	import { Button } from '#lib/components/ui/button';
	import { t } from '#lib/i18n/index.svelte';

	/** Start page (card 3388EE4C): unpaid invoices; each number opens the matching list. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let summary = $state<InvoiceOpenItemsSummary | null>(null);
	let failed = $state(false);
	async function load() {
		failed = false;
		try {
			summary = await invoiceApi.openItemsSummary(tenantId);
		} catch {
			failed = true;
		}
	}
	void load();

	const tiles = $derived([
		{ id: 'open', filter: 'open', label: 'dashboard.open.open', hint: 'dashboard.open.openHint', icon: ReceiptText, count: summary?.open, alert: false },
		{ id: 'overdue', filter: 'overdue', label: 'dashboard.open.overdue', hint: 'dashboard.open.overdueHint', icon: CircleAlert, count: summary?.overdue, alert: (summary?.overdue ?? 0) > 0 },
		{ id: 'due-soon', filter: 'due_soon', label: 'dashboard.open.dueSoon', hint: 'dashboard.open.dueSoonHint', icon: Clock, count: summary?.due_soon, alert: false }
	] as const);
</script>

<section class="mb-5" aria-labelledby="open-items-title" data-testid="open-items">
	<h2 id="open-items-title" class="panel-title mb-2">{t('dashboard.open.title')}</h2>
	{#if failed}
		<div class="bg-card flex flex-wrap items-center gap-3 rounded-[10px] border p-4" role="alert">
			<p class="text-sm">{t('dashboard.open.error')}</p>
			<Button variant="outline" size="sm" onclick={load} data-testid="open-items-retry">{t('common.retry')}</Button>
		</div>
	{:else}
		<div class="grid grid-cols-3 gap-2 md:gap-4">
			{#each tiles as tile (tile.id)}
				<a class="hover:[&>div]:bg-muted/60 rounded-[10px]" href={`/invoice?open=${tile.filter}`} data-testid={`open-items-${tile.id}`}>
					<KpiCard label={t(tile.label)} value={tile.count === undefined ? null : String(tile.count)} hint={t(tile.hint)} icon={tile.icon} alert={tile.alert} />
				</a>
			{/each}
		</div>
	{/if}
</section>
