<script lang="ts">
	import { t } from '#lib/i18n/index.svelte';

	/** Placeholder rows in the shape of the list that is loading. */
	let { rows = 4 }: { rows?: number } = $props();
</script>

<div class="panel grid gap-3" role="status" data-testid="skeleton">
	<span class="sr-only">{t('common.loading')}</span>
	{#each { length: rows } as _, row (row)}
		<span class="bg-muted h-9 rounded-md motion-safe:animate-pulse" aria-hidden="true"></span>
	{/each}
</div>
