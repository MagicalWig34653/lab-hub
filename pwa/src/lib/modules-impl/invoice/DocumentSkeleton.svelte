<script lang="ts">
	import { tx } from '#lib/i18n/index.svelte';
	/** Placeholder in the shape of what is loading: the form of a document (`term`: with the payment term of an invoice) or its page. */
	let { shape, term = false, testid }: { shape: 'form' | 'page'; term?: boolean; testid: string } = $props();
	const bar = 'bg-muted animate-pulse rounded';
</script>

{#snippet field(height = 'h-10')}
	<div class="space-y-1.5"><div class={`${bar} h-4 w-1/3 max-w-32`}></div><div class={`${bar} ${height} rounded-lg`}></div></div>
{/snippet}

<div aria-busy="true" data-testid={testid}>
	<p class="sr-only" role="status">{tx('common.loading')}</p>
	{#if shape === 'form'}
		<div class="max-w-3xl space-y-5" aria-hidden="true">
			{@render field()}
			<div class="grid gap-4 sm:grid-cols-3">
				{@render field()}
				<div class="sm:col-span-2">{@render field()}</div>
			</div>
			{#if term}<div class="flex flex-wrap gap-2">{#each ['w-20', 'w-20', 'w-20', 'w-28'] as width, i (i)}<div class={`${bar} h-10 rounded-lg ${width}`}></div>{/each}</div>{/if}
			{@render field('h-16')}
			<div class="space-y-3 rounded-lg border p-3">
				<div class={`${bar} h-5 w-24`}></div>
				{@render field()}
				<div class="grid grid-cols-2 gap-2 sm:grid-cols-[1fr_1fr_1.4fr_5rem]">{#each [1, 2, 3, 4] as column (column)}{@render field()}{/each}</div>
			</div>
			<div class="flex flex-wrap gap-2"><div class={`${bar} h-10 w-44 rounded-lg`}></div><div class={`${bar} h-10 w-56 rounded-lg`}></div></div>
			{@render field('h-16')}
		</div>
	{:else}
		<div aria-hidden="true">
			<div class="mb-4 flex flex-wrap gap-2">{#each ['w-16', 'w-32', 'w-40', 'w-48'] as width (width)}<div class={`${bar} h-5 ${width}`}></div>{/each}</div>
			<div class={`${bar} mb-3 h-4 w-3/4 max-w-xl`}></div>
			<div class="rounded-lg border">
				<div class="bg-muted/50 h-9 rounded-t-lg"></div>
				{#each [1, 2, 3, 4] as row (row)}
					<div class="flex items-start justify-between gap-6 border-t px-3 py-3">
						<div class="flex-1 space-y-2"><div class={`${bar} h-4 w-2/3`}></div><div class={`${bar} h-4 w-1/2`}></div></div>
						<div class={`${bar} h-4 w-14`}></div>
						<div class={`${bar} h-4 w-16`}></div>
					</div>
				{/each}
			</div>
			<div class="mt-3 ml-auto max-w-xs space-y-2">{#each [1, 2, 3] as row (row)}<div class={`${bar} h-5`}></div>{/each}</div>
			<div class="mt-6 flex flex-wrap gap-2"><div class={`${bar} h-10 w-32 rounded-lg`}></div><div class={`${bar} h-10 w-40 rounded-lg`}></div></div>
		</div>
	{/if}
</div>
