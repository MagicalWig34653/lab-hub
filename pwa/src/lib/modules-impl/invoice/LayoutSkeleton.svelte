<script lang="ts">
	import { tx } from '#lib/i18n/index.svelte';
	let { rows }: { rows: number } = $props();
</script>

<div class="grid items-start gap-5 lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]" aria-busy="true" data-testid="layout-loading">
	<p class="sr-only" role="status">{tx('common.loading')}</p>
	<div class="space-y-5" aria-hidden="true">
		{#each { length: rows }, row (row)}<div class="panel space-y-3"><div class="bg-muted h-5 w-1/3 animate-pulse rounded"></div><div class="bg-muted h-10 animate-pulse rounded-lg"></div></div>{/each}
	</div>
	<div class="panel space-y-3 max-lg:order-first" aria-hidden="true"><div class="bg-muted h-5 w-1/3 animate-pulse rounded"></div><div class="bg-muted aspect-[210/297] animate-pulse rounded-lg"></div></div>
</div>
