<script lang="ts">
	import { Button } from '#lib/components/ui/button';
	import { tx } from '#lib/i18n/index.svelte';

	/** A folder exactly as the server looks for it (see `serverPath`), to be copied into a shell or file manager. */
	let { label, path }: { label: string; path: string | null } = $props();

	let result = $state<{ path: string; ok: boolean } | null>(null);
	async function copy(text: string) {
		try {
			await navigator.clipboard.writeText(text);
			result = { path: text, ok: true };
		} catch {
			result = { path: text, ok: false };
		}
	}
</script>

<div class="mt-2 text-xs">
	<p class="text-muted-foreground">{label}</p>
	<div class="mt-1 flex flex-wrap items-center gap-2">
		<code class="bg-muted min-w-0 rounded px-1.5 py-1 break-all select-all" data-testid="server-path">{path ?? '…'}</code>
		{#if path}
			<Button type="button" size="sm" variant="outline" onclick={() => copy(path)} data-testid="server-path-copy">{tx('dms.serverPath.copy')}</Button>
		{/if}
	</div>
	<p role="status" class="mt-1">{result && result.path === path ? tx(result.ok ? 'dms.serverPath.copied' : 'dms.serverPath.copyFailed') : ''}</p>
</div>
