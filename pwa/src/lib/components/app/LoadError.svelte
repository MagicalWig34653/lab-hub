<script lang="ts">
	import { Button } from '#lib/components/ui/button';
	import { t } from '#lib/i18n/index.svelte';

	/** Loading failed: what did not load, that nothing is lost, and the way to try again. */
	let { title, text, testid, onretry }: { title: string; text: string; testid: string; onretry: () => void } = $props();
</script>

<div data-testid={testid}>
	<div role="alert" class="panel border-destructive mb-4 text-sm">
		<p class="text-destructive font-semibold">{title}</p>
		<p>{text}</p>
	</div>
	<Button type="button" onclick={onretry} data-testid={`${testid}-retry`}>{t('common.retry')}</Button>
</div>
