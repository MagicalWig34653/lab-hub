<script lang="ts">
	/** On or off, with the whole 44 px square as the target. */
	let { checked = $bindable(), label, testid }: { checked: boolean; label: string; testid?: string } = $props();
</script>

<button type="button" role="switch" aria-checked={checked} aria-label={label} class="focus-visible:ring-ring grid size-11 shrink-0 place-items-center rounded-md outline-none focus-visible:ring-2" onclick={() => (checked = !checked)} data-testid={testid}>
	<span class="relative block h-6 w-10 rounded-full transition-colors motion-reduce:transition-none {checked ? 'bg-primary' : 'bg-muted-foreground/40'}">
		<span class="bg-background absolute top-0.5 left-0.5 block size-5 rounded-full shadow transition-transform motion-reduce:transition-none {checked ? 'translate-x-4' : ''}"></span>
	</span>
</button>
