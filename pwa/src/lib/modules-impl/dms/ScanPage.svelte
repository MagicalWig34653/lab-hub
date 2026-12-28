<script lang="ts">
	import { onDestroy, tick } from 'svelte';
	import { ApiError, dmsScanApi, type DmsScanDevice, type DmsScanJob } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { P } from './permissions';
	import { actionsFor, defaultChoice, deviceLabels, failureKey, isOpen, startBlock, statusKey, type ScanChoice } from './scan';

	/** WP-BR3: choose a scanner, start, control the running job. Polls, because the bridge only talks to the hub. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;
	// Only a per-viewer convenience: the job id, so that a reload keeps control of a running scan.
	const storageKey = `lab-hub.scan.job.${tenantId}`;

	let devices = $state<DmsScanDevice[] | null>(null);
	let deviceId = $state('');
	let choice = $state<ScanChoice | null>(null);
	let job = $state<DmsScanJob | null>(null);
	let resuming = $state(true);
	let busy = $state(false);
	let confirmCancel = $state(false);
	let heading = $state<HTMLElement | null>(null);
	let deviceSelect = $state<HTMLSelectElement | null>(null);
	let loadError = $state<string | null>(null);
	let actionError = $state<string | null>(null);

	// the operations guide (compose example in deploy/bridge); the page repeats its values, not its steps
	const guideUrl = 'https://github.com/MagicalWig34653/lab-hub/blob/main/docs/ANLEITUNG-SCAN-BRIDGE.md';
	const canSetUp = $derived(workspace.can(P.documentCreate) && workspace.can(P.sourceManage));
	const device = $derived(devices?.find((d) => d.id === deviceId) ?? null);
	const labels = $derived(deviceLabels(devices ?? []));
	const block = $derived(device ? startBlock(device) : null);
	const actions = $derived(job ? actionsFor(job) : null);
	const jobDevice = $derived(job ? labels[job.device_id] : undefined);

	// the question is moot once the scan can no longer be cancelled (finished, failed, uploading)
	$effect(() => {
		if (!actions?.cancel) confirmCancel = false;
	});

	// form and job card replace each other, and buttons come and go: keep the keyboard focus on what is shown now (WCAG 2.4.3)
	async function refocus() {
		await tick();
		(heading ?? deviceSelect)?.focus();
	}

	function remember(id: string | null) {
		try {
			if (id) localStorage.setItem(storageKey, id);
			else localStorage.removeItem(storageKey);
		} catch {
			// private mode: the page works without it
		}
	}

	function optionLabel(d: DmsScanDevice): string {
		const reason = startBlock(d);
		const name = labels[d.id];
		return reason === 'offline' ? tx('dms.scan.deviceOffline', { name }) : reason === 'busy' ? tx('dms.scan.deviceBusy', { name }) : name;
	}

	function select(next: DmsScanDevice) {
		deviceId = next.id;
		choice = defaultChoice(next);
	}

	async function refresh() {
		if (resuming) return resume();
		try {
			const current = job;
			if (current && isOpen(current)) {
				const next = await dmsScanApi.job(tenantId, current.id);
				if (job === current) {
					job = next; // a command answered in between is newer than this poll
					await tick();
					if (next.state !== current.state && document.activeElement === document.body) heading?.focus();
				}
			} else if (!current) {
				devices = (await dmsScanApi.devices(tenantId)).items;
				if (!devices.some((d) => d.id === deviceId)) {
					const first = devices.find((d) => !startBlock(d)) ?? devices[0];
					if (first) select(first);
				}
			}
			loadError = null;
		} catch (e) {
			loadError = errorMessage(e);
		}
	}

	async function resume() {
		let id: string | null = null;
		try {
			id = localStorage.getItem(storageKey);
		} catch {
			// private mode
		}
		if (id) {
			try {
				const found = await dmsScanApi.job(tenantId, id);
				if (isOpen(found)) job = found;
				else remember(null);
			} catch (e) {
				if (!(e instanceof ApiError && e.status === 404)) {
					loadError = errorMessage(e); // stay in "loading" and try again: the scan may still run
					return;
				}
				remember(null);
			}
		}
		// the device list is needed for names even while a job runs
		try {
			devices = (await dmsScanApi.devices(tenantId)).items;
		} catch (e) {
			loadError = errorMessage(e);
		}
		resuming = false;
		await refresh();
	}

	let timer: ReturnType<typeof setTimeout> | undefined;
	let stopped = false;
	function schedule() {
		if (stopped) return;
		clearTimeout(timer);
		timer = setTimeout(
			async () => {
				await refresh();
				schedule();
			},
			job && isOpen(job) ? 1500 : 5000
		);
	}
	void resume().then(schedule);
	onDestroy(() => {
		stopped = true;
		clearTimeout(timer);
	});

	async function run(action: () => Promise<DmsScanJob>) {
		busy = true;
		actionError = null;
		try {
			job = await action();
			remember(job.id);
			schedule();
		} catch (e) {
			actionError = errorMessage(e);
			await refresh();
		} finally {
			busy = false;
			void refocus();
		}
	}

	function start(event: SubmitEvent) {
		event.preventDefault();
		if (!device || !choice) return;
		const body = { device_id: device.id, ...choice };
		void run(() => dmsScanApi.create(tenantId, body));
	}

	async function reset() {
		job = null;
		actionError = null;
		remember(null);
		await refresh();
		schedule();
		await refocus();
	}

	const field = 'border-input bg-background w-full rounded-md border px-3 py-2 text-sm';
</script>

<PageHeader title={tx('dms.scan.title')} lead={tx('dms.scan.intro')} testid="scan-title" />
<ErrorBanner message={actionError ?? loadError} />
{#if loadError}
	<div class="mb-4 flex flex-wrap items-center gap-3">
		<Button type="button" variant="outline" onclick={() => void refresh()} data-testid="scan-retry">{tx('dms.scan.retry')}</Button>
		{#if job}<p class="text-muted-foreground text-sm">{tx('dms.scan.stale')}</p>{/if}
	</div>
	<p class="text-muted-foreground mb-4 text-sm" data-testid="scan-hint">{tx('dms.scan.hint')}</p>
{/if}

{#if resuming && !loadError}
	<p class="text-muted-foreground text-sm" role="status" data-testid="scan-loading">{tx('common.loading')}</p>
{:else if job}
	<section class="panel max-w-xl" aria-labelledby="scan-job-title">
		<h2 bind:this={heading} id="scan-job-title" tabindex="-1" class="panel-title mb-2" data-testid="scan-job-title">{tx(isOpen(job) ? 'dms.scan.jobTitle' : 'dms.scan.lastTitle')}</h2>
		{#if jobDevice}<p class="text-muted-foreground text-sm">{jobDevice}</p>{/if}
		<div role="status">
			<p class="mt-2" data-testid="scan-status" data-state={job.state}>
				{tx(job.command && job.command !== 'cancel' && isOpen(job) ? `dms.scan.sent.${job.command}` : statusKey(job))}
			</p>
			{#if job.state !== 'failed' && job.state !== 'cancelled'}
				<p class="mt-1 text-2xl font-semibold" data-testid="scan-pages">
					{tx(job.pages === 1 ? 'dms.scan.pages.one' : 'dms.scan.pages.many', { count: job.pages })}
				</p>
			{/if}
		</div>
		{#if job.state === 'waiting_for_page' && !job.command}<p class="text-muted-foreground mt-1 text-sm">{tx('dms.scan.autoFinish')}</p>{/if}
		{#if job.state === 'failed'}
			<p role="alert" class="text-destructive mt-2 text-sm" data-testid="scan-failure" data-code={job.error_code ?? ''}>{tx(failureKey(job.error_code))}</p>
		{/if}
		<div class="mt-4 flex flex-col gap-2 sm:flex-row sm:flex-wrap">
			{#if job.state === 'waiting_for_page'}
				<Button type="button" disabled={busy || !actions?.next} onclick={() => run(() => dmsScanApi.nextPage(tenantId, job!.id))} data-testid="scan-next">{tx('dms.scan.next')}</Button>
				<Button type="button" variant="outline" disabled={busy || !actions?.finish} onclick={() => run(() => dmsScanApi.finish(tenantId, job!.id))} data-testid="scan-finish">{tx('dms.scan.finish')}</Button>
			{/if}
			{#if !isOpen(job)}
				{#if job.document_id}<Button href={`/dms/${job.document_id}`} data-testid="scan-open">{tx('dms.scan.open')}</Button>{/if}
				<Button type="button" variant={job.document_id ? 'outline' : 'default'} onclick={reset} data-testid="scan-new">{tx('dms.scan.new')}</Button>
			{/if}
		</div>
		{#if isOpen(job) && job.state !== 'uploading'}
			<!-- apart from the page commands: cancelling throws the pages away -->
			<div class="mt-6 flex justify-end border-t pt-3">
				<Button type="button" variant="ghost" class="text-destructive hover:text-destructive" disabled={busy || !actions?.cancel} onclick={() => (confirmCancel = true)} data-testid="scan-cancel">{tx('dms.scan.cancel')}</Button>
			</div>
		{/if}
	</section>
	<ConfirmDialog
		open={confirmCancel}
		title={tx('dms.scan.cancelTitle')}
		confirmLabel={tx('dms.scan.cancelConfirm')}
		cancelLabel={tx('dms.scan.cancelKeep')}
		destructive
		disabled={busy}
		testid="scan-cancel-dialog"
		oncancel={() => (confirmCancel = false)}
		onconfirm={() => {
			confirmCancel = false;
			void run(() => dmsScanApi.cancel(tenantId, job!.id));
		}}
	>
		<p>{tx(job.pages === 0 ? 'dms.scan.cancelText.none' : job.pages === 1 ? 'dms.scan.cancelText.one' : 'dms.scan.cancelText.many', { count: job.pages })}</p>
	</ConfirmDialog>
{:else if devices && devices.length === 0}
	<section class="panel max-w-xl" aria-labelledby="scan-setup-title">
		<p class="text-sm" data-testid="scan-empty">{tx('dms.scan.empty')}</p>
		<div class="mt-4 text-sm" data-testid="scan-setup">
			<h2 id="scan-setup-title" class="panel-title mb-2">{tx('dms.scan.setup.title')}</h2>
			<ol class="list-decimal space-y-2 pl-5">
				<li>{tx('dms.scan.setup.run')}</li>
				<li>{tx('dms.scan.setup.token')}</li>
				<li>
					{tx('dms.scan.setup.env')}
					<a class="text-foreground block py-1 font-medium underline underline-offset-4" href={guideUrl} target="_blank" rel="noopener" data-testid="scan-setup-guide">{tx('dms.scan.setup.guide')}</a>
					<p class="mt-1">{tx('dms.scan.setup.values')}</p>
					<ul class="mt-1 space-y-1 font-mono text-xs break-all">
						<li>{`HUB_URL=${location.origin}`}</li>
						<li>{`HUB_TENANT_ID=${tenantId}`}</li>
					</ul>
					<p class="mt-2">{tx('dms.scan.setup.tokenFile')}</p>
				</li>
			</ol>
			<p class="text-muted-foreground mt-3">{tx('dms.scan.setup.doc')}</p>
			{#if !canSetUp}<p class="mt-3">{tx('dms.scan.setup.ask')}</p>{/if}
		</div>
		<div class="mt-4 flex flex-col gap-2 sm:flex-row sm:flex-wrap">
			{#if canSetUp}<Button href="/dms/tokens" data-testid="scan-setup-token">{tx('dms.scan.setup.toTokens')}</Button>{/if}
			<Button href="/dms" variant="outline" data-testid="scan-upload">{tx('dms.scan.upload')}</Button>
		</div>
	</section>
{:else if device && choice}
	<form class="panel max-w-xl space-y-4" onsubmit={start}>
		<label class="block text-sm font-medium">
			{tx('dms.scan.device')}
			<select bind:this={deviceSelect} class={`${field} mt-1 font-normal`} value={deviceId} onchange={(e) => select(devices!.find((d) => d.id === e.currentTarget.value)!)} data-testid="scan-device">
				{#each devices ?? [] as d (d.id)}
					<option value={d.id}>{optionLabel(d)}</option>
				{/each}
			</select>
		</label>
		{#if block === 'offline'}
			<p role="alert" class="text-destructive text-sm" data-testid="scan-offline">{tx('dms.scan.offline', { name: device.bridge_name })}</p>
		{:else}
			<p class="text-muted-foreground text-sm" data-testid="scan-bridge">{tx('dms.scan.bridgeOnline', { name: device.bridge_name })}</p>
			{#if block === 'busy'}
				<div class="space-y-2">
					<p role="status" class="text-sm" data-testid="scan-busy">{tx('dms.scan.busy')}</p>
					{#if device.job_id}
						<Button type="button" variant="outline" disabled={busy} onclick={() => run(() => dmsScanApi.job(tenantId, device!.job_id!))} data-testid="scan-take-over">{tx('dms.scan.takeOver')}</Button>
					{/if}
				</div>
			{/if}
		{/if}
		<label class="block text-sm font-medium">
			{tx('dms.scan.source')}
			<select class={`${field} mt-1 font-normal`} bind:value={choice.source} data-testid="scan-source">
				{#each device.capabilities.sources as source (source)}<option value={source}>{tx(`dms.scan.source.${source}`)}</option>{/each}
			</select>
		</label>
		<div class="grid gap-4 sm:grid-cols-2">
			<label class="block text-sm font-medium">
				{tx('dms.scan.resolution')}
				<select class={`${field} mt-1 font-normal`} bind:value={choice.resolution} data-testid="scan-resolution">
					{#each device.capabilities.resolutions as value (value)}<option {value}>{tx('dms.scan.dpi', { value })}</option>{/each}
				</select>
			</label>
			<label class="block text-sm font-medium">
				{tx('dms.scan.color')}
				<select class={`${field} mt-1 font-normal`} bind:value={choice.color} data-testid="scan-color">
					{#each device.capabilities.color_modes as color (color)}<option value={color}>{tx(`dms.scan.color.${color}`)}</option>{/each}
				</select>
			</label>
		</div>
		<Button working={busy} failed={!!actionError} type="submit" class="w-full sm:w-auto" disabled={busy || block !== null} data-testid="scan-start">{tx('dms.scan.start')}</Button>
	</form>
{/if}
