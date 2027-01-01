<script lang="ts">
	import ArrowDown from '@lucide/svelte/icons/arrow-down';
	import ArrowUp from '@lucide/svelte/icons/arrow-up';
	import { nextSort, type Sort, type SortChoice } from '#lib/table/list-state';

	/** A column name that sorts: click once, click again to turn round; `aria-sort` tells screen readers the order. */
	let { choice, sort, onsort, class: cls = '' }: { choice: SortChoice; sort: Sort; onsort: (next: Sort) => void; class?: string } = $props();
	const active = $derived(sort.key === choice.key);
</script>

<th scope="col" class={cls} aria-sort={active ? (sort.desc ? 'descending' : 'ascending') : 'none'}>
	<button
		type="button"
		class="focus-visible:ring-ring/50 hover:text-foreground inline-flex min-h-8 items-center gap-1 rounded-sm font-semibold focus-visible:ring-3 focus-visible:outline-none {active
			? 'text-foreground'
			: ''}"
		onclick={() => onsort(nextSort(sort, choice))}
		data-testid={`sort-${choice.key}`}
	>
		{choice.label}
		{#if active}
			{#if sort.desc}<ArrowDown class="size-3.5" aria-hidden="true" />{:else}<ArrowUp class="size-3.5" aria-hidden="true" />{/if}
		{/if}
	</button>
</th>
