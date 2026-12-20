<script lang="ts">
	import { ApiError, systemApi, type BackupSettings, type BackupSettingsInput } from '#lib/api/client';
	import { backup, refreshBackup } from '#lib/backup-status.svelte';
	import ConnectedClients from '#lib/modules-impl/dms/ConnectedClients.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, i18n, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { onMount } from 'svelte';

	// Card 2EB68EE8 (review 18.12.): content and target of the backup, "back up now", and what became of it. Operator only.
	const isOperator = $derived(session.current?.user.is_operator ?? false);
	const PARTS = ['invoice', 'dms', 'files'] as const;

	const status = $derived(backup.status);
	let loaded = $state(false);
	let loadError = $state<string | null>(null);
	let error = $state<string | null>(null);
	let saveError = $state<string | null>(null);
	let fieldErrors = $state<{ field: string; code: string }[]>([]);
	let saving = $state(false);
	let saved = $state(false);
	let asking = $state(false);

	let include = $state({ invoice: true, dms: true, files: true });
	let target = $state<'none' | 's3' | 'sftp'>('none');
	let s3 = $state({ endpoint: '', region: '', bucket: '', prefix: '', access_key: '' });
	let sftp = $state({ host: '', port: 22 as number | null, user: '', path: '', auth: 'password' as 'password' | 'key' });
	let secret = $state('');
	/** The destination the server holds a secret for. */
	let storedDestination = $state<string | null>(null);
	// Mirrors the server (`credentialDestination`): a stored secret is only used for the destination it was given for.
	const destination = $derived(
		target === 's3'
			? JSON.stringify([target, s3.endpoint.trim(), s3.access_key.trim()])
			: JSON.stringify([target, sftp.host.trim(), sftp.port, sftp.user.trim(), sftp.auth])
	);
	const secretKept = $derived(storedDestination !== null && destination === storedDestination);
	/** The form as last loaded or saved; anything else is not in effect yet. */
	let kept = $state('');
	const current = () => JSON.stringify([include, target, target === 's3' ? s3 : null, target === 'sftp' ? sftp : null, secret]);
	const dirty = $derived(loaded && current() !== kept);

	function fill(s: BackupSettings) {
		include = { invoice: !s.exclude.includes('invoice'), dms: !s.exclude.includes('dms'), files: !s.exclude.includes('files') };
		target = s.target;
		if (s.s3) s3 = { ...s.s3 };
		if (s.sftp) sftp = { ...s.sftp };
		storedDestination = s.secret_set ? destination : null;
		secret = '';
		kept = current();
	}

	const busy = $derived(
		!!status && (status.requested || status.running || status.upload.state === 'pending' || status.upload.state === 'running')
	);

	async function load() {
		loadError = null;
		try {
			const [s, settings] = await Promise.all([systemApi.backup(), systemApi.backupSettings()]);
			backup.status = s;
			fill(settings);
			loaded = true;
		} catch (e) {
			loadError = errorMessage(e);
		}
	}

	onMount(() => {
		if (!isOperator) return;
		void load();
		// Quick while something is in progress, otherwise only when the tab comes back.
		const timer = setInterval(() => busy && void refreshBackup(), 3000);
		const visible = () => document.visibilityState === 'visible' && void refreshBackup();
		document.addEventListener('visibilitychange', visible);
		return () => {
			clearInterval(timer);
			document.removeEventListener('visibilitychange', visible);
		};
	});

	async function run() {
		asking = true;
		error = null;
		try {
			await systemApi.runBackup();
			await refreshBackup();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			asking = false;
		}
	}

	/** Named all at once; the server only reports the first. */
	function missing() {
		const need: [string, string][] =
			target === 's3'
				? [['s3.endpoint', s3.endpoint], ['s3.bucket', s3.bucket], ['s3.access_key', s3.access_key]]
				: target === 'sftp'
					? [['sftp.host', sftp.host], ['sftp.port', String(sftp.port ?? '')], ['sftp.user', sftp.user]]
					: [];
		if (target !== 'none' && !secretKept) need.push(['secret', secret]);
		return need.filter(([, value]) => !value.trim()).map(([field]) => ({ field, code: 'required' }));
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		saving = true;
		saved = false;
		saveError = null;
		fieldErrors = missing();
		if (fieldErrors.length > 0) {
			saving = false;
			return;
		}
		const body: BackupSettingsInput = { target, exclude: PARTS.filter((p) => !include[p]) };
		if (target === 's3') body.s3 = s3;
		if (target === 'sftp') body.sftp = { ...sftp, port: sftp.port ?? 0 };
		if (target !== 'none' && secret) body.secret = secret;
		try {
			fill(await systemApi.saveBackupSettings(body));
			saved = true;
			await refreshBackup();
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.length > 0) fieldErrors = e.fieldErrors;
			else saveError = errorMessage(e);
		} finally {
			saving = false;
		}
	}

	const time = (iso: string) => new Date(iso).toLocaleString(i18n.locale === 'en' ? 'en-GB' : 'de-DE', { dateStyle: 'medium', timeStyle: 'short' });
	const targetName = $derived(status && status.target !== 'none' ? t(`bkset.target.${status.target}`) : '');
	const without = $derived((status?.last_excluded ?? []).map((p) => t(`bkset.part.${p}`)).join(', '));

	const copyFailed = $derived(
		status?.upload.state === 'failed'
			? t('bkset.copy.failed', { target: targetName, time: status.upload.at ? time(status.upload.at) : '?', reason: t(`bkset.reason.${status.upload.failure ?? 'error'}`) })
			: ''
	);

	function message(field: string): string | null {
		const found = fieldErrors.find((f) => f.field === field);
		if (!found) return null;
		if (field === 's3.endpoint' && found.code === 'invalid') return t('bkset.err.endpoint');
		const key = `bkset.err.${found.code}`;
		return t((i18n.has(key) ? key : 'bkset.err.invalid') as MessageKey);
	}

	const select = 'border-input bg-background h-10 w-full max-w-md rounded-lg border px-2.5 text-base md:text-sm';
</script>

<svelte:head><title>{t('settings.backup')} · {t('app.name')}</title></svelte:head>

{#snippet problem(field: string)}
	{#if message(field)}<span role="alert" class="text-destructive mt-1 block text-xs" data-testid="backup-error-{field}">{message(field)}</span>{/if}
{/snippet}

{#snippet text(field: string, label: MessageKey, value: string, set: (v: string) => void)}
	<label class="block text-sm">
		<span class="mb-1 block font-medium">{t(label)}</span>
		<Input class="max-w-md" autocapitalize="none" autocomplete="off" spellcheck={false} bind:value={() => value, (v) => set(String(v))} aria-invalid={!!message(field)} data-testid="backup-{field.replace('.', '-')}" />
		{@render problem(field)}
	</label>
{/snippet}

{#if !isOperator}
	<p class="text-muted-foreground text-sm" data-testid="backup-forbidden">{t('error.forbidden')}</p>
{:else if loadError}
	<ErrorBanner message={loadError} />
	<p class="text-sm" data-testid="backup-load-failed">{t('bkset.loadFailed')}</p>
	<Button class="mt-3" type="button" onclick={load} data-testid="backup-load-retry">{t('common.retry')}</Button>
{:else if !loaded || !status}
	<div class="space-y-4" role="status">
		<span class="sr-only">{t('bkset.loading')}</span>
		{#each ['h-40', 'h-96'] as height (height)}
			<div class="bg-muted animate-pulse rounded-xl motion-reduce:animate-none {height}" aria-hidden="true"></div>
		{/each}
	</div>
{:else}
	<div class="space-y-4">
		<Card.Root>
			<Card.Header><Card.Title><h2 class="panel-title">{t('bkset.statusTitle')}</h2></Card.Title></Card.Header>
			<Card.Content>
				<ErrorBanner message={error} />
				{#if status.state === 'off'}
					<p class="text-sm" data-testid="backup-off">{t('bkset.off')}</p>
				{:else}
					<div class="space-y-2 text-sm" role="status" data-testid="backup-status">
						<p>
							{status.last_success_at ? t('bkset.last', { time: time(status.last_success_at) }) : t('bkset.none')}
							{#if status.last_success_at && without}{t('bkset.without', { parts: without })}{/if}
						</p>
						{#if status.state === 'failed' && status.failure !== 'upload' && status.last_failure_at}
							<p class="text-destructive">{t(status.failure === 'verify' ? 'backup.failedVerify' : 'backup.failedWrite', { time: time(status.last_failure_at) })}</p>
						{/if}
						{#if status.running}
							<p class="font-medium">{t('bkset.running')}</p>
						{:else if status.requested}
							<p class="font-medium">{t('bkset.requested')}</p>
						{/if}
						{#if status.target === 'none'}
							<p class="text-muted-foreground">{t('bkset.copy.none')}</p>
						{:else if status.upload.state === 'failed'}
							<p class="text-destructive">
								{copyFailed}
							</p>
						{:else if status.upload.state !== 'none'}
							<p>{t(`bkset.copy.${status.upload.state}`, { target: targetName, time: status.upload.at ? time(status.upload.at) : '' })}</p>
						{/if}
					</div>
					<div class="mt-4 flex flex-wrap items-center gap-3">
						<Button type="button" variant={dirty ? 'outline' : 'default'} onclick={run} disabled={dirty || asking || status.requested || status.running} aria-describedby={dirty ? 'backup-run-blocked' : undefined} data-testid="backup-run">{t('bkset.run')}</Button>
						{#if dirty}<span id="backup-run-blocked" class="text-sm" data-testid="backup-run-blocked">{t('bkset.runBlocked')}</span>{/if}
					</div>
				{/if}
			</Card.Content>
		</Card.Root>

		{#if status.state !== 'off'}
			<p class="text-muted-foreground text-sm" data-testid="backup-ai-hint">
				{t('bkset.aiClient')}
				{#if workspace.moduleEffective('dms')}<a class="text-ui-accent-ink underline" href="/dms/tokens">{t('bkset.aiClients')}</a>{/if}
			</p>
		{/if}
		<!-- Also with the backup off: an access given earlier must stay revocable. -->
		{#if !workspace.moduleEffective('dms')}<ConnectedClients />{/if}

		<Card.Root>
			<Card.Header><Card.Title><h2 class="panel-title">{t('bkset.formTitle')}</h2></Card.Title></Card.Header>
			<Card.Content>
				<form class="space-y-5" novalidate onsubmit={save}>
					{#if status.state === 'off'}<p class="text-sm" data-testid="backup-no-effect">{t('bkset.noEffect')}</p>{/if}
					<fieldset class="space-y-2 text-sm">
						<legend class="mb-1 font-medium">{t('bkset.content')}</legend>
						<label class="flex min-h-6 items-start gap-2">
							<input type="checkbox" class="mt-0.5 size-4 shrink-0" checked disabled data-testid="backup-part-base" />
							<span>{t('bkset.part.base')}</span>
						</label>
						{#each PARTS as part (part)}
							<label class="flex min-h-6 items-start gap-2">
								<input type="checkbox" class="mt-0.5 size-4 shrink-0" bind:checked={include[part]} data-testid="backup-part-{part}" />
								<span>
									{t(`bkset.part.${part}`)}
									{#if part !== 'invoice'}<span class="text-muted-foreground block text-xs">{t(`bkset.partDetail.${part}`)}</span>{/if}
								</span>
							</label>
						{/each}
						<p class="text-muted-foreground text-xs">{t('bkset.partHint')}</p>
						{@render problem('exclude')}
					</fieldset>

					<label class="block text-sm">
						<span class="mb-1 block font-medium">{t('bkset.targetLabel')}</span>
						<select class={select} bind:value={target} data-testid="backup-target">
							<option value="none">{t('bkset.target.none')}</option>
							<option value="s3">{t('bkset.target.s3')}</option>
							<option value="sftp">{t('bkset.target.sftp')}</option>
						</select>
						{@render problem('target')}
					</label>

					{#if target === 's3'}
						{@render text('s3.endpoint', 'bkset.s3.endpoint', s3.endpoint, (v) => (s3.endpoint = v))}
						{@render text('s3.bucket', 'bkset.s3.bucket', s3.bucket, (v) => (s3.bucket = v))}
						{@render text('s3.prefix', 'bkset.s3.prefix', s3.prefix, (v) => (s3.prefix = v))}
						{@render text('s3.region', 'bkset.s3.region', s3.region, (v) => (s3.region = v))}
						{@render text('s3.access_key', 'bkset.s3.access_key', s3.access_key, (v) => (s3.access_key = v))}
					{:else if target === 'sftp'}
						{@render text('sftp.host', 'bkset.sftp.host', sftp.host, (v) => (sftp.host = v))}
						<label class="block text-sm">
							<span class="mb-1 block font-medium">{t('bkset.sftp.port')}</span>
							<Input class="w-32" type="number" min="1" max="65535" bind:value={sftp.port} aria-invalid={!!message('sftp.port')} data-testid="backup-sftp-port" />
							{@render problem('sftp.port')}
						</label>
						{@render text('sftp.user', 'bkset.sftp.user', sftp.user, (v) => (sftp.user = v))}
						{@render text('sftp.path', 'bkset.sftp.path', sftp.path, (v) => (sftp.path = v))}
						<label class="block text-sm">
							<span class="mb-1 block font-medium">{t('bkset.sftp.auth')}</span>
							<select class={select} bind:value={sftp.auth} data-testid="backup-sftp-auth">
								<option value="password">{t('bkset.sftp.password')}</option>
								<option value="key">{t('bkset.sftp.key')}</option>
							</select>
						</label>
					{/if}

					{#if target !== 'none'}
						<label class="block text-sm">
							<span class="mb-1 block font-medium">{t(target === 's3' ? 'bkset.s3.secret' : sftp.auth === 'key' ? 'bkset.sftp.key' : 'bkset.sftp.password')}</span>
							{#if target === 'sftp' && sftp.auth === 'key'}
								<textarea class="border-input bg-background min-h-28 w-full max-w-md rounded-lg border px-3 py-2 font-mono text-xs" autocomplete="off" spellcheck="false" bind:value={secret} data-testid="backup-secret"></textarea>
							{:else}
								<Input class="max-w-md" type="password" autocomplete="new-password" bind:value={secret} aria-invalid={!!message('secret')} data-testid="backup-secret" />
							{/if}
							{#if secretKept}
								<span class="text-muted-foreground mt-1 block text-xs" data-testid="backup-secret-stored">{t('bkset.secretStored')}</span>
							{:else if storedDestination !== null}
								<span class="mt-1 block text-xs" data-testid="backup-secret-again">{t('bkset.secretAgain')}</span>
							{/if}
							{@render problem('secret')}
						</label>
					{/if}

					<p class="text-muted-foreground text-xs">{t('bkset.note')}</p>
					{#if saveError}<p role="alert" class="text-destructive text-sm" data-testid="backup-save-error">{saveError}</p>{/if}
					<div class="flex flex-wrap items-center gap-3">
						<Button type="submit" variant={dirty ? 'default' : 'outline'} disabled={saving} data-testid="backup-save">{t('bkset.save')}</Button>
						{#if dirty}
							<span role="status" class="text-sm" data-testid="backup-unsaved">{t('bkset.unsaved')}</span>
						{:else if saved}
							<span role="status" class="text-sm" data-testid="backup-saved">{t('bkset.saved')}</span>
						{/if}
					</div>
				</form>
			</Card.Content>
		</Card.Root>
	</div>
{/if}
