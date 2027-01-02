<script lang="ts">
	import { Button } from '#lib/components/ui/button';
	import { tx } from '#lib/i18n/index.svelte';

	/** Under a table: how much of it is on screen, and the next load. */
	let { shown, total, hasMore, busy, failed, onmore, testid }: { shown: number; total: number; hasMore: boolean; busy: boolean; failed: boolean; onmore: () => void; testid: string } = $props();
</script>

<div class="mt-3 flex flex-wrap items-center gap-3">
	<p class="text-muted-foreground text-sm" data-testid={`${testid}-shown`}>{tx('table.shown', { shown, total })}</p>
	{#if hasMore}
		<Button type="button" variant="outline" class="min-h-11 max-sm:w-full" disabled={busy} onclick={onmore} data-testid={`${testid}-more`}>{tx('table.more')}</Button>
	{/if}
	{#if failed}<p role="alert" class="text-destructive w-full text-sm">{tx('table.moreError')}</p>{/if}
</div>
