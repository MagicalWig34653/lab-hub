<script lang="ts">
	import { cn, type WithElementRef } from "#lib/utils.js";
	import type { HTMLTextareaAttributes } from "svelte/elements";

	/** Grows with its text; a browser without `field-sizing` counts the line breaks instead. `lines`: its smallest height. */
	let {
		ref = $bindable(null),
		value = $bindable(""),
		lines = 1,
		class: className,
		...restProps
	}: WithElementRef<Omit<HTMLTextareaAttributes, "value" | "rows">> & { value?: string; lines?: number } = $props();
</script>

<textarea
	bind:this={ref}
	bind:value
	data-slot="textarea"
	rows={Math.max(lines, value.split("\n").length)}
	style:min-height={`${lines * 1.5 + 0.875}rem`}
	class={cn(
		"dark:bg-input/30 border-input focus-visible:border-ring focus-visible:ring-ring/50 aria-invalid:ring-destructive/20 dark:aria-invalid:ring-destructive/40 aria-invalid:border-destructive dark:aria-invalid:border-destructive/50 field-sizing-content block w-full min-w-0 resize-y rounded-lg border bg-transparent px-3 py-1.5 text-base leading-6 transition-colors outline-none placeholder:text-muted-foreground focus-visible:ring-3 aria-invalid:ring-3 md:text-sm md:leading-6",
		className
	)}
	{...restProps}
></textarea>
