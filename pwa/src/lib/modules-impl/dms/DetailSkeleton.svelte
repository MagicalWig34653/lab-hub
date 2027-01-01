<script lang="ts">
	import { tx } from '#lib/i18n/index.svelte';
	/** Placeholder in the shape of a document: title, preview and facts on the left, its fields on the right. */
	const bar = 'bg-muted animate-pulse rounded';
</script>

<div aria-busy="true" data-testid="dms-detail-loading">
	<p class="sr-only" role="status">{tx('common.loading')}</p>
	<div aria-hidden="true">
		<div class={`${bar} mb-5 h-8 w-3/4 max-w-sm`}></div>
		<div class="grid gap-6 lg:grid-cols-2">
			<div class="space-y-3">
				<div class={`${bar} h-5 w-24`}></div>
				<div class={`${bar} h-[55vh] rounded-md`}></div>
				{#each ['w-2/3', 'w-1/2', 'w-3/4'] as width (width)}<div class={`${bar} h-4 ${width}`}></div>{/each}
			</div>
			<div class="space-y-4">
				<div class={`${bar} h-5 w-28`}></div>
				{#each [1, 2, 3, 4] as field (field)}<div class="space-y-1.5"><div class={`${bar} h-4 w-24`}></div><div class={`${bar} h-10 rounded-lg`}></div></div>{/each}
			</div>
		</div>
	</div>
</div>
