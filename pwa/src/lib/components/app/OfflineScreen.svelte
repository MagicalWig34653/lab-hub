<script lang="ts">
	import { onMount } from 'svelte';
	import { checkApiVersion } from '#lib/api/api-version';
	import { Button } from '#lib/components/ui/button';
	import { t } from '#lib/i18n/index.svelte';
	import WifiOff from '@lucide/svelte/icons/wifi-off';

	// Asking the server also works when only the server was away (no `online` event then).
	onMount(() => {
		const timer = setInterval(async () => {
			if ((await checkApiVersion()) !== 'unknown') location.reload();
		}, 3000);
		return () => clearInterval(timer);
	});
</script>

<main class="flex min-h-screen flex-col items-center justify-center gap-4 p-6 text-center">
	<WifiOff class="text-muted-foreground size-12" aria-hidden="true" />
	<h1 class="text-2xl font-semibold">{t('offline.title')}</h1>
	<p class="max-w-sm">{t('offline.text')}</p>
	<p class="text-muted-foreground max-w-sm text-sm">{t('offline.hint')}</p>
	<Button onclick={() => location.reload()}>{t('offline.retry')}</Button>
</main>
