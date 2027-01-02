<script lang="ts">
	import { page } from '$app/state';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, t } from '#lib/i18n/index.svelte';
	import { ApiError } from '#lib/api/errors';

	// load() errors from the guard arrive as plain SvelteKit errors; map status to the text catalogue.
	const message = $derived(
		page.error instanceof ApiError ? errorMessage(page.error) : t('error.generic')
	);
</script>

<main class="flex min-h-screen flex-col items-center justify-center gap-3 p-4" role="alert">
	<p class="text-center">{message}</p>
	<Button variant="outline" onclick={() => location.reload()} data-testid="error-retry">{t('common.retry')}</Button>
</main>
