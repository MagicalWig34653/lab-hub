<script lang="ts">
	import { page } from '$app/state';
	import { accessTitle } from '#lib/access';
	import { ApiError, oauthApi, type OAuthConsent } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { errorMessage, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { moduleLabel } from '#lib/modules/label';
	import { workspace } from '#lib/workspace.svelte';

	// Karte 7D0C2DE4: an AI client (MCP) asked for access; /oauth/authorize sent the browser here. The signed-in person picks the access (and the
	// tenant, where it limits something) and confirms; the hub answers with the address that leads back to the client (code + state). The hub checks every value again.
	const id = page.url.searchParams.get('request') ?? '';
	const valid = /^[0-9a-fA-F-]{36}$/.test(id);

	let consent = $state<OAuthConsent | null>(null);
	let chosen = $state<Record<string, boolean>>({});
	let tenant = $state(workspace.activeId ?? workspace.memberships[0]?.tenant_id ?? '');
	let phase = $state<'loading' | 'ask' | 'busy' | 'done' | 'denied' | 'gone'>('loading');
	let error = $state<string | null>(null);
	const tenantName = $derived(workspace.memberships.find((m) => m.tenant_id === tenant)?.name ?? '');

	/** Instance-wide access is always on offer, all other access only where its module is on in the chosen company. */
	const offered = $derived(consent?.scopes.filter((s) => s.instance || s.tenants.includes(tenant)) ?? []);

	/** What is no longer on offer is no longer chosen; what is newly on offer starts with the hub's suggestion. */
	function follow() {
		chosen = Object.fromEntries(offered.map((s) => [s.name, chosen[s.name] ?? s.selected]));
	}

	async function load() {
		if (!valid) return (phase = 'gone');
		try {
			consent = await oauthApi.request(id);
			follow();
			phase = 'ask';
		} catch {
			phase = 'gone';
		}
	}
	void load();

	const selected = $derived(Object.entries(chosen).filter(([, on]) => on).map(([name]) => name));

	// Each section states its own reach; the tenant is only chosen where it limits something.
	const reaches = $derived(
		[
			{ key: 'instance', heading: 'oauthConsent.reachInstance' as const, asked: consent?.scopes.some((s) => s.instance), scopes: offered.filter((s) => s.instance) },
			{ key: 'tenant', heading: 'oauthConsent.reachTenant' as const, asked: consent?.scopes.some((s) => !s.instance), scopes: offered.filter((s) => !s.instance) }
		].filter((r) => r.asked)
	);

	/** A module was switched off while the page was open: name it and the access it takes along, then show what is left. */
	async function explainDisabled(e: ApiError) {
		const modules = [...new Set(e.fieldErrors.map((f) => moduleLabel(f.code)))].map((name) => t('oauthConsent.quoted', { name })).join(', ');
		const access = e.fieldErrors.map((f) => accessTitle(f.field, t)).join(', ');
		error = t('oauthConsent.moduleOff', { modules, tenant: tenantName, access });
		await load();
	}

	async function decide(approve: boolean) {
		phase = 'busy';
		error = null;
		try {
			const answer = await oauthApi.decide(id, approve ? { approve, tenant_id: tenant, scopes: selected } : { approve });
			phase = approve ? 'done' : 'denied';
			window.location.assign(answer.redirect_to);
		} catch (e) {
			if (e instanceof ApiError && e.code === 'module_disabled' && e.fieldErrors.length) return explainDisabled(e);
			error = e instanceof ApiError && e.code === 'forbidden' ? t('oauthConsent.tenantPermission') : errorMessage(e);
			phase = 'ask';
		}
	}
</script>

<svelte:head><title>{t('oauthConsent.title')} · {t('app.name')}</title></svelte:head>

<PageHeader title={t('oauthConsent.title')} />
<Card.Root class="max-w-xl" data-testid="oauth-consent">
	{#if phase === 'loading'}
		<Card.Content class="space-y-3 pt-6" data-testid="oauth-loading">
			<span class="sr-only">{t('common.loading')}</span>
			{#each ['h-6 w-3/4', 'h-24', 'h-9 w-48'] as shape (shape)}
				<div class={`bg-muted animate-pulse rounded-lg motion-reduce:animate-none ${shape}`} aria-hidden="true"></div>
			{/each}
		</Card.Content>
	{:else if phase === 'gone' || !consent}
		<Card.Content class="pt-6"><p data-testid="oauth-gone">{t(valid ? 'oauthConsent.gone' : 'oauthConsent.invalid')}</p></Card.Content>
	{:else if phase === 'done' || phase === 'denied'}
		<Card.Content class="pt-6"><p data-testid="oauth-done">{t('oauthConsent.done')}</p></Card.Content>
	{:else}
		<Card.Header>
			<Card.Title>
				<h2 class="panel-title" data-testid="oauth-lead">{t('oauthConsent.lead', { client: consent.client_name, host: consent.redirect_host })}</h2>
			</Card.Title>
			<Card.Description>{t('oauthConsent.unverified')}</Card.Description>
		</Card.Header>
		<Card.Content class="space-y-4">
			<ErrorBanner message={error} />
			{#if reaches.length}<h3 class="text-sm font-medium">{t('oauthConsent.scopes')}</h3>{/if}
			{#each reaches as reach (reach.key)}
				<fieldset class="space-y-3 rounded-lg border p-3" data-testid={`oauth-reach-${reach.key}`}>
					<legend class="px-1 text-sm font-medium">{t(reach.heading)}</legend>
					{#if reach.key === 'tenant'}
						<label class="flex flex-col gap-1 text-sm">
							<span>{t('oauthConsent.tenant')}</span>
							<select class="bg-background text-foreground h-9 rounded-lg border px-2 text-sm" bind:value={tenant} onchange={follow} data-testid="oauth-tenant">
								{#each workspace.memberships as membership (membership.tenant_id)}
									<option value={membership.tenant_id}>{membership.name}</option>
								{/each}
							</select>
							<span class="text-muted-foreground text-xs">{t('oauthConsent.tenantHint')}</span>
						</label>
					{/if}
					{#each reach.scopes as scope (scope.name)}
						<label class="flex items-start gap-2 text-sm">
							<input type="checkbox" class="mt-1" bind:checked={chosen[scope.name]} data-testid={`oauth-scope-${scope.name}`} />
							<span>
								<span class="block">{accessTitle(scope.name, t)}</span>
								<span class="text-muted-foreground block text-xs">{t(`access.${scope.name}.text` as MessageKey)}</span>
							</span>
						</label>
					{:else}
						<p class="text-sm" role="status" data-testid="oauth-no-module">{t('oauthConsent.noModule', { tenant: tenantName })}</p>
					{/each}
				</fieldset>
			{/each}
			{#if consent.scopes.length === 0}<p class="text-sm" role="status" data-testid="oauth-nothing">{t('oauthConsent.nothing')}</p>
			{:else if offered.length > 0 && selected.length === 0}<p class="text-destructive text-xs" role="status">{t('oauthConsent.noScope')}</p>{/if}
			<p class="text-sm" data-testid="oauth-data-note">{t('oauthConsent.dataNote')}</p>
			<div class="flex flex-wrap gap-2">
				<Button onclick={() => decide(true)} disabled={phase === 'busy' || !tenant || selected.length === 0} data-testid="oauth-allow">{t('oauthConsent.allow')}</Button>
				<Button variant="outline" onclick={() => decide(false)} disabled={phase === 'busy'} data-testid="oauth-deny">{t('oauthConsent.deny')}</Button>
			</div>
		</Card.Content>
	{/if}
</Card.Root>
