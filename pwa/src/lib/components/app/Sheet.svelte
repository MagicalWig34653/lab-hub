<script lang="ts">
	import type { Snippet } from 'svelte';
	import { Button } from '#lib/components/ui/button';
	import { t } from '#lib/i18n/index.svelte';
	import ConfirmDialog from './ConfirmDialog.svelte';

	/**
	 * A form over the current page on the native <dialog>: from below on a phone, centred on larger screens. The page underneath
	 * keeps its state. Cancel, Escape and the back gesture ask first when something was typed (`dirty`).
	 */
	let {
		open,
		title,
		dirty = false,
		busy = false,
		closeLabel,
		testid,
		onclose,
		children
	}: { open: boolean; title: string; dirty?: boolean; busy?: boolean; closeLabel?: string; testid: string; onclose: () => void; children: Snippet } = $props();

	let dialog = $state<HTMLDialogElement | null>(null);
	let asking = $state(false);

	$effect(() => {
		if (!dialog) return;
		if (open && !dialog.open) dialog.showModal();
		else if (!open && dialog.open) dialog.close();
	});

	function close() {
		if (busy) return;
		if (dirty) asking = true;
		else onclose();
	}
</script>

<dialog
	bind:this={dialog}
	aria-labelledby={`${testid}-title`}
	class="bg-card text-foreground mx-auto max-h-[92dvh] w-full max-w-[44rem] overflow-y-auto overscroll-contain border p-4 shadow-lg backdrop:bg-black/50 max-sm:mt-auto max-sm:mb-0 max-sm:max-w-none max-sm:rounded-t-2xl sm:my-auto sm:w-[calc(100vw-2rem)] sm:rounded-xl sm:p-6"
	data-testid={testid}
	oncancel={(event) => {
		event.preventDefault();
		close();
	}}
	onkeydown={(event) => {
		// Chromium closes on a second Escape even though `cancel` was prevented.
		if (event.key === 'Escape') {
			event.preventDefault();
			event.stopPropagation();
			close();
		}
	}}
	onclose={() => {
		if (open) dialog?.showModal();
	}}
>
	{#if open}
		<div class="mb-4 flex items-center justify-between gap-3">
			<h2 id={`${testid}-title`} class="panel-title min-w-0 break-words">{title}</h2>
			<Button type="button" variant="ghost" disabled={busy} onclick={close} data-testid={`${testid}-cancel`}>{closeLabel ?? t('common.cancel')}</Button>
		</div>
		{@render children()}
	{/if}
</dialog>
<ConfirmDialog
	open={asking}
	title={t('leave.title')}
	confirmLabel={t('leave.confirm')}
	cancelLabel={t('leave.cancel')}
	destructive
	testid={`${testid}-leave`}
	onconfirm={() => {
		asking = false;
		onclose();
	}}
	oncancel={() => (asking = false)}
>
	<p>{t('leave.text')}</p>
</ConfirmDialog>
