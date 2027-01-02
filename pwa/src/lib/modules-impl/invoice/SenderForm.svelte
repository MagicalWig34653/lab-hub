<script lang="ts">
	import { tick } from 'svelte';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { invoiceMasterApi, type InvoiceSettings } from '#lib/api/client';
	import CountrySelect from '#lib/components/app/CountrySelect.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import FormField from '#lib/components/app/FormField.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Textarea } from '#lib/components/ui/textarea';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import { SENDER_FIELDS, senderForm, senderGaps, senderPatch, senderProblems, stillWrong, type FieldErrors, type SenderField } from './customers';
	import { checkMessage, focusFirstInvalid, notSaved, serverFieldErrors } from './form-errors';

	/** The one form for the sender data: on the page, and in the sheet over a document (`sheet`), there with the cursor in the missing field (`focus`). */
	let {
		tenant,
		settings,
		readonly = false,
		sheet = false,
		focus,
		dirty = $bindable(false),
		busy = $bindable(false),
		onsaved
	}: {
		tenant: string;
		settings: InvoiceSettings;
		readonly?: boolean;
		sheet?: boolean;
		focus?: SenderField;
		dirty?: boolean;
		busy?: boolean;
		onsaved: (saved: InvoiceSettings) => void;
	} = $props();

	// svelte-ignore state_referenced_locally
	let form = $state(senderForm(settings));
	// svelte-ignore state_referenced_locally
	let initial = $state(JSON.stringify(senderForm(settings)));
	// svelte-ignore state_referenced_locally
	let requireEInvoice = $state(settings.require_einvoice);
	$effect(() => {
		dirty = !readonly && (JSON.stringify(form) !== initial || requireEInvoice !== settings.require_einvoice);
	});

	let errors = $state<FieldErrors>({});
	let failure = $state<string | null>(null);
	let element = $state<HTMLFormElement | null>(null);
	const text = (field: SenderField) => (errors[field] ? tx(errors[field]) : undefined);
	const message = $derived(failure ?? checkMessage(errors));
	// what is stored counts, not what was only typed
	const gaps = $derived(settings.configured ? senderGaps(settings) : []);

	$effect(() => {
		if (focus) void tick().then(() => element?.querySelector<HTMLElement>(`[data-testid="sender-${focus!.replaceAll('_', '-')}"]`)?.focus());
	});

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (readonly || busy) return;
		failure = null;
		errors = senderProblems(form);
		if (Object.keys(errors).length > 0) return void focusFirstInvalid(element);
		busy = true;
		try {
			const saved = await invoiceMasterApi.updateSettings(tenant, {
				...senderPatch($state.snapshot(form), settings),
				...(requireEInvoice === settings.require_einvoice ? {} : { require_einvoice: requireEInvoice })
			});
			form = senderForm(saved);
			requireEInvoice = saved.require_einvoice;
			initial = JSON.stringify(senderForm(saved));
			dirty = false;
			onsaved(saved);
		} catch (e) {
			errors = serverFieldErrors(e, Object.fromEntries(SENDER_FIELDS.map((k) => [k, k]))) ?? {};
			if (Object.keys(errors).length > 0) void focusFirstInvalid(element);
			else {
				failure = notSaved(e);
				element?.scrollIntoView({ block: 'start' });
			}
		} finally {
			busy = false;
		}
	}

	const uid = $props.id();
	const field = (key: SenderField) => ({ id: `${uid}-${key}`, readonly, testid: `sender-${key.replaceAll('_', '-')}` });
	const card = $derived(sheet ? 'space-y-4 border-t pt-4 first:border-t-0 first:pt-0' : 'panel space-y-4');

	const currencyNames = $derived(new Intl.DisplayNames([i18n.locale], { type: 'currency' }));
	const currencies = $derived([...new Set(['EUR', 'CHF', 'GBP', 'USD', 'DKK', 'NOK', 'SEK', 'PLN', 'CZK', settings.currency])]);
</script>

<form bind:this={element} class="scroll-mt-24" onsubmit={save} oninput={() => (errors = stillWrong(errors, senderProblems(form)))} novalidate data-testid="sender-form">
	<ErrorBanner {message} />
	{#if readonly}
		<p class="text-muted-foreground mb-4 text-sm" data-testid="sender-readonly">{tx('invoice.sender.readonly')}</p>
	{/if}
	{#if gaps.length > 0 && !message}
		<p class="bg-warning text-warning-foreground mb-5 flex items-start gap-2 rounded-lg px-3 py-2.5 text-sm" data-testid="sender-gaps">
			<TriangleAlert class="mt-0.5 size-4 shrink-0" aria-hidden="true" />
			<span><strong>{tx('invoice.sender.missing')}</strong> {gaps.map((g) => tx(`invoice.sender.gap.${g}`)).join(', ')}</span>
		</p>
	{/if}

	<div class={sheet ? 'space-y-5' : 'grid items-start gap-5 md:grid-cols-2 min-[73.75rem]:grid-cols-3'}>
		<div class="space-y-5">
			<section class={card} aria-labelledby={`${uid}-company`}>
				<h2 id={`${uid}-company`} class="panel-title">{tx('invoice.sender.company')}</h2>
				<FormField {...field('sender_name')} label={tx('invoice.sender.name')} bind:value={form.sender_name} error={text('sender_name')} required autocomplete="organization" />
				<FormField {...field('sender_addition')} label={tx('invoice.sender.addition')} hint={tx('invoice.sender.additionHint')} bind:value={form.sender_addition} error={text('sender_addition')} autocomplete="off" />
				<FormField {...field('street')} label={tx('invoice.field.street')} bind:value={form.street} error={text('street')} autocomplete="street-address" />
				<div class="grid grid-cols-[2fr_3fr] gap-3">
					<FormField {...field('postal_code')} label={tx('invoice.field.postalCode')} bind:value={form.postal_code} error={text('postal_code')} autocomplete="postal-code" />
					<FormField {...field('city')} label={tx('invoice.field.city')} bind:value={form.city} error={text('city')} autocomplete="address-level2" />
				</div>
				<FormField id={`${uid}-country`} label={tx('invoice.field.country')} error={text('country')}>
					{#snippet children({ id, invalid, describedby })}
						<CountrySelect {id} bind:value={form.country} disabled={readonly} {invalid} {describedby} testid="sender-country" />
					{/snippet}
				</FormField>
			</section>
			<section class={card} aria-labelledby={`${uid}-tax`}>
				<h2 id={`${uid}-tax`} class="panel-title">{tx('invoice.sender.tax')}</h2>
				<FormField {...field('tax_number')} label={tx('invoice.sender.taxNumber')} bind:value={form.tax_number} error={text('tax_number')} autocomplete="off" />
				<FormField {...field('vat_id')} label={tx('invoice.field.vatId')} hint={tx('invoice.sender.vatHint')} bind:value={form.vat_id} error={text('vat_id')} autocomplete="off" spellcheck={false} />
				{#if !sheet}
					<div class="border-t pt-2 text-sm" data-testid="sender-einvoice">
						<label class="flex items-start gap-2 py-2 font-medium">
							<input type="checkbox" class="mt-1" bind:checked={requireEInvoice} disabled={readonly} aria-describedby={`${uid}-einvoice-hint`} />
							{tx('invoice.sender.einvoice')}
						</label>
						<p id={`${uid}-einvoice-hint`} class="text-muted-foreground">{tx('invoice.sender.einvoiceHint')}</p>
						{#if !requireEInvoice}<p class="mt-1.5" data-testid="sender-einvoice-off">{tx('invoice.sender.einvoiceOff')}</p>{/if}
					</div>
				{/if}
			</section>
		</div>
		<!-- tablet: two columns; from 1180 px the wrapper dissolves into columns two and three -->
		<div class={sheet ? 'space-y-5' : 'space-y-5 min-[73.75rem]:contents'}>
			<div class="space-y-5">
				<section class={card} aria-labelledby={`${uid}-contact`}>
					<h2 id={`${uid}-contact`} class="panel-title">{tx('invoice.sender.contact')}</h2>
					<FormField {...field('email')} label={tx('invoice.field.email')} bind:value={form.email} error={text('email')} type="email" autocomplete="email" />
					<FormField {...field('phone')} label={tx('invoice.sender.phone')} bind:value={form.phone} error={text('phone')} type="tel" autocomplete="tel" />
					<FormField {...field('mobile')} label={tx('invoice.sender.mobile')} bind:value={form.mobile} error={text('mobile')} type="tel" autocomplete="off" />
					<FormField {...field('fax')} label={tx('invoice.sender.fax')} bind:value={form.fax} error={text('fax')} type="tel" autocomplete="off" />
					<FormField {...field('website')} label={tx('invoice.sender.website')} bind:value={form.website} error={text('website')} inputmode="url" autocomplete="url" autocapitalize="none" spellcheck={false} />
				</section>
				<details class="group {sheet ? 'border-t pt-4' : 'panel'}" data-testid="sender-more">
					<summary class="focus-visible:ring-ring/50 -m-1 flex min-h-10 cursor-pointer list-none items-center justify-between gap-2 rounded-md p-1 text-sm font-medium focus-visible:ring-3 [&::-webkit-details-marker]:hidden">
						{tx('invoice.sender.more')}<ChevronDown class="size-4 shrink-0 transition-transform group-open:rotate-180" aria-hidden="true" />
					</summary>
					<div class="mt-4 space-y-4">
						<FormField id={`${uid}-currency`} label={tx('invoice.sender.currency')} error={text('currency')}>
							{#snippet children({ id, invalid, describedby })}
								<select {id} bind:value={form.currency} disabled={readonly} aria-invalid={invalid} aria-describedby={describedby} class="border-input bg-background disabled:bg-muted! h-10 w-full rounded-lg border px-2.5 text-sm disabled:opacity-100" data-testid="sender-currency">
									{#each currencies as code (code)}<option value={code}>{currencyNames.of(code)} ({code})</option>{/each}
								</select>
							{/snippet}
						</FormField>
						<FormField {...field('abbreviation')} label={tx('invoice.sender.abbreviation')} hint={tx('invoice.sender.abbreviationHint')} bind:value={form.abbreviation} error={text('abbreviation')} autocomplete="off" spellcheck={false} />
					</div>
				</details>
			</div>
			<div class="space-y-5">
				<section class={card} aria-labelledby={`${uid}-bank`}>
					<h2 id={`${uid}-bank`} class="panel-title">{tx('invoice.sender.bank')}</h2>
					<FormField {...field('bank_name')} label={tx('invoice.sender.bankName')} bind:value={form.bank_name} error={text('bank_name')} autocomplete="off" />
					<FormField {...field('iban')} label={tx('invoice.sender.iban')} bind:value={form.iban} error={text('iban')} autocomplete="off" autocapitalize="characters" spellcheck={false} />
					<FormField {...field('bic')} label={tx('invoice.sender.bic')} bind:value={form.bic} error={text('bic')} autocomplete="off" autocapitalize="characters" spellcheck={false} />
				</section>
				<section class={card} aria-labelledby={`${uid}-terms`}>
					<h2 id={`${uid}-terms`} class="panel-title">{tx('invoice.sender.terms')}</h2>
					<FormField {...field('payment_term_days')} label={tx('invoice.sender.termDays')} hint={tx('invoice.sender.termDaysHint')} bind:value={form.payment_term_days} error={text('payment_term_days')} inputmode="numeric" autocomplete="off" />
					{#each [['header_text', 'headerText'], ['footer_text', 'footerText']] as const as [key, name] (key)}
						{@const { id, testid } = field(key)}
						<FormField {id} {testid} label={tx(`invoice.form.${name}`)} hint={tx(`invoice.sender.${name}Hint`)} error={text(key)}>
							{#snippet children({ id, invalid, describedby })}
								<Textarea {id} bind:value={form[key]} lines={3} maxlength={2000} {readonly} class={readonly ? 'bg-muted' : ''} aria-invalid={invalid} aria-describedby={describedby} data-testid={testid} />
							{/snippet}
						</FormField>
					{/each}
				</section>
				{#if !readonly}
					<Button type="submit" class="max-sm:w-full" working={busy} failed={!!message} disabled={busy} data-testid="sender-save">{tx('invoice.sender.save')}</Button>
				{/if}
			</div>
		</div>
	</div>
</form>
