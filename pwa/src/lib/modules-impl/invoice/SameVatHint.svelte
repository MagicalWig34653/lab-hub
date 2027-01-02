<script lang="ts">
	import { tx } from '#lib/i18n/index.svelte';

	/** After saving: another contact has the same VAT number. Only a hint with the way there, nothing is merged. */
	let { others }: { others: { id: string; name: string }[] } = $props();
</script>

{#each others as other (other.id)}
	<p class="text-sm" data-testid="customer-same-vat">
		{tx('invoice.customers.sameVat', { name: other.name })}
		<a class="text-ui-accent-ink underline underline-offset-2" href={`/invoice/customers/${other.id}`}>{tx('invoice.customers.sameVatOpen', { name: other.name })}</a>
	</p>
{/each}
