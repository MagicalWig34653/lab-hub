<script lang="ts">
	import FormField from '#lib/components/app/FormField.svelte';
	import { Textarea } from '#lib/components/ui/textarea';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import type { FieldErrors } from './customers';
	import { UNITS } from './documents';
	import { currencySymbol, type ItemForm } from './items';

	/** The fields of an article, on its page and in the window that inserts articles into a document. */
	let { form = $bindable(), errors, readonly = false, currency }: { form: ItemForm; errors: FieldErrors; readonly?: boolean; currency: string } = $props();

	const uid = $props.id();
	const text = (field: string) => (errors[field] ? tx(errors[field]) : undefined);
	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm disabled:opacity-60';
</script>

<div class="space-y-4">
	<FormField id={`${uid}-name`} label={tx('invoice.items.name')} bind:value={form.name} error={text('name')} required {readonly} autocomplete="off" maxlength={200} testid="item-name" />
	<FormField id={`${uid}-sku`} label={tx('invoice.items.sku')} bind:value={form.sku} error={text('sku')} hint={tx('invoice.items.skuHint')} {readonly} autocomplete="off" maxlength={60} testid="item-sku" />
	<div class="text-sm">
		<label class="mb-1 block font-medium" for={`${uid}-description`}>{tx('invoice.items.description')}</label>
		<Textarea id={`${uid}-description`} bind:value={form.description} lines={2} maxlength={2000} {readonly} class={readonly ? 'bg-muted' : ''} aria-invalid={!!errors.description} aria-describedby={`${uid}-description-hint`} data-testid="item-description" />
		<p id={`${uid}-description-hint`} class={[errors.description ? 'text-destructive' : 'text-muted-foreground', 'mt-1 text-xs']}>{text('description') ?? tx('invoice.items.descriptionHint')}</p>
	</div>
	<div class="grid grid-cols-2 items-start gap-4 sm:grid-cols-4">
		<FormField id={`${uid}-price`} label={tx('invoice.items.price', { currency: currencySymbol(currency, i18n.locale) })} bind:value={form.price} error={text('price')} required {readonly} inputmode="decimal" autocomplete="off" testid="item-price" />
		<FormField id={`${uid}-price-type`} label={tx('invoice.items.priceType')}>
			{#snippet children({ id })}
				<select {id} class={selectClass} disabled={readonly} value={form.priceIncludesTax ? 'gross' : 'net'} onchange={(event) => (form.priceIncludesTax = event.currentTarget.value === 'gross')} data-testid="item-price-type">
					<option value="net">{tx('invoice.items.net')}</option>
					<option value="gross">{tx('invoice.items.gross')}</option>
				</select>
			{/snippet}
		</FormField>
		<FormField id={`${uid}-tax`} label={tx('invoice.items.taxRate')} bind:value={form.taxRate} error={text('taxRate')} required {readonly} inputmode="decimal" autocomplete="off" testid="item-tax" />
		<FormField id={`${uid}-unit`} label={tx('invoice.items.unit')} error={text('unit')}>
			{#snippet children({ id, invalid, describedby })}
				<select {id} class={selectClass} bind:value={form.unit} disabled={readonly} aria-invalid={invalid} aria-describedby={describedby} data-testid="item-unit">
					<option value="">{tx('invoice.form.line.noUnit')}</option>
					<!-- a unit stored from elsewhere stays on offer -->
					{#each [...new Set([...UNITS, form.unit])].filter(Boolean) as unit (unit)}<option value={unit}>{unit}</option>{/each}
				</select>
			{/snippet}
		</FormField>
	</div>
	<label class="flex min-h-10 items-center gap-2 text-sm">
		<input type="checkbox" class="size-4" bind:checked={form.active} disabled={readonly} data-testid="item-active" />
		{tx('invoice.items.active')}
	</label>
</div>
