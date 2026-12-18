<script lang="ts">
	import { onMount } from 'svelte';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { systemApi, type BackupStatus } from '#lib/api/client';
	import * as Alert from '#lib/components/ui/alert';
	import { i18n, t } from '#lib/i18n/index.svelte';

	// Card 2EB68EE8: a failed or missing backup must show up without reading service logs. Rendered for the operator only.
	let status = $state<BackupStatus | null>(null);

	// At start and when the tab becomes visible again. If the request fails, the last answer stays (the page reports the outage).
	onMount(() => {
		const load = async () => {
			if (document.visibilityState !== 'visible') return;
			try {
				status = await systemApi.backup();
			} catch {
				// no state, no warning
			}
		};
		void load();
		document.addEventListener('visibilitychange', load);
		return () => document.removeEventListener('visibilitychange', load);
	});

	const time = (iso: string) => new Date(iso).toLocaleString(i18n.locale === 'en' ? 'en-GB' : 'de-DE', { dateStyle: 'medium', timeStyle: 'short' });
	const failed = $derived(status?.state === 'failed');
	const upload = $derived(failed && status?.failure === 'upload');
</script>

{#if status && (status.state === 'failed' || status.state === 'overdue')}
	<div class="mb-4" data-testid="backup-warning">
		<Alert.Root variant="destructive">
			<TriangleAlert aria-hidden="true" />
			<Alert.Title>{t(failed ? 'backup.failedTitle' : 'backup.overdueTitle')}</Alert.Title>
			<Alert.Description>
				{#if upload}
					<p>{t('backup.failedUpload', { time: status.upload?.at ? time(status.upload.at) : '?' })}</p>
					<p>{t('backup.failedUploadTodo')}</p>
				{:else if failed}
					<p>
						{#if status.last_failure_at}{t(status.failure === 'verify' ? 'backup.failedVerify' : 'backup.failedWrite', { time: time(status.last_failure_at) })}{/if}
						{status.last_success_at ? t('backup.lastGood', { time: time(status.last_success_at) }) : t('backup.noneGood')}
					</p>
					<p>{t('backup.failedTodo')}</p>
				{:else}
					<p>{status.last_success_at ? t('backup.overdue', { time: time(status.last_success_at) }) : t('backup.never')}</p>
					<p>{t('backup.overdueTodo')}</p>
				{/if}
			</Alert.Description>
		</Alert.Root>
	</div>
{/if}
