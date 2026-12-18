<script lang="ts">
	import { onMount } from 'svelte';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { page } from '$app/state';
	import { backup, refreshBackup } from '#lib/backup-status.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { i18n, t } from '#lib/i18n/index.svelte';

	// Card 2EB68EE8: a failed or missing backup must show up without reading service logs. Rendered for the operator only.
	const status = $derived(backup.status);

	// At start and when the tab becomes visible again; the backup page refreshes the same answer while something is running.
	onMount(() => {
		const load = () => document.visibilityState === 'visible' && void refreshBackup();
		load();
		document.addEventListener('visibilitychange', load);
		return () => document.removeEventListener('visibilitychange', load);
	});

	const time = (iso: string) => new Date(iso).toLocaleString(i18n.locale === 'en' ? 'en-GB' : 'de-DE', { dateStyle: 'medium', timeStyle: 'short' });
	const failed = $derived(status?.state === 'failed');
	const upload = $derived(failed && status?.failure === 'upload');
	const onBackupPage = $derived(page.url.pathname.endsWith('/settings/backup'));
</script>

{#if status && (status.state === 'failed' || status.state === 'overdue')}
	<div class="mb-4" data-testid="backup-warning">
		<Alert.Root variant="destructive">
			<TriangleAlert aria-hidden="true" />
			<Alert.Title>{t(upload ? 'backup.failedUploadTitle' : failed ? 'backup.failedTitle' : 'backup.overdueTitle')}</Alert.Title>
			<Alert.Description>
				{#if upload}
					<p>{t('backup.failedUpload', { time: status.upload?.at ? time(status.upload.at) : '?' })}</p>
					<p>{t(onBackupPage ? 'backup.failedUploadTodoHere' : 'backup.failedUploadTodo')}</p>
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
