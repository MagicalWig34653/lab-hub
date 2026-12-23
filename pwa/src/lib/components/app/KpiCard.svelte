<script lang="ts">
	import type { Component } from 'svelte';
	import type { IconProps } from '#lib/modules/manifest';

	/** `value: null` shows a placeholder while loading; `alert` marks a number that needs attention. */
	let { label, value, hint, icon: Icon, alert = false }: { label: string; value: string | null; hint?: string; icon: Component<IconProps>; alert?: boolean } = $props();
</script>

<!-- KPI card (TimeTrack pattern): title and symbol, large number, explanation. -->
<div class="bg-card h-full min-w-0 rounded-[10px] border p-3 shadow-(--shadow-card) md:p-5">
	<div class="text-muted-foreground flex items-start justify-between gap-2 text-sm font-medium">
		<span class="min-w-0 break-words">{label}</span>
		<Icon class="mt-0.5 size-4 shrink-0 max-sm:hidden" aria-hidden="true" />
	</div>
	{#if value === null}
		<p class="bg-muted my-2.5 h-7 w-10 animate-pulse rounded" aria-hidden="true"></p>
	{:else}
		{#key value}<p class="kpi-value count-in mt-1.5 break-words {alert ? 'text-destructive' : ''}">{value}</p>{/key}
	{/if}
	{#if hint}<p class="text-muted-foreground text-[13px] leading-snug">{hint}</p>{/if}
</div>
