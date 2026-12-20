<script lang="ts">
	import { onMount } from 'svelte';
	import { checkApiVersion } from '#lib/api/api-version';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import { t } from '#lib/i18n/index.svelte';

	let mismatch = $state(false);

	// At start and when the tab becomes visible again (the server may have been updated meanwhile). `unknown` changes nothing.
	onMount(() => {
		const check = async () => {
			if (document.visibilityState !== 'visible') return;
			const state = await checkApiVersion();
			if (state !== 'unknown') mismatch = state === 'mismatch';
		};
		void check();
		document.addEventListener('visibilitychange', check);
		return () => document.removeEventListener('visibilitychange', check);
	});
</script>

{#if mismatch}
	<!-- Floats above shell and sign-in pages alike, so neither layout has to make room for it. -->
	<div role="status" class="bg-background fixed inset-x-4 bottom-4 max-md:bottom-18 z-50 mx-auto max-w-xl rounded-lg shadow-lg" data-testid="api-version-notice">
		<Alert.Root>
			<Alert.Description>
				<p>{t('version.mismatch')}</p>
				<Button class="mt-2" variant="outline" size="sm" onclick={() => location.reload()}>{t('version.reload')}</Button>
			</Alert.Description>
		</Alert.Root>
	</div>
{/if}
