<script lang="ts">
	import { ApiError, dmsApi, type DmsEInvoice } from '#lib/api/client';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import { formatBytes, formatDate, formatDecimal, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { canOpen, meansKey, taxKey, typeKey, unitText } from './einvoice';
	import { FACT_LABEL, factValue } from './overview';

	/** Readable view of an electronic invoice (card 72A50AE1). Everything comes from the sender and is inserted as text, never as markup or link. */
	let { tenant, documentId, canDownload }: { tenant: string; documentId: string; canDownload: boolean } = $props();

	const LINES = 100;
	type Invoice = DmsEInvoice['invoice'];

	let data = $state<DmsEInvoice | null>(null);
	let error = $state<string | null>(null);
	let all = $state(false);

	async function load() {
		error = null;
		try {
			data = await dmsApi.einvoice(tenant, documentId);
		} catch (e) {
			error = e instanceof ApiError && e.status === 404 ? tx('dms.einvoice.gone') : errorMessage(e);
		}
	}
	void load();

	const invoice = $derived(data?.invoice);
	const lines = $derived(all ? (invoice?.lines ?? []) : (invoice?.lines ?? []).slice(0, LINES));
	const money = (v: string | undefined) => formatMoney(v, invoice?.currency, i18n.locale);
	const date = (v: string | undefined) => formatDate(v, i18n.locale);
	const fact = (field: string, v: string) => factValue(field, v, invoice?.currency, i18n.locale, tx);
	const iban = (v: string) => factValue('iban', v, null, i18n.locale, tx);
	const period = (from?: string, to?: string) => (from && to ? tx('dms.einvoice.periodValue', { from: date(from), to: date(to) }) : date(from ?? to));

	function head(v: Invoice): [string, string][] {
		const rows: [string, string | undefined][] = [
			[tx('dms.einvoice.number'), v.number],
			[tx('dms.einvoice.date'), date(v.issue_date)],
			[tx('dms.einvoice.due'), date(v.due_date)],
			[tx('dms.einvoice.delivery'), date(v.delivery_date)],
			[tx('dms.einvoice.period'), period(v.period_start, v.period_end)],
			[tx('dms.einvoice.buyerReference'), v.buyer_reference],
			...v.references.map((r): [string, string] => [tx(`dms.einvoice.ref.${r.kind}`), r.id]),
			[tx('dms.einvoice.format'), v.profile]
		];
		return rows.filter((r): r is [string, string] => Boolean(r[1]));
	}

	function party(p: Invoice['seller']): string[] {
		return [
			p.trading_name !== p.name ? p.trading_name : undefined,
			...p.street,
			[p.postal_code, p.city].filter(Boolean).join(' '),
			p.country && p.country !== 'DE' ? p.country : undefined,
			p.vat_id && tx('dms.einvoice.vatId', { value: p.vat_id }),
			p.tax_number && tx('dms.einvoice.taxNumber', { value: p.tax_number }),
			p.customer_number && tx('dms.einvoice.customerNumber', { value: p.customer_number }),
			p.contact_name,
			p.phone,
			p.email
		].filter((x): x is string => Boolean(x));
	}

	function quantity(l: Invoice['lines'][number]): string {
		const q = formatDecimal(l.quantity, i18n.locale);
		const unit = unitText(l.unit, tx);
		if (!l.unit_price) return `${q} ${unit}`.trim();
		// A unit price may have more than two decimals: shown exactly.
		const price = `${formatDecimal(l.unit_price, i18n.locale)} ${invoice?.currency ?? ''}`.trim();
		if (l.price_quantity && Number(l.price_quantity) !== 1) return tx('dms.einvoice.eachPer', { quantity: q, unit, price, base: formatDecimal(l.price_quantity, i18n.locale) });
		return tx('dms.einvoice.each', { quantity: q, unit, price });
	}

	function tax(row: Invoice['taxes'][number]): string {
		const key = taxKey(row.category);
		return key ? tx(key) : tx('dms.einvoice.taxOf', { percent: formatDecimal(row.percent, i18n.locale) || '0', basis: money(row.basis) });
	}

	function totals(v: Invoice): [string, string][] {
		const rows: [string, string | undefined][] = [
			[tx('dms.einvoice.linesTotal'), v.allowances.length > 0 ? v.lines_total : undefined],
			...v.allowances.map((a): [string, string | undefined] => [a.reason || tx(a.charge ? 'dms.einvoice.charge' : 'dms.einvoice.allowance'), a.amount && (a.charge ? a.amount : `-${a.amount}`)]),
			[tx('dms.einvoice.net'), v.net],
			...v.taxes.map((t): [string, string | undefined] => [tax(t), t.amount]),
			[tx('dms.einvoice.gross'), v.gross],
			[tx('dms.einvoice.prepaid'), v.prepaid && Number(v.prepaid) !== 0 ? `-${v.prepaid}` : undefined],
			[tx('dms.einvoice.rounding'), v.rounding && Number(v.rounding) !== 0 ? v.rounding : undefined]
		];
		return rows.filter((r): r is [string, string] => Boolean(r[1])).map(([label, value]) => [label, money(value.replace(/^--/, ''))]);
	}

	const nameOf = (a: Invoice['attachments'][number], i: number) => a.filename ?? a.id ?? tx('dms.einvoice.attachment', { number: i + 1 });
</script>

<section aria-labelledby="dms-einvoice-title" class="panel" data-testid="dms-einvoice">
	<h2 id="dms-einvoice-title" class="panel-title">{tx('dms.einvoice.title')}</h2>
	{#if error}
		<p role="alert" class="text-destructive mt-2 text-sm" data-testid="dms-einvoice-error">{error}</p>
		<Button type="button" size="sm" variant="outline" class="mt-3" onclick={() => void load()}>{tx('common.retry')}</Button>
	{:else if !data || !invoice}
		<p role="status" class="text-muted-foreground mt-2 text-sm" data-testid="dms-einvoice-loading">{tx('dms.einvoice.loading')}</p>
	{:else}
		<p class="text-muted-foreground mt-1 text-sm">{tx(data.embedded ? 'dms.einvoice.introPdf' : 'dms.einvoice.introXml')}</p>

		{#if data.differences.length > 0}
			<div class="mt-4" role="alert" data-testid="dms-einvoice-differences">
				<Alert.Root variant="destructive">
					<Alert.Title>{tx('dms.einvoice.diff.title')}</Alert.Title>
					<Alert.Description>
						<p>{tx('dms.einvoice.diff.text')}</p>
						<ul class="mt-2 w-full space-y-2">
							{#each data.differences as d (d.field)}
								<li data-testid="dms-einvoice-difference" data-field={d.field}>
									<strong class="text-foreground block">{tx(FACT_LABEL[d.field])}</strong>
									<dl class="text-foreground grid grid-cols-[auto_1fr] gap-x-3">
										<dt>{tx('dms.einvoice.diff.data')}</dt>
										<dd class="wrap-anywhere text-right tabular-nums">{fact(d.field, d.invoice)}</dd>
										<dt>{tx('dms.einvoice.diff.pdf')}</dt>
										<dd class="wrap-anywhere text-right tabular-nums">{d.pdf ? fact(d.field, d.pdf) : tx('dms.einvoice.diff.missing')}</dd>
									</dl>
								</li>
							{/each}
						</ul>
					</Alert.Description>
				</Alert.Root>
			</div>
		{:else if data.embedded}
			<p class="mt-2 text-sm" data-testid="dms-einvoice-compared">{tx(data.compared ? 'dms.einvoice.diff.none' : 'dms.einvoice.diff.notCompared')}</p>
		{/if}

		<div class="mt-4 flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1 border-b pb-3">
			<p class="font-medium">{tx(typeKey(invoice.type_code))}</p>
			{#if invoice.payable ?? invoice.gross}
				<p class="text-right"><span class="text-muted-foreground text-sm">{tx('dms.einvoice.payable')}</span>
					<strong class="text-lg tabular-nums" data-testid="dms-einvoice-payable">{money(invoice.payable ?? invoice.gross)}</strong></p>
			{/if}
		</div>

		<dl class="mt-3 grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm" data-testid="dms-einvoice-head">
			{#each head(invoice) as [label, value], i (i)}
				<dt class="text-muted-foreground">{label}</dt>
				<dd class="wrap-anywhere">{value}</dd>
			{/each}
		</dl>

		<div class="mt-5 grid gap-5 sm:grid-cols-2">
			{#each [['seller', invoice.seller], ['buyer', invoice.buyer]] as const as [side, p] (side)}
				<div data-testid={`dms-einvoice-${side}`}>
					<h3 class="text-muted-foreground text-sm">{tx(`dms.einvoice.${side}`)}</h3>
					<p class="wrap-anywhere font-medium">{p.name ?? p.trading_name ?? '–'}</p>
					{#each party(p) as line, i (i)}<p class="wrap-anywhere text-sm">{line}</p>{/each}
				</div>
			{/each}
		</div>

		<h3 class="mt-6 mb-2 font-medium">{tx('dms.einvoice.lines')}</h3>
		{#if invoice.lines.length === 0}
			<p class="text-muted-foreground text-sm">{tx('dms.einvoice.noLines')}</p>
		{:else}
			<ol class="divide-y border-y text-sm" data-testid="dms-einvoice-lines">
				{#each lines as l, i (i)}
					<li class="py-2.5 {l.level > 0 ? 'pl-5' : ''}" data-testid="dms-einvoice-line">
						<div class="flex items-baseline justify-between gap-4">
							<span class="wrap-anywhere min-w-0 font-medium">{l.name ?? l.description ?? l.id ?? ''}</span>
							<span class="shrink-0 tabular-nums">{money(l.net)}</span>
						</div>
						{#if l.quantity}<p class="text-muted-foreground tabular-nums">{quantity(l)}</p>{/if}
						{#if l.item_number}<p class="text-muted-foreground wrap-anywhere">{tx('dms.einvoice.itemNumber', { value: l.item_number })}</p>{/if}
						{#if l.name && l.description}<p class="text-muted-foreground wrap-anywhere whitespace-pre-line">{l.description}</p>{/if}
						{#if l.note}<p class="text-muted-foreground wrap-anywhere whitespace-pre-line">{l.note}</p>{/if}
						{#if l.period_start || l.period_end}<p class="text-muted-foreground">{period(l.period_start, l.period_end)}</p>{/if}
						{#each l.allowances as a, n (n)}
							<p class="text-muted-foreground wrap-anywhere">{a.reason || tx(a.charge ? 'dms.einvoice.charge' : 'dms.einvoice.allowance')}: {money(a.charge ? a.amount : `-${a.amount ?? '0'}`)}</p>
						{/each}
					</li>
				{/each}
			</ol>
			{#if lines.length < invoice.lines.length}
				<Button type="button" variant="outline" size="sm" class="mt-3" onclick={() => (all = true)} data-testid="dms-einvoice-all">
					{tx('dms.einvoice.showAll', { count: invoice.lines.length })}
				</Button>
			{/if}
		{/if}

		<h3 class="mt-6 mb-2 font-medium">{tx('dms.einvoice.totals')}</h3>
		<dl class="grid grid-cols-[1fr_auto] gap-x-4 gap-y-1 text-sm" data-testid="dms-einvoice-totals">
			{#each totals(invoice) as [label, value], i (i)}
				<dt class="wrap-anywhere">{label}</dt>
				<dd class="text-right tabular-nums">{value}</dd>
			{/each}
			<dt class="border-t pt-1 font-medium">{tx('dms.einvoice.payable')}</dt>
			<dd class="border-t pt-1 text-right font-medium tabular-nums">{money(invoice.payable ?? invoice.gross) || '–'}</dd>
		</dl>
		{#each invoice.taxes.filter((t) => t.exemption) as t, i (i)}<p class="text-muted-foreground wrap-anywhere mt-1 text-sm">{t.exemption}</p>{/each}

		{#if invoice.payments.length > 0 || invoice.payment_reference || invoice.payment_terms.length > 0 || invoice.payee}
			<h3 class="mt-6 mb-2 font-medium">{tx('dms.einvoice.payment')}</h3>
			{#if invoice.payee}<p class="wrap-anywhere mb-1 text-sm">{tx('dms.einvoice.payee', { name: invoice.payee })}</p>{/if}
			<dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm" data-testid="dms-einvoice-payment">
				{#each invoice.payments as p, i (i)}
					{@const key = meansKey(p.means_code)}
					{#if key !== 'dms.einvoice.means.other' || p.means_text}
						<dt class="text-muted-foreground">{tx('dms.einvoice.means.other')}</dt>
						<dd class="wrap-anywhere">{key === 'dms.einvoice.means.other' ? p.means_text : tx(key)}</dd>
					{/if}
					{#if p.iban}<dt class="text-muted-foreground">{tx('dms.einvoice.iban')}</dt><dd class="wrap-anywhere tabular-nums">{iban(p.iban)}</dd>{/if}
					{#if p.bic}<dt class="text-muted-foreground">{tx('dms.einvoice.bic')}</dt><dd class="wrap-anywhere">{p.bic}</dd>{/if}
					{#if p.account_name}<dt class="text-muted-foreground">{tx('dms.einvoice.accountName')}</dt><dd class="wrap-anywhere">{p.account_name}</dd>{/if}
					{#if p.debited_iban}<dt class="text-muted-foreground">{tx('dms.einvoice.debitedIban')}</dt><dd class="wrap-anywhere tabular-nums">{iban(p.debited_iban)}</dd>{/if}
					{#if p.mandate}<dt class="text-muted-foreground">{tx('dms.einvoice.mandate')}</dt><dd class="wrap-anywhere">{p.mandate}</dd>{/if}
				{/each}
				{#if invoice.payment_reference}<dt class="text-muted-foreground">{tx('dms.einvoice.purpose')}</dt><dd class="wrap-anywhere">{invoice.payment_reference}</dd>{/if}
				{#if invoice.payment_terms.length > 0}
					<dt class="text-muted-foreground">{tx('dms.einvoice.terms')}</dt>
					<dd class="wrap-anywhere whitespace-pre-line">{invoice.payment_terms.join('\n')}</dd>
				{/if}
			</dl>
		{/if}

		{#if invoice.notes.length > 0}
			<h3 class="mt-6 mb-2 font-medium">{tx('dms.einvoice.notes')}</h3>
			{#each invoice.notes as note, i (i)}<p class="wrap-anywhere mb-2 text-sm whitespace-pre-line">{note}</p>{/each}
		{/if}

		{#if invoice.attachments.length > 0}
			<h3 class="mt-6 mb-2 font-medium">{tx('dms.einvoice.attachments')}</h3>
			{#if !canDownload}<p class="text-muted-foreground mb-2 text-sm">{tx('dms.einvoice.noDownload')}</p>{/if}
			<ul class="divide-y rounded-md border text-sm" data-testid="dms-einvoice-attachments">
				{#each invoice.attachments as a, i (a.index)}
					{@const name = nameOf(a, i)}
					<li class="flex flex-wrap items-center justify-between gap-2 p-3">
						<div class="min-w-0">
							<p class="wrap-anywhere font-medium">{name}</p>
							{#if a.description && a.description !== name}<p class="text-muted-foreground wrap-anywhere">{a.description}</p>{/if}
							{#if a.size_bytes !== undefined}<p class="text-muted-foreground">{formatBytes(a.size_bytes, i18n.locale)}</p>
							{:else if a.url}<p class="text-muted-foreground wrap-anywhere">{tx('dms.einvoice.linked', { url: a.url })}</p>{/if}
						</div>
						{#if canDownload && a.size_bytes !== undefined}
							<div class="flex gap-2">
								{#if canOpen(a)}
									<Button size="sm" variant="outline" href={dmsApi.einvoiceAttachmentUrl(tenant, documentId, a.index, 'inline')} target="_blank" rel="noopener" aria-label={tx('dms.einvoice.openNamed', { name })}>{tx('dms.einvoice.open')}</Button>
								{/if}
								<Button size="sm" variant="outline" href={dmsApi.einvoiceAttachmentUrl(tenant, documentId, a.index, 'attachment')} download aria-label={tx('dms.einvoice.downloadNamed', { name })}>{tx('dms.einvoice.download')}</Button>
							</div>
						{/if}
					</li>
				{/each}
			</ul>
		{/if}
	{/if}
</section>
