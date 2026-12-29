<script lang="ts">
	import { invoiceMasterApi, type InvoiceTakeoverReport } from '#lib/api/client';
	import FormField from '#lib/components/app/FormField.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { fieldLabel, MAX_BYTES, noteGroups, readTakeoverFile, type TakeoverFile } from './takeover';

	/** Page "Kunden übernehmen": choose the file, look at the preview of the server, take over. Repeating it adds only what is new. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;
	const SHOWN = 50;

	let input = $state<HTMLInputElement>();
	let file = $state.raw<TakeoverFile | null>(null);
	let fileName = $state('');
	let taxRate = $state('');
	/** The file has articles without a tax rate; stays true after one was chosen. */
	let asksTax = $state(false);
	let report = $state.raw<InvoiceTakeoverReport | null>(null);
	let busy = $state<'preview' | 'take' | null>(null);
	let error = $state<{ text: string; retry: boolean } | null>(null);
	let doneTitle = $state<HTMLElement>();

	const done = $derived(report?.dry_run === false);
	const anything = $derived(!!report && report.customers.created + report.customers.linked + report.items.created + report.items.linked > 0);

	async function pick() {
		const chosen = input?.files?.[0];
		if (!chosen) return;
		[file, report, error, asksTax, taxRate, fileName] = [null, null, null, false, '', chosen.name];
		if (chosen.size > MAX_BYTES) error = { text: tx('invoice.takeover.tooLarge'), retry: false };
		else {
			const read = readTakeoverFile(await chosen.text().catch(() => ''));
			if (typeof read === 'string') error = { text: tx(read === 'empty' ? 'invoice.takeover.emptyFile' : 'invoice.takeover.foreign'), retry: false };
			else {
				file = read;
				await send(true);
			}
		}
		// the same file can be chosen again after a correction
		if (input) input.value = '';
	}

	async function send(dryRun: boolean) {
		if (!file || busy) return;
		busy = dryRun ? 'preview' : 'take';
		error = null;
		try {
			report = await invoiceMasterApi.takeOver(tenantId, { ...file, dry_run: dryRun, ...(taxRate ? { default_tax_rate: taxRate } : {}) });
			if (dryRun && report.notes.some((n) => n.code === 'tax_rate_missing')) asksTax = true;
		} catch (e) {
			if (dryRun) report = null;
			error = { text: `${tx(dryRun ? 'invoice.takeover.failed' : 'invoice.takeover.takeFailed')} ${errorMessage(e)}`, retry: dryRun };
		} finally {
			busy = null;
		}
	}
	$effect(() => {
		if (done) doneTitle?.focus();
	});
</script>

<PageHeader title={tx('invoice.takeover.title')} lead={tx('invoice.takeover.lead')} testid="takeover-title">
	{#snippet actions()}
		{#if !done}<Button href="/invoice/customers" variant="outline" data-testid="takeover-back">{tx('invoice.customers.toList')}</Button>{/if}
	{/snippet}
</PageHeader>

<input bind:this={input} type="file" hidden accept=".json,application/json" onchange={pick} data-testid="takeover-file" />

{#snippet counts(kind: 'customers' | 'items')}
	{@const c = report![kind]}
	{@const parts = (['created', 'linked', 'present', 'rejected'] as const).filter((k) => c[k] > 0)}
	<div class="grid gap-x-4 gap-y-1 border-t py-3 text-sm first:border-t-0 sm:grid-cols-[12rem_1fr]" data-testid={`takeover-${kind}`}>
		<dt class="font-semibold">{tx(`invoice.takeover.${kind}`)}</dt>
		<dd class="flex flex-wrap gap-x-4 gap-y-1">
			{#each parts as part (part)}
				<span><strong class="tabular-nums">{c[part]}</strong> {tx(`invoice.takeover.${part}`)}</span>
			{:else}
				<span class="text-muted-foreground">{tx('invoice.takeover.none')}</span>
			{/each}
		</dd>
	</div>
{/snippet}

<div class="max-w-2xl space-y-4">
	{#if error}
		<div role="alert" class="panel space-y-3" data-testid="takeover-error">
			<p class="text-destructive text-sm">{error.text}</p>
			{#if error.retry}<Button type="button" variant="outline" onclick={() => send(true)} data-testid="takeover-retry">{tx('invoice.takeover.again')}</Button>{/if}
		</div>
	{/if}

	{#if !report}
		<section class="panel space-y-3" aria-labelledby="takeover-choose-title">
			<h2 id="takeover-choose-title" class="panel-title">{tx('invoice.takeover.choose.title')}</h2>
			<p class="text-muted-foreground text-sm">{tx('invoice.takeover.choose.text')}</p>
			{#if fileName}<p class="text-sm break-all">{fileName}</p>{/if}
			<Button type="button" class="max-sm:w-full" disabled={busy !== null} onclick={() => input?.click()} data-testid="takeover-choose">
				{tx(busy ? 'invoice.takeover.reading' : fileName ? 'invoice.takeover.chooseOther' : 'invoice.takeover.choose')}
			</Button>
			{#if busy}<p class="sr-only" role="status">{tx('invoice.takeover.reading')}</p>{/if}
		</section>
	{:else}
		<section class="panel space-y-4" aria-labelledby="takeover-report-title" aria-busy={busy !== null} data-testid={done ? 'takeover-done' : 'takeover-preview'}>
			<div>
				<h2 id="takeover-report-title" class="panel-title outline-none" tabindex="-1" bind:this={doneTitle}>{tx(done ? 'invoice.takeover.done.title' : 'invoice.takeover.preview.title')}</h2>
				{#if !done}<p class="text-muted-foreground text-sm">{tx('invoice.takeover.preview.text')} <span class="break-all">{fileName}</span></p>{/if}
			</div>
			<dl>{@render counts('customers')}{@render counts('items')}</dl>

			{#if asksTax && !done}
				<div class="max-w-sm">
					<FormField id="takeover-tax" label={tx('invoice.takeover.tax')} hint={tx('invoice.takeover.tax.hint')}>
						{#snippet children({ id, describedby })}
							<select {id} class="border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm" aria-describedby={describedby} disabled={busy !== null} bind:value={taxRate} onchange={() => send(true)} data-testid="takeover-tax">
								<option value="">{tx('invoice.takeover.tax.none')}</option>
								{#each ['19', '7', '0'] as rate (rate)}<option value={rate}>{tx('invoice.takeover.tax.rate', { rate })}</option>{/each}
							</select>
						{/snippet}
					</FormField>
				</div>
			{/if}

			{#each noteGroups(report.notes) as group (group.code)}
				<details class="rounded-lg border p-3 text-sm" open={group.code === 'rejected'} data-testid={`takeover-note-${group.code}`}>
					<summary class="cursor-pointer font-medium">{tx(`invoice.takeover.note.${group.code}`, { count: group.notes.length })}</summary>
					<p class="text-muted-foreground mt-2">{tx(`invoice.takeover.note.${group.code}.text`)}</p>
					<ul class="mt-2 space-y-1">
						{#each group.notes.slice(0, SHOWN) as note, i (i)}
							{@const name = note.name || tx('invoice.takeover.noName')}
							{@const field = fieldLabel(note.field)}
							<li class="break-words">{field ? tx('invoice.takeover.note.entry', { name, field: tx(field) }) : name}</li>
						{/each}
						{#if group.notes.length > SHOWN}<li class="text-muted-foreground">{tx('invoice.takeover.note.more', { count: group.notes.length - SHOWN })}</li>{/if}
					</ul>
				</details>
			{/each}

			{#if done}
				{#if report.items.created + report.items.linked > 0}<p class="text-sm">{tx('invoice.takeover.done.items')}</p>{/if}
				<p class="text-muted-foreground text-sm">{tx('invoice.takeover.done.text')}</p>
				<Button href="/invoice/customers" class="max-sm:w-full" data-testid="takeover-to-customers">{tx('invoice.customers.toList')}</Button>
			{:else}
				{#if !anything}<p class="text-sm" role="status" data-testid="takeover-nothing">{tx('invoice.takeover.nothingNew')}</p>{/if}
				<div class="flex flex-wrap gap-2">
					{#if anything}
						<Button type="button" class="max-sm:w-full" disabled={busy !== null} onclick={() => send(false)} data-testid="takeover-take">{tx(busy === 'take' ? 'invoice.takeover.taking' : 'invoice.takeover.take')}</Button>
					{/if}
					<Button type="button" variant="outline" class="max-sm:w-full" disabled={busy !== null} onclick={() => input?.click()} data-testid="takeover-choose">{tx('invoice.takeover.chooseOther')}</Button>
				</div>
			{/if}
		</section>
	{/if}
</div>
