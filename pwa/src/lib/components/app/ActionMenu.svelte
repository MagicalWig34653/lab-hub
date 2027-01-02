<script module lang="ts">
	export interface MenuAction {
		id: string;
		label: string;
		destructive?: boolean;
		run: () => void;
	}
</script>

<script lang="ts">
	import Ellipsis from '@lucide/svelte/icons/ellipsis';
	import { tick } from 'svelte';
	import { Button } from '#lib/components/ui/button';

	/** The actions of one list entry behind "•••": arrow keys move, Escape and a tap beside it close, focus returns to the button. */
	let { label, actions, disabled = false, testid = 'actions' }: { label: string; actions: MenuAction[]; disabled?: boolean; testid?: string } = $props();

	let open = $state(false);
	let upwards = $state(false);
	let root = $state<HTMLDivElement | null>(null);
	let trigger = $state<HTMLButtonElement | null>(null);
	let list = $state<HTMLDivElement | null>(null);

	const entries = () => [...(list?.querySelectorAll<HTMLButtonElement>('[role=menuitem]') ?? [])];

	async function show() {
		upwards = false;
		open = true;
		await tick();
		if (list && trigger) {
			const box = list.getBoundingClientRect();
			// The bar at the bottom of a phone covers about 5 rem.
			upwards = box.bottom > window.innerHeight - 80 && trigger.getBoundingClientRect().top > box.height;
		}
		entries()[0]?.focus();
	}

	function close(focus = true) {
		open = false;
		if (focus) trigger?.focus();
	}

	function onkeydown(event: KeyboardEvent) {
		if (!open) return;
		const items = entries();
		const at = items.indexOf(document.activeElement as HTMLButtonElement);
		const moves: Record<string, number> = { ArrowDown: (at + 1) % items.length, ArrowUp: (at - 1 + items.length) % items.length, Home: 0, End: items.length - 1 };
		if (event.key === 'Escape') close();
		else if (event.key === 'Tab') return close(false);
		else if (event.key in moves) items[moves[event.key]]?.focus();
		else return;
		event.preventDefault();
	}
</script>

<svelte:window onpointerdown={(e) => open && !root?.contains(e.target as Node) && close(false)} />

<div bind:this={root} class="relative" role="presentation" {onkeydown}>
	<Button bind:ref={trigger} type="button" variant="ghost" class="size-11 p-0" aria-haspopup="menu" aria-expanded={open} aria-label={label} {disabled} onclick={() => (open ? close() : void show())} data-testid={testid}>
		<Ellipsis class="size-5" aria-hidden="true" />
	</Button>
	{#if open}
		<div bind:this={list} role="menu" aria-label={label} class="bg-card text-foreground absolute right-0 z-20 w-64 rounded-[10px] border p-1 shadow-lg {upwards ? 'bottom-full mb-1' : 'top-full mt-1'}">
			{#each actions as action (action.id)}
				<button
					type="button"
					role="menuitem"
					tabindex="-1"
					class="hover:bg-muted focus-visible:bg-muted flex min-h-11 w-full items-center rounded-md px-3 text-left text-sm outline-none {action.destructive ? 'text-destructive' : ''}"
					onclick={() => {
						close();
						action.run();
					}}
					data-testid={`${testid}-${action.id}`}
				>
					{action.label}
				</button>
			{/each}
		</div>
	{/if}
</div>
