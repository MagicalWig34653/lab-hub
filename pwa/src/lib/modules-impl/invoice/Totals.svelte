<!-- Totals of a document: net, tax per rate, gross. -->
<script lang="ts">
	import { formatDecimal, formatMoney } from '#lib/format';
	import { i18n, tx } from '#lib/i18n/index.svelte';

	/** Net, tax per rate and gross as the server calculated them (stored document or preview). */
	let {
		totals,
		currency,
		testid,
		prefix
	}: {
		totals: { net_total: string; gross_total: string; tax_total: string; tax_totals?: { rate?: string; tax?: string }[] };
		currency: string;
		testid: string;
		/** test ids of the values: `<prefix>-net`, `-gross` */
		prefix?: string;
	} = $props();

	const money = (value: string | undefined) => formatMoney(value, currency, i18n.locale);
</script>

<dl class="ml-auto grid w-full max-w-xs grid-cols-[1fr_auto] gap-x-4 gap-y-1 text-sm" data-testid={testid}>
	<dt class="text-muted-foreground">{tx('invoice.detail.net')}</dt>
	<dd class="text-right tabular-nums" data-testid={prefix && `${prefix}-net`}>{money(totals.net_total)}</dd>
	{#each totals.tax_totals ?? [] as rate (rate.rate)}
		<dt class="text-muted-foreground">{tx('invoice.detail.taxRate', { rate: formatDecimal(rate.rate, i18n.locale) })}</dt>
		<dd class="text-right tabular-nums">{money(rate.tax)}</dd>
	{:else}
		<dt class="text-muted-foreground">{tx('invoice.detail.tax')}</dt>
		<dd class="text-right tabular-nums">{money(totals.tax_total)}</dd>
	{/each}
	<dt class="border-t pt-1 font-medium">{tx('invoice.detail.gross')}</dt>
	<dd class="border-t pt-1 text-right font-medium tabular-nums" data-testid={prefix && `${prefix}-gross`}>{money(totals.gross_total)}</dd>
</dl>
