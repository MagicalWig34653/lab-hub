<script lang="ts">
	import { accessTitle, splitByReach } from '#lib/access';
	import { oauthApi, type OAuthGrant } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, t, tx } from '#lib/i18n/index.svelte';

	// AI clients the person connected via OAuth (MCP); revoking one ends all of its tokens at once. Shown on the token page,
	// and on the backup page when the document module (which owns the token page) is off.
	const mcpUrl = `${window.location.origin}/mcp`;
	let grants = $state<OAuthGrant[]>([]);
	let loading = $state(true);
	let error = $state<string | null>(null);
	let revokingGrant = $state<OAuthGrant | null>(null);
	let grantBusy = $state(false);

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
	<h2 id="grants-title" class="mb-1 text-base font-semibold">{tx('dms.tokens.grants.title')}</h2>
	<p class="text-muted-foreground mb-3 text-xs">{tx('dms.tokens.grants.lead')}</p>
	<p class="mb-3 text-sm">
		{tx('dms.tokens.grants.address')}
		<code class="bg-muted mt-1 block w-fit max-w-full rounded px-1.5 py-0.5 font-mono text-sm break-all select-all" data-testid="grants-mcp-url">{mcpUrl}</code>
	</p>
	<ErrorBanner message={error} />
	{#if loading}
		<div class="bg-muted h-12 animate-pulse rounded-xl motion-reduce:animate-none" aria-hidden="true"></div>
	{:else if grants.length === 0}
		<p class="panel text-muted-foreground text-center text-sm" data-testid="grants-empty">{tx('dms.tokens.grants.empty')}</p>
	{:else}
		<ul class="panel divide-y">
			{#each grants as grant (grant.id)}
				<li class="flex flex-wrap items-center justify-between gap-2 py-2" data-testid="grant-row">
					<span class="text-sm">
						<span class="font-medium">{grant.client_name}</span>
						{#each reaches(grant) as line (line)}<span class="text-muted-foreground block text-xs">{line}</span>{/each}
						<span class="text-muted-foreground block text-xs">{t('access.lastUsed', { last: grant.last_used_at ? formatDateTime(grant.last_used_at, i18n.locale) : tx('dms.tokens.neverUsed') })}</span>
					</span>
					<Button type="button" size="sm" variant="outline" aria-label={tx('dms.tokens.revokeNamed', { name: grant.client_name })} onclick={() => (revokingGrant = grant)} data-testid="grant-revoke">{tx('dms.tokens.revoke')}</Button>
				</li>
			{/each}
		</ul>
	{/if}
</section>

<ConfirmDialog
	open={revokingGrant !== null}
	title={tx('dms.tokens.revoke')}
	confirmLabel={tx('dms.tokens.revoke')}
	destructive
	busy={grantBusy}
	testid="grant-revoke-dialog"
	onconfirm={confirmRevokeGrant}
	oncancel={() => (revokingGrant = null)}
>
	<p class="text-sm">{tx('dms.tokens.grants.revokeText', { name: revokingGrant?.client_name ?? '' })}</p>
</ConfirmDialog>
