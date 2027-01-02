<script module lang="ts">
	/** The company just founded or joined. Opening it builds the page anew, so this outlives the component. */
	let arrived = $state<{ kind: 'founded' | 'joined'; name: string } | null>(null);
</script>

<script lang="ts">
	import { onMount } from 'svelte';
	import FilePlus from '@lucide/svelte/icons/file-plus-2';
	import Upload from '@lucide/svelte/icons/upload';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { beforeNavigate } from '$app/navigation';
	import { meApi } from '#lib/api/client';
	import * as Alert from '#lib/components/ui/alert';
	import CompanyStart from '#lib/components/app/CompanyStart.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, t } from '#lib/i18n/index.svelte';
	import ProcessingCard from '#lib/modules-impl/dms/ProcessingCard.svelte';
	import ForeignOrderCard from '#lib/modules-impl/invoice/ForeignOrderCard.svelte';
	import OpenItems from '#lib/modules-impl/invoice/OpenItems.svelte';
	import RecentDocumentsCard from '#lib/modules-impl/invoice/RecentDocumentsCard.svelte';
	import { session } from '#lib/session.svelte';
	import { workspace } from '#lib/workspace.svelte';

	/** Below this many unused recovery codes the dashboard asks the user to create new ones. */
	const RECOVERY_LOW = 3;
	/** After this long the page stops waiting for the code status; a later answer is dropped so nothing moves. */
	const RECOVERY_WAIT_MS = 8000;
	/** Fast answers show no placeholder, so it does not flicker. */
	const PLACEHOLDER_DELAY_MS = 200;

	beforeNavigate(() => (arrived = null));

	let error = $state<string | null>(null);
	let pending = $state(false);
	let recoveryRemaining = $state<number | null>(null);
	// The warning sits between tappable things; whatever follows it waits for the answer so nothing jumps away.
	let recoveryChecked = $state(false);
	let showPlaceholder = $state(false);

	const tenants = $derived(session.current?.memberships ?? []);
	const invoices = $derived(workspace.moduleEffective('invoice') && workspace.can('invoice.document.read'));
	const documents = $derived(workspace.moduleEffective('dms') && workspace.can('dms.document.read'));
	const canCreate = $derived(workspace.moduleEffective('invoice') && workspace.can('invoice.document.create'));
	const canUpload = $derived(workspace.moduleEffective('dms') && workspace.can('dms.document.create'));

	const hasContent = $derived(invoices || documents || canCreate || canUpload);
	const anyModuleOn = $derived(workspace.moduleEffective('invoice') || workspace.moduleEffective('dms'));
	const canManageModules = $derived(workspace.can('tenant.module.manage'));
	// Only once the workspace is loaded, so the explanation does not flash while modules are still arriving.
	const showEmpty = $derived(!!workspace.activeId && !!workspace.modules && !!workspace.detail && !workspace.loading && !hasContent);

	async function loadRecoveryStatus() {
		try {
			const timeout = new Promise<null>((resolve) => setTimeout(resolve, RECOVERY_WAIT_MS, null));
			recoveryRemaining = (await Promise.race([meApi.recoveryCodeStatus(), timeout]))?.remaining ?? null;
		} catch {
			recoveryRemaining = null; // the hint is optional
		} finally {
			recoveryChecked = true;
		}
	}

	// A recovery (emergency) session may only add a passkey until it has been upgraded.
	onMount(() => {
		if (!session.isRecovery) void loadRecoveryStatus();
		const timer = setTimeout(() => (showPlaceholder = true), PLACEHOLDER_DELAY_MS);
		return () => clearTimeout(timer);
	});

	async function addPasskey() {
		pending = true;
		error = null;
		try {
			await session.addPasskey(t('dashboard.recovery.passkeyName'));
			await workspace.init();
			void loadRecoveryStatus();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			pending = false;
		}
	}
</script>

<svelte:head><title>{t('dashboard.title')} · {t('app.name')}</title></svelte:head>

<div class="mb-7">
	<h1 class="page-title" data-testid="dashboard-heading">
		{t(tenants.length === 0 && !session.isRecovery ? 'start.welcome' : 'dashboard.greeting', { name: session.current?.user.display_name ?? '' })}
	</h1>
	{#if tenants.length > 0 || session.isRecovery}<p class="text-muted-foreground mt-1">{t('dashboard.subtitle')}</p>{/if}
</div>

{#if error}
	<div role="alert" class="mb-4">
		<Alert.Root variant="destructive"><Alert.Description>{error}</Alert.Description></Alert.Root>
	</div>
{/if}

{#if session.isRecovery}
	<Alert.Root class="mb-4" data-testid="recovery-banner">
		<Alert.Title>{t('dashboard.recovery.title')}</Alert.Title>
		<Alert.Description>
			<p>{t('dashboard.recovery.text')}</p>
			<Button class="mt-2" disabled={pending} onclick={addPasskey} data-testid="recovery-add-passkey">
				{t('dashboard.recovery.addPasskey')}
			</Button>
		</Alert.Description>
	</Alert.Root>
{:else}
	{#if arrived}
		<Alert.Root class="mb-5" role="status" data-testid="company-arrived">
			<Alert.Description>{t(`start.${arrived.kind}`, { company: arrived.name })}</Alert.Description>
		</Alert.Root>
	{/if}
	<CompanyStart onjoined={(notice) => (arrived = notice)} />
	{#if canCreate || canUpload}
		<nav class="mb-5 flex flex-wrap gap-3 max-sm:flex-col" aria-label={t('dashboard.quick.title')} data-testid="quick-actions">
			{#if canCreate}
				<Button size="lg" href="/invoice/new" data-testid="quick-new-document"><FilePlus class="size-4" aria-hidden="true" />{t('dashboard.quick.newDocument')}</Button>
			{/if}
			{#if canUpload}
				<Button size="lg" variant="outline" href="/dms?add=1" data-testid="quick-upload"><Upload class="size-4" aria-hidden="true" />{t('dashboard.quick.upload')}</Button>
			{/if}
		</nav>
	{/if}
	{#if recoveryRemaining !== null && recoveryRemaining < RECOVERY_LOW}
		{@const none = recoveryRemaining === 0}
		<div
			class="mb-5 flex flex-wrap items-center gap-x-4 gap-y-3 rounded-[10px] p-4 md:px-6 {none ? 'bg-destructive/10' : 'bg-warning text-warning-foreground'}"
			role={none ? 'alert' : 'status'}
			data-testid="recovery-hint"
			data-level={none ? 'none' : 'low'}
		>
			<TriangleAlert class="size-5 shrink-0 {none ? 'text-destructive' : ''}" aria-hidden="true" />
			<div class="min-w-0 flex-1 basis-60">
				<p class="font-semibold">{t(none ? 'dashboard.recoveryHint.titleNone' : 'dashboard.recoveryHint.title')}</p>
				<p class="text-sm">
					{none
						? t('dashboard.recoveryHint.textNone')
						: recoveryRemaining === 1
							? t('dashboard.recoveryHint.textOne')
							: t('dashboard.recoveryHint.text', { count: recoveryRemaining })}
				</p>
			</div>
			<Button class="max-sm:w-full {none ? '' : 'bg-warning-foreground text-warning hover:bg-warning-foreground/90'}" href="/settings/security">{t(none ? 'recovery.generate' : 'dashboard.recoveryHint.link')}</Button>
		</div>
	{/if}
	<div class="relative">
		{#if !recoveryChecked && showPlaceholder}
			<div class="absolute inset-x-0 top-0" role="status" data-testid="dashboard-loading">
				<span class="sr-only">{t('common.loading')}</span>
				<div class="grid grid-cols-3 gap-3 md:gap-4" aria-hidden="true">
					{#each [1, 2, 3] as tile (tile)}<div class="bg-muted h-28 rounded-[10px] motion-safe:animate-pulse"></div>{/each}
				</div>
				<div class="mt-5 grid gap-4 min-[1101px]:grid-cols-2" aria-hidden="true">
					{#each [1, 2] as card (card)}<div class="bg-muted h-52 rounded-[10px] motion-safe:animate-pulse"></div>{/each}
				</div>
			</div>
		{/if}
		<!-- Hidden instead of unmounted: the cards below load their data in the meantime. -->
		<div class:invisible={!recoveryChecked}>
			{#if showEmpty}
				<section class="rounded-[10px] border p-5 md:p-6" data-testid="dashboard-empty" aria-labelledby="dashboard-empty-title">
					<h2 id="dashboard-empty-title" class="text-lg font-semibold">
						{t(anyModuleOn ? 'dashboard.empty.noAccessTitle' : 'dashboard.empty.noModuleTitle')}
					</h2>
					<p class="text-muted-foreground mt-2 max-w-prose">
						{t(anyModuleOn ? 'dashboard.empty.noAccessText' : canManageModules ? 'dashboard.empty.noModuleText' : 'dashboard.empty.noModuleTextMember')}
					</p>
					{#if !anyModuleOn && canManageModules}
						<Button class="mt-4 max-sm:w-full" size="lg" href="/settings/modules">{t('dashboard.empty.openModules')}</Button>
					{/if}
				</section>
			{/if}
			{#if workspace.activeId}
				{#key workspace.activeId}
					{#if invoices && workspace.can('invoice.payment.read')}
						<OpenItems tenant={workspace.activeId} />
					{/if}
					<div class="grid gap-4 min-[1101px]:grid-cols-2">
						{#if invoices}
							<RecentDocumentsCard tenant={workspace.activeId} />
							<ForeignOrderCard tenant={workspace.activeId} />
						{/if}
						{#if documents}
							<div class="min-[1101px]:col-span-2"><ProcessingCard tenant={workspace.activeId} /></div>
						{/if}
					</div>
				{/key}
			{/if}
		</div>
	</div>
{/if}
