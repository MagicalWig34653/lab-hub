<script lang="ts">
	import type { DmsDocumentKind } from '#lib/api/client';
	import { tx } from '#lib/i18n/index.svelte';
	import { KIND_LABEL } from './overview';

	/** Badge for the document kind of the extractor. An uncertain kind (score below the certainty threshold) gets a "?" and a spoken hint. */
	let { kind, certain = true, label }: { kind?: DmsDocumentKind; certain?: boolean; /** Name of the chosen kind; without it the detected one shows. */ label?: string } = $props();
</script>

<span
	class="inline-flex items-center gap-0.5 rounded-md px-1.5 py-0.5 bg-secondary text-secondary-foreground text-xs font-medium whitespace-nowrap"
	data-testid="kind-badge"
	data-kind={kind}
>
	{label ?? (kind ? tx(KIND_LABEL[kind]) : '')}{#if !label && !certain}<span aria-hidden="true">?</span><span class="sr-only"> ({tx('dms.kind.uncertain')})</span>{/if}
</span>
