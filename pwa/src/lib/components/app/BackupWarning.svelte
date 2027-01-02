<script lang="ts">
	import { onMount } from 'svelte';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { page } from '$app/state';
	import { backup, refreshBackup } from '#lib/backup-status.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { formatBytes, formatDateTime } from '#lib/format';
	import { i18n, t } from '#lib/i18n/index.svelte';

	// Card 2EB68EE8: a failed or missing backup must show up without reading service logs. Rendered for the operator only.
	const status = $derived(backup.status);

	// At start and when the tab becomes visible again (also for the backup page, which only polls while something is running).
	onMount(() => {
		const load = () => document.visibilityState === 'visible' && void refreshBackup();
		load();
		document.addEventListener('visibilitychange', load);
		return () => document.removeEventListener('visibilitychange', load);
	});

	const failed = $derived(status?.state === 'failed');
	const space = $derived(status?.space);
	const short = $derived(failed && status?.failure === 'space' && space?.state === 'short');
	const low = $derived(space?.state === 'low');
	const size = (bytes: number) => formatBytes(bytes, i18n.locale).replace('iB', 'B');
	const sizes = $derived({
		place: space ? t(`backup.spacePlace.${space.place}`) : '',
		free: size(space?.free_bytes ?? 0),
		needed: size(space?.needed_bytes ?? 0),
		missing: size(Math.max(0, (space?.needed_bytes ?? 0) - (space?.free_bytes ?? 0)))
	});
	const shortText = $derived(t('backup.spaceShort', { ...sizes, time: status?.last_failure_at ? formatDateTime(status.last_failure_at, i18n.locale) : '?' }));
	const upload = $derived(failed && status?.failure === 'upload');
	const onBackupPage = $derived(page.url.pathname.endsWith('/settings/backup'));
</script>

{#if status && (status.state === 'failed' || status.state === 'overdue')}
	<div class="mb-4" data-testid="backup-warning">
		<Alert.Root variant="destructive">
			<TriangleAlert aria-hidden="true" />
			<Alert.Title>{t(short ? 'backup.spaceTitle' : upload ? 'backup.failedUploadTitle' : failed ? 'backup.failedTitle' : 'backup.overdueTitle')}</Alert.Title>
			<Alert.Description>
				{#if short}
					<p>
						{shortText}
						{status.last_success_at ? t('backup.lastGood', { time: formatDateTime(status.last_success_at, i18n.locale) }) : t('backup.noneGood')}
					</p>
					<p>{t('backup.spaceTodo')}</p>
				{:else if upload}
					<p>{t('backup.failedUpload', { time: status.upload?.at ? formatDateTime(status.upload.at, i18n.locale) : '?' })}</p>
					{#if status.upload?.failure === 'local_file'}
						<!-- A file on the server itself, not target or login. The backup page names that cause in its status card. -->
						<p>{t(onBackupPage ? 'backup.failedUploadTodoLocalHere' : 'backup.failedUploadTodoLocal')}</p>
					{:else}
						<p>{t(onBackupPage ? 'backup.failedUploadTodoHere' : 'backup.failedUploadTodo')}</p>
					{/if}
				{:else if failed}
					<p>
						{#if status.last_failure_at}{t(status.failure === 'verify' ? 'backup.failedVerify' : status.failure === 'clock' ? 'backup.failedClock' : 'backup.failedWrite', { time: formatDateTime(status.last_failure_at, i18n.locale) })}{/if}
						{status.last_success_at ? t('backup.lastGood', { time: formatDateTime(status.last_success_at, i18n.locale) }) : t('backup.noneGood')}
					</p>
					<p>{t('backup.failedTodo')}</p>
				{:else}
					<p>{status.last_success_at ? t('backup.overdue', { time: formatDateTime(status.last_success_at, i18n.locale) }) : t('backup.never')}</p>
					<p>{t('backup.overdueTodo')}</p>
				{/if}
			</Alert.Description>
		</Alert.Root>
	</div>
{/if}
{#if low}
	<div class="mb-4" data-testid="backup-space-low">
		<Alert.Root>
			<TriangleAlert aria-hidden="true" />
			<Alert.Title>{t('backup.spaceLowTitle')}</Alert.Title>
			<Alert.Description>
				<p>{t('backup.spaceLow', sizes)}</p>
				<p>{t('backup.spaceLowTodo')}</p>
			</Alert.Description>
		</Alert.Root>
	</div>
{/if}
