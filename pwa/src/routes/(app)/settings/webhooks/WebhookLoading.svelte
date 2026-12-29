<script lang="ts">
	import * as Card from '#lib/components/ui/card';
	import { t } from '#lib/i18n/index.svelte';
</script>

<Card.Root data-testid="webhooks-loading" aria-busy="true">
	<Card.Content class="space-y-3">
		<span class="sr-only" role="status">{t('common.loading')}</span>
		<div aria-hidden="true" class="bg-muted h-5 w-72 max-w-full animate-pulse rounded-lg motion-reduce:animate-none"></div>
		<div aria-hidden="true" class="bg-muted h-4 w-44 max-w-full animate-pulse rounded-lg motion-reduce:animate-none"></div>
	</Card.Content>
</Card.Root>
