<script lang="ts">
	import { accessTitle, splitByReach } from '#lib/access';
	import { oauthApi, type OAuthGrant } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, t } from '#lib/i18n/index.svelte';

	// AI clients the person connected via OAuth (MCP); revoking one ends all of its tokens at once.
	// The token and backup pages can host the list. Apps and Devices provides it when neither page is accessible.
	const mcpUrl = `${window.location.origin}/mcp`;
	let grants = $state<OAuthGrant[]>([]);
	let loading = $state(true);
	let error = $state<string | null>(null);
	let revokingGrant = $state<OAuthGrant | null>(null);
	let grantBusy = $state(false);
	let editing = $state<OAuthGrant | null>(null);
	/** Rights that stay ticked in the dialog; it can only take rights away. */
	let kept = $state<Record<string, boolean>>({});
	let editError = $state<string | null>(null);
	const withdrawn = $derived(editing?.scopes.filter((s) => !kept[s]) ?? []);
	const endsConnection = $derived(editing !== null && withdrawn.length === editing.scopes.length);

	async function load() {
		try {
			grants = (await oauthApi.grants()).items;
			error = null;
		} catch (e) {
			error = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	void load();

	/** One line per reach: what the client may do in the whole instance and what in the tenant it was connected for. */
	function reaches(grant: OAuthGrant): string[] {
		const { instance, tenant } = splitByReach(grant.scopes);
		const titles = (scopes: string[]) => scopes.map((s) => accessTitle(s, t)).join(', ');
		return [
			...(instance.length ? [t('access.reach.instance', { access: titles(instance) })] : []),
			...(tenant.length ? [t('access.reach.tenant', { tenant: grant.tenant_name, access: titles(tenant) })] : [])
		];
	}

	function edit(grant: OAuthGrant) {
		kept = Object.fromEntries(grant.scopes.map((s) => [s, true]));
		editError = null;
		editing = grant;
	}

	async function confirmEdit() {
		if (!editing) return;
		grantBusy = true;
		editError = null;
		try {
			await oauthApi.withdrawScopes(editing.id, withdrawn);
			editing = null;
			await load();
		} catch (e) {
			editError = errorMessage(e);
		} finally {
			grantBusy = false;
		}
	}

	async function confirmRevokeGrant() {
		if (!revokingGrant) return;
		grantBusy = true;
		try {
			await oauthApi.revokeGrant(revokingGrant.id);
			revokingGrant = null;
			await load();
		} catch (e) {
			error = errorMessage(e);
			revokingGrant = null;
		} finally {
			grantBusy = false;
		}
	}
</script>

<section class="mt-8" aria-labelledby="grants-title" data-testid="grants">
	<h2 id="grants-title" class="mb-1 text-base font-semibold">{t('clients.title')}</h2>
	<p class="text-muted-foreground mb-3 text-xs">{t('clients.lead')}</p>
	<p class="mb-3 text-sm">
		{t('clients.address')}
		<code class="bg-muted mt-1 block w-fit max-w-full rounded px-1.5 py-0.5 font-mono text-sm break-all select-all" data-testid="grants-mcp-url">{mcpUrl}</code>
	</p>
	<ErrorBanner message={error} />
	{#if loading}
		<div class="bg-muted h-12 animate-pulse rounded-xl motion-reduce:animate-none" aria-hidden="true"></div>
	{:else if grants.length === 0 && !error}
		<p class="panel text-muted-foreground text-center text-sm" data-testid="grants-empty">{t('clients.empty')}</p>
	{:else if grants.length > 0}
		<ul class="panel divide-y">
			{#each grants as grant (grant.id)}
				<li class="flex flex-wrap items-center justify-between gap-2 py-2" data-testid="grant-row">
					<span class="text-sm">
						<span class="font-medium">{grant.client_name}</span>
						{#each reaches(grant) as line (line)}<span class="text-muted-foreground block text-xs">{line}</span>{/each}
						<span class="text-muted-foreground block text-xs">{t('access.lastUsed', { last: grant.last_used_at ? formatDateTime(grant.last_used_at, i18n.locale) : t('clients.neverUsed') })}</span>
					</span>
					<span class="flex flex-wrap gap-2">
						<Button type="button" size="sm" variant="outline" aria-label={t('clients.editNamed', { name: grant.client_name })} onclick={() => edit(grant)} data-testid="grant-edit">{t('clients.edit')}</Button>
						<Button type="button" size="sm" variant="outline" aria-label={t('clients.revokeNamed', { name: grant.client_name })} onclick={() => (revokingGrant = grant)} data-testid="grant-revoke">{t('clients.revoke')}</Button>
					</span>
				</li>
			{/each}
		</ul>
	{/if}
</section>

<ConfirmDialog
	open={revokingGrant !== null}
	title={t('clients.revoke')}
	confirmLabel={t('clients.revoke')}
	destructive
	busy={grantBusy}
	testid="grant-revoke-dialog"
	onconfirm={confirmRevokeGrant}
	oncancel={() => (revokingGrant = null)}
>
	<p class="text-sm">{t('clients.revokeText', { name: revokingGrant?.client_name ?? '' })}</p>
</ConfirmDialog>

<ConfirmDialog
	open={editing !== null}
	title={t('clients.editNamed', { name: editing?.client_name ?? '' })}
	confirmLabel={t(endsConnection ? 'clients.revoke' : 'clients.withdraw')}
	destructive={endsConnection}
	busy={grantBusy}
	disabled={withdrawn.length === 0}
	error={editError}
	testid="grant-edit-dialog"
	onconfirm={confirmEdit}
	oncancel={() => (editing = null)}
>
	<p>{t('clients.editText')}</p>
	<ul class="space-y-1">
		{#each editing?.scopes ?? [] as scope (scope)}
			<li>
				<label class="flex min-h-11 items-center gap-2 sm:min-h-8">
					<input type="checkbox" bind:checked={kept[scope]} disabled={grantBusy} data-testid={`grant-scope-${scope}`} />
					<span>{accessTitle(scope, t)}</span>
				</label>
			</li>
		{/each}
	</ul>
	{#if endsConnection}<p role="status" data-testid="grant-edit-last">{t('clients.editLast')}</p>{/if}
</ConfirmDialog>
