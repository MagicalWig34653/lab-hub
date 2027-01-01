<script lang="ts">
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import { formatDateTime } from '#lib/format';
	import { i18n, t } from '#lib/i18n/index.svelte';

	/** A link that is shown exactly once, with a button that copies it. */
	let { title, text, link, expiresAt }: { title: string; text?: string; link: string; expiresAt: string } = $props();

	let copied = $state<boolean | null>(null);

	async function copy() {
		try {
			await navigator.clipboard.writeText(link);
			copied = true;
		} catch {
			copied = false;
		}
	}
</script>

<Alert.Root data-testid="invite-result" role="status">
	<Alert.Title>{title}</Alert.Title>
	<Alert.Description>
		{#if text}<p>{text}</p>{/if}
		<p>{t('invitations.onceText', { date: formatDateTime(expiresAt, i18n.locale) })}</p>
		<code class="bg-muted mt-2 block rounded p-2 text-xs break-all select-all" data-testid="invite-link">{link}</code>
		<div class="mt-2 flex flex-wrap items-center gap-2">
			<Button variant="outline" class="min-h-11" onclick={copy} data-testid="invite-copy">{t('invitations.copy')}</Button>
			<span role="status" class="text-sm">{#if copied !== null}{t(copied ? 'invitations.copied' : 'invitations.copyFailed')}{/if}</span>
		</div>
	</Alert.Description>
</Alert.Root>
