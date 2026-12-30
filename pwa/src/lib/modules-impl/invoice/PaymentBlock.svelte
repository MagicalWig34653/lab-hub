<script lang="ts">
	import { ApiError, invoiceApi, type InvoiceBalance } from '#lib/api/client';
	import { isUnclear } from '#lib/api/create-once';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import FormField from '#lib/components/app/FormField.svelte';
	import Sheet from '#lib/components/app/Sheet.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDate, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { fromCents, paymentEffect, paymentState, toCents, todayIso } from './documents';
	import { notSaved } from './form-errors';

	/** What is still open on a final invoice, its payments and credit notes; enter a payment and take one back (card 87A186A3). */
	let { tenant, balance = $bindable() }: { tenant: string; balance: InvoiceBalance } = $props();

	const METHODS = ['bank_transfer', 'cash', 'card', 'direct_debit', 'other'] as const;
	const money = (value: string) => formatMoney(value, balance.currency, i18n.locale);
	const day = (value: string) => formatDate(value, i18n.locale);
	const entryText = (entry: InvoiceBalance['allocations'][number]) => tx('invoice.pay.entry', { date: day(entry.paid_on), method: tx(`invoice.pay.method.${entry.method}`) });
	const uid = $props.id();

	const payState = $derived(paymentState(balance));
	const mayWrite = $derived(workspace.can('invoice.payment.write'));
	/** What is left after payments and credit notes. */
	const open = $derived(balance.total_balance);
	const hasEntries = $derived(balance.allocations.length > 0 || balance.credit_notes.length > 0);
	let said = $state<string | null>(null);

	// ---- enter a payment ----
	let entering = $state(false);
	let amount = $state('');
	let paidOn = $state('');
	let method = $state<(typeof METHODS)[number]>('bank_transfer');
	let initial = $state('');
	let busy = $state(false);
	let failure = $state<string | null>(null);
	let submitted = $state(false);
	/** One key per payment: a repeated save after a lost answer stays one payment. */
	let key = '';
	/** Sent, but no answer came: nobody knows whether it was booked. Until that is settled only this very payment can be sent again. */
	let unclear = $state(false);
	const effect = $derived(paymentEffect(amount, open));
	const dateValid = $derived(/^\d{4}-\d{2}-\d{2}$/.test(paidOn));
	const sendable = $derived(!!effect && effect.rest >= 0 && dateValid);
	const typed = $derived(JSON.stringify([amount, paidOn, method]));

	function start() {
		said = null;
		entering = true;
		if (unclear) return;
		amount = open.replace('.', ',');
		paidOn = todayIso();
		method = 'bank_transfer';
		initial = JSON.stringify([amount, paidOn, method]);
		key = crypto.randomUUID();
		failure = null;
		submitted = false;
	}
	/** Closed with an open question: the payments of the server answer it. Without a connection it stays open. */
	async function close() {
		if (unclear) {
			busy = true;
			if (await refresh()) {
				unclear = false;
				said = tx('invoice.pay.checked');
			}
			busy = false;
		}
		entering = false;
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		submitted = true;
		if (busy || !sendable) return;
		busy = true;
		failure = null;
		try {
			balance = await invoiceApi.recordPayment(tenant, balance.document_id, { amount: effect!.amount, paid_on: paidOn, method }, key);
			unclear = false;
			entering = false;
			said = tx('invoice.pay.saved');
		} catch (e) {
			unclear = isUnclear(e);
			// answered, so nothing was stored: the next try is a new one
			if (!unclear) key = crypto.randomUUID();
			if (unclear) failure = tx('invoice.pay.unclear');
			else if (e instanceof ApiError && e.fieldErrors.some((f) => f.code === 'exceeds_open_amount')) {
				failure = tx('invoice.pay.changed');
				await refresh();
			} else failure = notSaved(e);
		} finally {
			busy = false;
		}
	}
	async function refresh() {
		try {
			balance = await invoiceApi.balance(tenant, balance.document_id);
			return true;
		} catch {
			return false; // the message above already says what went wrong
		}
	}

	// ---- take a payment back ----
	let taking = $state<InvoiceBalance['allocations'][number] | null>(null);
	let takeBusy = $state(false);
	let takeError = $state<string | null>(null);
	async function takeBack() {
		takeBusy = true;
		takeError = null;
		try {
			balance = await invoiceApi.takeBackPayment(tenant, balance.document_id, taking!.payment_id);
			taking = null;
			said = tx('invoice.pay.taken');
		} catch (e) {
			// gone already: an earlier try whose answer got lost, or somebody else took it back
			if (e instanceof ApiError && e.status === 404 && (await refresh())) {
				taking = null;
				said = tx('invoice.pay.taken');
			} else takeError = isUnclear(e) ? tx('invoice.pay.takeUnclear') : errorMessage(e);
		} finally {
			takeBusy = false;
		}
	}
</script>

<section class="panel space-y-4" aria-labelledby={`${uid}-title`} data-testid="invoice-payments">
	<h2 id={`${uid}-title`} class="sr-only">{tx('invoice.pay.title')}</h2>
	<div class="flex flex-wrap items-end justify-between gap-x-4 gap-y-3">
		<div aria-live="polite">
			{#if payState === 'settled' || payState === 'credited'}
				<p class="text-xl font-semibold" data-testid="invoice-open-amount">{tx(`invoice.pay.${payState}`)}</p>
			{:else}
				<p class="text-muted-foreground text-sm">{tx(payState === 'overpaid' ? 'invoice.pay.overpaid' : 'invoice.pay.open')}</p>
				<p class="text-3xl font-semibold tabular-nums" data-testid="invoice-open-amount">{money(open.replace('-', ''))}</p>
			{/if}
		</div>
		{#if mayWrite && toCents(open) > 0}
			<Button type="button" class="max-sm:w-full" onclick={start} data-testid="invoice-pay-add">{tx('invoice.pay.add')}</Button>
		{:else if !mayWrite && toCents(open) > 0}
			<p class="text-muted-foreground text-sm" data-testid="invoice-pay-who">{tx('invoice.pay.who')}</p>
		{/if}
	</div>
	{#if said}<p role="status" class="text-sm font-medium" data-testid="invoice-pay-said">{said}</p>{/if}
	{#if hasEntries}
		<ul class="divide-y border-t text-sm" data-testid="invoice-pay-entries">
			{#each balance.allocations as entry (entry.id)}
				<li class="flex min-h-12 flex-wrap items-center gap-x-3 gap-y-1 py-2" data-testid="invoice-pay-entry">
					<!-- no shrinking below the words: on a narrow phone the amount and the button move to the next line -->
					<span class="grow">{entryText(entry)}</span>
					<span class="tabular-nums">{money(entry.amount)}</span>
					{#if mayWrite}
						<Button
							type="button"
							variant="outline"
							class="ml-auto"
							aria-label={tx('invoice.pay.takeBackLabel', { date: day(entry.paid_on), amount: money(entry.amount) })}
							onclick={() => {
								takeError = null;
								said = null;
								taking = entry;
							}}
							data-testid="invoice-pay-take-back">{tx('invoice.pay.takeBack')}</Button
						>
					{/if}
				</li>
			{/each}
			{#each balance.credit_notes as note (note.id)}
				<li class="flex min-h-12 items-center gap-3 py-2" data-testid="invoice-pay-credit">
					<a class="text-ui-accent-ink min-w-0 flex-1 underline-offset-2 hover:underline" href={`/invoice/${note.id}`}>{tx('invoice.pay.creditNote', { number: note.number })}</a>
					<span class="tabular-nums">{money(note.gross_total.replace('-', ''))}</span>
				</li>
			{/each}
		</ul>
	{/if}
</section>

<Sheet open={entering} title={tx('invoice.pay.add')} dirty={entering && !unclear && typed !== initial} {busy} testid="payment-sheet" onclose={close}>
	<form class="space-y-4" onsubmit={save} novalidate data-testid="payment-form">
		<ErrorBanner message={failure} />
		<fieldset class="space-y-4" disabled={unclear}>
			<div>
				<FormField
					id={`${uid}-amount`}
					label={tx('invoice.pay.amount', { currency: balance.currency === 'EUR' ? '€' : balance.currency })}
					bind:value={amount}
					inputmode="decimal"
					autocomplete="off"
					error={submitted && !effect ? tx('invoice.pay.enterAmount') : undefined}
					testid="payment-amount"
				/>
				<p class="mt-1 text-sm {effect && effect.rest < 0 ? 'text-destructive font-medium' : 'text-muted-foreground'}" role="status" data-testid="payment-effect">
					{#if !effect}
						{#if !submitted}{tx('invoice.pay.enterAmount')}{/if}
					{:else if effect.rest < 0}
						{tx('invoice.pay.tooMuch', { amount: money(fromCents(-effect.rest)) })}
					{:else if effect.rest === 0}
						{tx('invoice.pay.done')}
					{:else}
						{tx('invoice.pay.rest', { amount: money(fromCents(effect.rest)) })}
					{/if}
				</p>
			</div>
			<FormField id={`${uid}-date`} label={tx('invoice.pay.date')} error={submitted && !dateValid ? tx('invoice.pay.dateMissing') : undefined}>
				{#snippet children({ id, invalid, describedby })}
					<Input {id} type="date" bind:value={paidOn} aria-invalid={invalid} aria-describedby={describedby} data-testid="payment-date" />
				{/snippet}
			</FormField>
			<FormField id={`${uid}-method`} label={tx('invoice.pay.method')}>
				{#snippet children({ id })}
					<select {id} bind:value={method} class="border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm disabled:opacity-50" data-testid="payment-method">
						{#each METHODS as m (m)}<option value={m}>{tx(`invoice.pay.method.${m}`)}</option>{/each}
					</select>
				{/snippet}
			</FormField>
		</fieldset>
		<Button type="submit" class="max-sm:w-full" working={busy} failed={!!failure} disabled={busy || !effect || effect.rest < 0} data-testid="payment-save">{tx(unclear ? 'invoice.pay.saveAgain' : 'invoice.pay.save')}</Button>
	</form>
</Sheet>

<ConfirmDialog
	open={taking !== null}
	title={tx('invoice.pay.takeBackTitle')}
	confirmLabel={tx('invoice.pay.takeBack')}
	busy={takeBusy}
	error={takeError}
	destructive
	testid="payment-take-back"
	onconfirm={takeBack}
	oncancel={() => (taking = null)}
>
	{#if taking}<p>{tx('invoice.pay.takeBackText', { date: day(taking.paid_on), amount: money(taking.amount) })}</p>{/if}
</ConfirmDialog>
