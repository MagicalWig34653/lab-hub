<script lang="ts">
	import type { Snippet } from 'svelte';
	import { Button } from '#lib/components/ui/button';
	import { tx } from '#lib/i18n/index.svelte';

	/**
	 * Modal confirmation on the native <dialog> element: the browser traps focus, Esc cancels, the page behind is inert.
	 * Focus starts on "Cancel" (the safe choice); it returns to the opener when the dialog closes.
	 * While `busy` there is no way out: the action is already under way, closing would only look like a cancel.
	 */
	let {
		open,
		title,
		confirmLabel,
		cancelLabel,
		busy = false,
		disabled = false,
		error = null,
		destructive = false,
		emphasis = 'confirm',
		testid = 'confirm',
		onconfirm,
		oncancel,
		children
	}: {
		open: boolean;
		title: string;
		confirmLabel: string;
		cancelLabel?: string;
		busy?: boolean;
		/** Blocks only the confirm button (e.g. a missing acknowledgement); cancelling stays possible. */
		disabled?: boolean;
		error?: string | null;
		destructive?: boolean;
		/** Which button looks like the main one; `cancel` for steps that cannot be taken back. */
		emphasis?: 'confirm' | 'cancel' | 'none';
		testid?: string;
		onconfirm: () => void;
		oncancel: () => void;
		children?: Snippet;
	} = $props();

	let dialog = $state<HTMLDialogElement | null>(null);
	let cancelButton = $state<HTMLButtonElement | null>(null);

	$effect(() => {
		if (!dialog) return;
		if (open && !dialog.open) {
			dialog.showModal();
			cancelButton?.focus();
		} else if (!open && dialog.open) dialog.close();
	});
</script>

<dialog
	bind:this={dialog}
	aria-labelledby={`${testid}-title`}
	class="bg-card text-foreground m-auto w-[min(32rem,calc(100vw-2rem))] rounded-lg border p-5 shadow-lg backdrop:bg-black/50"
	data-testid={testid}
	oncancel={(event) => {
		event.preventDefault();
		if (!busy) oncancel();
	}}
	onkeydown={(event) => {
		// Chromium closes on a second Escape even though `cancel` was prevented.
		if (busy && event.key === 'Escape') event.preventDefault();
	}}
	onclose={() => {
		// Closed past us (e.g. a repeated back gesture) while still running: show it again.
		if (busy && open) dialog?.showModal();
	}}
>
	<h2 id={`${testid}-title`} class="mb-2 text-lg font-semibold">{title}</h2>
	<div class="space-y-3 text-sm">
		{@render children?.()}
		{#if error}
			<p role="alert" class="text-destructive" data-testid={`${testid}-error`}>{error}</p>
		{/if}
	</div>
	<div class="mt-5 flex flex-wrap justify-end gap-2">
		<Button bind:ref={cancelButton} type="button" variant={emphasis === 'cancel' ? 'default' : 'outline'} disabled={busy} onclick={oncancel} data-testid={`${testid}-cancel`}>
			{cancelLabel ?? tx('common.cancel')}
		</Button>
		<Button working={busy} failed={!!error} type="button" variant={destructive || emphasis !== 'confirm' ? 'outline' : 'default'} class={destructive ? 'text-destructive' : ''} disabled={busy || disabled} onclick={onconfirm} data-testid={`${testid}-confirm`}>
			{confirmLabel}
		</Button>
	</div>
</dialog>
