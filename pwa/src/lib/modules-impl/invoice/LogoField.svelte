<script lang="ts" module>
	/** A picture chosen on this device and not stored yet. */
	export interface ChosenPicture { file: File; url: string }
</script>

<script lang="ts">
	import { onDestroy, tick } from 'svelte';
	import { ApiError, invoiceLayoutApi } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { tx } from '#lib/i18n/index.svelte';
	import { layoutProblem, logoProblem } from './layouts';

	/**
	 * The logo of a layout: choose, replace, take out. The same for the standard layout and for imported ones. Nothing is stored before the page calls `store`.
	 * `value`: `undefined` unchanged, `null` taken out.
	 */
	let { tenant, stored, place = true, canManage, busy, none, value = $bindable(), picture = $bindable(null), failed = $bindable(false) }: {
		tenant: string; stored: string | null; place?: boolean; canManage: boolean; busy: boolean; none: string; value: string | null | undefined; picture?: ChosenPicture | null; failed?: boolean;
	} = $props();

	let input = $state<HTMLInputElement | null>(null);
	let error = $state<string | null>(null);
	let errorText = $state<HTMLElement | null>(null);
	const status = $derived(!place ? 'noPlace' : picture ? 'new' : value === null ? 'removed' : stored ? 'set' : 'none');

	export function clear() {
		if (picture) URL.revokeObjectURL(picture.url);
		picture = null;
		error = null;
		failed = false;
	}
	onDestroy(() => picture && URL.revokeObjectURL(picture.url));

	function choose() {
		const file = input?.files?.[0];
		if (input) input.value = '';
		if (!file) return;
		const problem = logoProblem(file);
		if (problem) return void (error = tx(problem));
		clear();
		picture = { file, url: URL.createObjectURL(file) };
		value = undefined;
	}

	/** Stores the chosen picture and returns what the layout should carry; `false`: refused, the reason is shown here. */
	export async function store(): Promise<string | null | undefined | false> {
		if (!picture) return value;
		try {
			return (await invoiceLayoutApi.uploadLogo(tenant, picture.file)).sha256;
		} catch (e) {
			error = e instanceof ApiError && e.status === 413 ? tx('invoice.layouts.problem.logoSize') : layoutProblem(e);
			failed = true;
			await tick();
			errorText?.focus();
			return false;
		}
	}
</script>

<section class="panel space-y-3" aria-labelledby="layout-logo-title">
	<h2 id="layout-logo-title" class="panel-title">{tx('invoice.layouts.logo')}</h2>
	{#if picture}
		<!-- white like the paper it is printed on -->
		<div class="rounded-lg border bg-white p-3"><img src={picture.url} alt={tx('invoice.layouts.logo.new')} class="mx-auto max-h-32 max-w-full object-contain" data-testid="layout-logo-image" /></div>
	{/if}
	<p class="text-sm" data-testid="layout-logo-state">{status === 'none' ? none : tx(`invoice.layouts.logo.${status}`)}</p>
	{#if canManage && place}
		<input bind:this={input} type="file" accept="image/png,image/jpeg" class="hidden" onchange={choose} data-testid="layout-logo-file" />
		<div class="flex flex-wrap gap-2">
			<Button type="button" variant="outline" disabled={busy} onclick={() => input?.click()} data-testid="layout-logo-choose">{tx(status === 'none' ? 'invoice.layouts.logo.choose' : 'invoice.layouts.logo.change')}</Button>
			{#if status === 'new'}
				<Button type="button" variant="ghost" disabled={busy} onclick={() => { clear(); value = undefined; }} data-testid="layout-logo-discard">{tx('invoice.layouts.logo.discard')}</Button>
			{:else if status === 'set'}
				<Button type="button" variant="ghost" disabled={busy} onclick={() => (value = null)} data-testid="layout-logo-remove">{tx('invoice.layouts.logo.remove')}</Button>
			{:else if status === 'removed'}
				<Button type="button" variant="ghost" disabled={busy} onclick={() => (value = undefined)} data-testid="layout-logo-undo">{tx('invoice.layouts.logo.undo')}</Button>
			{/if}
		</div>
		<p class="text-muted-foreground text-xs">{tx('invoice.layouts.logo.hint')}</p>
		{#if error}<p bind:this={errorText} tabindex="-1" role="alert" class="text-destructive text-sm outline-none" data-testid="layout-logo-error">{error}</p>{/if}
	{/if}
</section>
