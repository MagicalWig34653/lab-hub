<script lang="ts">
	import { goto } from '$app/navigation';
	import ChevronLeft from '@lucide/svelte/icons/chevron-left';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import { dmsApi } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { formatNumber } from '#lib/format';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import { listOf, rememberList } from './list-context';

	/** Previous and next document of the list this page was opened from. */
	let { tenant, id }: { tenant: string; id: string } = $props();
	const context = $derived(listOf(tenant, id));
	let busy = $state(false);

	async function step(by: number) {
		const from = context;
		if (!from || busy) return;
		const offset = from.offset + by;
		if (offset < 0 || offset >= from.total) return;
		busy = true;
		try {
			const query = new URLSearchParams(from.query);
			query.set('offset', String(offset));
			query.set('limit', '1');
			const page = await dmsApi.table(tenant, query);
			const next = page.items[0];
			if (!next) return;
			rememberList({ ...from, total: page.total, offset, id: next.id });
			await goto(`/dms/${next.id}`, { replace: true });
		} finally {
			busy = false;
		}
	}

	function onkey(event: KeyboardEvent) {
		const target = event.target as HTMLElement | null;
		if (event.ctrlKey || event.metaKey || event.altKey || (target && ['INPUT', 'TEXTAREA', 'SELECT', 'IFRAME'].includes(target.tagName))) return;
		if (event.key === 'ArrowLeft' || event.key === 'k') void step(-1);
		if (event.key === 'ArrowRight' || event.key === 'j') void step(1);
	}
</script>

<svelte:window onkeydown={onkey} />

{#if context}
	<div class="mb-2 flex items-center gap-2" data-testid="dms-steps">
		<Button type="button" variant="outline" class="min-h-11 sm:min-h-8" disabled={busy || context.offset <= 0} onclick={() => step(-1)} data-testid="dms-step-prev">
			<ChevronLeft class="size-4" aria-hidden="true" />{tx('dms.all.previous')}
		</Button>
		<Button type="button" variant="outline" class="min-h-11 sm:min-h-8" disabled={busy || context.offset >= context.total - 1} onclick={() => step(1)} data-testid="dms-step-next">
			{tx('dms.all.next')}<ChevronRight class="size-4" aria-hidden="true" />
		</Button>
		<span class="text-muted-foreground text-sm tabular-nums">{tx('dms.all.position', { at: formatNumber(context.offset + 1, i18n.locale), count: formatNumber(context.total, i18n.locale) })}</span>
	</div>
{/if}
