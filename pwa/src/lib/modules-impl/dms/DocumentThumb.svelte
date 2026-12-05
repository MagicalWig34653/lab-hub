<script lang="ts">
	import FileText from '@lucide/svelte/icons/file-text';
	import { dmsApi } from '#lib/api/client';

	/**
	 * Thumbnail of a document in the list (WP-PA4). The image comes straight from the file route (same origin, cookie auth, `img-src 'self'`);
	 * the server checks the read right. Without a thumbnail, or when it fails to load, a calm placeholder keeps the row height.
	 * Decorative: the title link next to it names the document, so the image has an empty alt text.
	 */
	let { tenant, id, available }: { tenant: string; id: string; available: boolean } = $props();
	let failed = $state(false);
</script>

<div class="bg-muted text-muted-foreground flex h-14 w-10 shrink-0 items-center justify-center overflow-hidden rounded-sm border" data-testid="dms-row-thumb">
	{#if available && !failed}
		<img
			src={dmsApi.fileUrl(tenant, id, 'thumbnail', 'inline')}
			alt=""
			loading="lazy"
			decoding="async"
			width="40"
			height="56"
			class="h-full w-full bg-white object-cover object-top dark:brightness-90"
			onerror={() => (failed = true)}
			data-testid="dms-row-thumb-img"
		/>
	{:else}
		<FileText class="size-4" aria-hidden="true" />
	{/if}
</div>
