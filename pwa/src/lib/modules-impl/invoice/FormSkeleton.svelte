<script lang="ts">
	import { tx } from '#lib/i18n/index.svelte';
	/** Placeholder in the shape of a form page. */
	let { cards = 1, testid }: { cards?: number; testid: string } = $props();
</script>

<div class={cards > 1 ? 'grid items-start gap-5 md:grid-cols-2 min-[73.75rem]:grid-cols-3' : 'max-w-3xl'} aria-busy="true" data-testid={testid}>
	<p class="sr-only" role="status">{tx('common.loading')}</p>
	{#each Array.from({ length: cards }, (_, i) => i) as card (card)}
		<div class="panel space-y-4" aria-hidden="true">
			<div class="bg-muted h-6 w-1/2 animate-pulse rounded"></div>
			{#each [1, 2, 3, 4] as row (row)}
				<div class="space-y-1"><div class="bg-muted h-4 w-1/3 animate-pulse rounded"></div><div class="bg-muted h-10 animate-pulse rounded-lg"></div></div>
			{/each}
		</div>
	{/each}
</div>
