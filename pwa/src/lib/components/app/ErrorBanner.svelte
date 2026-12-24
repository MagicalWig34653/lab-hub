<script lang="ts">
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import { t } from '#lib/i18n/index.svelte';

	/** `onRetry` is for failed loads: it offers to fetch the data again. */
	let { message, onRetry }: { message: string | null; onRetry?: () => unknown } = $props();
</script>

{#if message}
	<div role="alert" class="mb-4" data-testid="error-banner">
		<Alert.Root variant="destructive">
			<Alert.Description>
				<p>{message}</p>
				{#if onRetry}<Button class="mt-2" variant="outline" size="sm" onclick={() => void onRetry()} data-testid="error-retry">{t('common.retry')}</Button>{/if}
			</Alert.Description>
		</Alert.Root>
	</div>
{/if}
