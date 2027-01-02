<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { onDestroy } from 'svelte';
	import { apiTokenApi, type ApiToken } from '#lib/api/client';
	import ConnectedClients from '#lib/components/app/ConnectedClients.svelte';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import Skeleton from '#lib/components/app/Skeleton.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { BRIDGE_SCOPE, MCP_SCOPES, P, TOKEN_SCOPE } from './permissions';

	/** Personal API tokens for the share/scan API (scope `dms.upload`). The plain token is shown exactly once, after creating. */
	let tokens = $state<ApiToken[]>([]);
	const tenantName = (id: string | null | undefined) => workspace.memberships.find((m) => m.tenant_id === id)?.name ?? '';
	const activeTenantName = $derived(tenantName(workspace.activeId));
	let loading = $state(true);
	let error = $state<string | null>(null);
	let loadError = $state<string | null>(null);
	let name = $state('');
	let days = $state('365');
	let scope = $state<'upload' | 'bridge' | 'mcp'>('upload');
	const mcpUrl = `${window.location.origin}/mcp`;
	const mcpHint = $derived(tx('dms.tokens.mcpHint', { url: mcpUrl }));
	let busy = $state(false);
	let submitted = $state(false);
	/** The one-time plain token. Cleared on dismiss and when the page is left; never stored anywhere else. */
	let fresh = $state<{ id: string; name: string; token: string; tenant: string } | null>(null);
	let copied = $state<'ok' | 'failed' | null>(null);
	let revoking = $state<ApiToken | null>(null);
	let revokeBusy = $state(false);
	let revokeError = $state<string | null>(null);

	// A number input bound with bind:value yields a number (null when empty), so normalise first.
	const daysValid = $derived(/^\d+$/.test(String(days ?? '').trim()) && Number(days) >= 1 && Number(days) <= 730);
	/** The permission in the words of the choice above; the stored scope codes never reach the screen. */
	const scopeName = (scopes: string[]) =>
		tx(scopes.includes(BRIDGE_SCOPE) ? 'dms.tokens.scope.bridge' : scopes.includes(TOKEN_SCOPE) ? 'dms.tokens.scope.upload' : 'dms.tokens.scope.mcp');

	const nameValid = $derived(name.trim().length > 0);

	async function load() {
		try {
			tokens = (await apiTokenApi.list()).items;
			loadError = null;
		} catch (e) {
			loadError = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	void load();
	onDestroy(() => (fresh = null));

	const stateOf = (token: ApiToken): 'revoked' | 'expired' | 'active' =>
		token.revoked_at ? 'revoked' : new Date(token.expires_at).getTime() <= Date.now() ? 'expired' : 'active';

	async function create(event: SubmitEvent) {
		event.preventDefault();
		submitted = true;
		if (!nameValid || !daysValid) return;
		busy = true;
		error = null;
		try {
			const created = await apiTokenApi.create({
				name: name.trim(),
				expires_in_days: Number(days),
				// a bridge also uploads what it scans, and works in exactly this tenant
				// every token works in exactly one tenant: the one that is active now
				tenant_id: workspace.activeId!,
				scopes: scope === 'bridge' ? [BRIDGE_SCOPE, TOKEN_SCOPE] : scope === 'mcp' ? [...MCP_SCOPES] : [TOKEN_SCOPE]
			});
			fresh = created.token ? { id: created.id, name: created.name, token: created.token, tenant: activeTenantName } : null;
			copied = null;
			name = '';
			submitted = false;
			await load();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	async function copy() {
		if (!fresh) return;
		try {
			await navigator.clipboard.writeText(fresh.token);
			copied = 'ok';
		} catch {
			copied = 'failed';
		}
	}

	async function confirmRevoke() {
		if (!revoking) return;
		revokeBusy = true;
		revokeError = null;
		try {
			await apiTokenApi.revoke(revoking.id);
			if (fresh?.id === revoking.id) fresh = null;
			revoking = null;
			await load();
		} catch (e) {
			revokeError = errorMessage(e);
		} finally {
			revokeBusy = false;
		}
	}
</script>

<PageHeader title={tx('dms.tokens.title')} lead={tx('dms.tokens.intro')} testid="tokens-title">
	<p class="mt-1 text-sm"><a class="text-ui-accent-ink underline" href="/dms/scanner" data-touch data-testid="tokens-to-scanner">{tx('dms.tokens.toScanner')}</a></p>
</PageHeader>
<ErrorBanner message={loadError} onRetry={load} />
<ErrorBanner message={error} />

{#if fresh}
	<section class="bg-warning text-warning-foreground mb-5 rounded-lg p-4" aria-labelledby="token-fresh-title" data-testid="token-fresh">
		<h2 id="token-fresh-title" class="mb-1 text-base font-semibold">{tx('dms.tokens.freshTitle', { name: fresh.name })}</h2>
		<p class="mb-2 text-sm font-medium" role="alert">{tx('dms.tokens.freshWarning')}</p>
		<p class="mb-2 text-sm" data-testid="token-fresh-tenant">{tx('dms.tokens.freshTenant', { tenant: fresh.tenant })}</p>
		<p class="bg-card text-foreground rounded-md p-2 font-mono text-sm break-all select-all" data-testid="token-plain">{fresh.token}</p>
		<div class="mt-3 flex flex-wrap items-center gap-2">
			<Button type="button" class="bg-warning-foreground text-warning hover:bg-warning-foreground/90" onclick={copy} data-testid="token-copy">{tx('dms.tokens.copy')}</Button>
			<Button type="button" variant="outline" class="bg-card text-foreground dark:bg-card" onclick={() => ((fresh = null), (copied = null))} data-testid="token-dismiss">{tx('dms.tokens.dismiss')}</Button>
			{#if copied === 'ok'}<span role="status" class="text-sm" data-testid="token-copied">{tx('dms.tokens.copied')}</span>{/if}
			{#if copied === 'failed'}<span role="alert" class="text-sm font-semibold">{tx('dms.tokens.copyFailed')}</span>{/if}
		</div>
	</section>
{/if}

<form onsubmit={create} class="mb-5 flex flex-wrap items-end gap-3 panel" novalidate data-testid="token-form">
	<label class="text-sm">
		<span class="mb-1 block">{tx('dms.tokens.name')}</span>
		<Input class="w-64" bind:value={name} maxlength={80} aria-invalid={submitted && !nameValid} data-testid="token-name" />
	</label>
	<label class="max-w-full min-w-0 text-sm">
		<span class="mb-1 block">{tx('dms.tokens.scope')}</span>
		<select class="border-input bg-background h-10 w-full min-w-0 rounded-lg border px-2.5 text-sm" bind:value={scope} data-testid="token-scope">
			<option value="upload">{tx('dms.tokens.scope.upload')}</option>
			{#if workspace.can(P.sourceManage)}<option value="bridge">{tx('dms.tokens.scope.bridge')}</option>{/if}
			<option value="mcp">{tx('dms.tokens.scope.mcp')}</option>
		</select>
	</label>
	<label class="text-sm">
		<span class="mb-1 block">{tx('dms.tokens.expiresInDays')}</span>
		<Input class="w-28" type="number" min="1" max="730" bind:value={days} aria-invalid={submitted && !daysValid} data-testid="token-days" />
	</label>
	<Button working={busy} failed={!!error} type="submit" disabled={busy} data-testid="token-create">{tx('dms.tokens.create')}</Button>
</form>
{#if submitted && (!nameValid || !daysValid)}
	<p role="alert" class="text-destructive mb-3 text-sm" data-testid="token-problem">{tx(nameValid ? 'dms.tokens.daysInvalid' : 'dms.tokens.nameRequired')}</p>
{/if}
<p class="text-muted-foreground mb-4 text-xs" data-testid="token-hint">{tx('dms.tokens.hint', { tenant: activeTenantName })}</p>
{#if scope === 'mcp'}
	<p class="text-muted-foreground mb-4 text-xs" data-testid="token-mcp-hint">{mcpHint}</p>
{/if}

{#if loading}
	<Skeleton />
{:else if loadError && tokens.length === 0}
{:else if tokens.length === 0}
	<p class="panel text-muted-foreground text-center text-sm" data-testid="tokens-empty">{tx('dms.tokens.empty')}</p>
{:else}
	<div class="panel overflow-x-auto">
		<table class="table-cards w-full text-left text-sm" data-testid="tokens-table">
			<caption class="sr-only">{tx('dms.tokens.title')}</caption>
			<thead>
				<tr class="text-muted-foreground border-b">
					<th scope="col" class="py-2 pr-3">{tx('dms.tokens.name')}</th>
					<th scope="col" class="py-2 pr-3">{tx('dms.tokens.scope')}</th>
					<th scope="col" class="py-2 pr-3">{tx('dms.tokens.tenant')}</th>
					<th scope="col" class="py-2 pr-3">{tx('dms.tokens.created')}</th>
					<th scope="col" class="py-2 pr-3">{tx('dms.tokens.expires')}</th>
					<th scope="col" class="py-2 pr-3">{tx('dms.tokens.lastUsed')}</th>
					<th scope="col" class="py-2 pr-3">{tx('dms.tokens.state')}</th>
					<th scope="col" class="py-2"><span class="sr-only">{tx('dms.actions.title')}</span></th>
				</tr>
			</thead>
			<tbody>
				{#each tokens as token (token.id)}
					{@const state = stateOf(token)}
					<tr class="border-b align-top" data-testid="token-row" data-state={state}>
						<td class="py-2 pr-3 font-medium">{token.name}</td>
						<td data-label={tx('dms.tokens.scope')} class="py-2 pr-3">{scopeName(token.scopes)}</td>
						<td data-label={tx('dms.tokens.tenant')} class="py-2 pr-3" data-testid="token-tenant">{tenantName(token.tenant_id) || tx('dms.tokens.tenantNone')}</td>
						<td data-label={tx('dms.tokens.created')} class="py-2 pr-3">{formatDateTime(token.created_at, i18n.locale)}</td>
						<td data-label={tx('dms.tokens.expires')} class="py-2 pr-3">{formatDateTime(token.expires_at, i18n.locale)}</td>
						<td data-label={tx('dms.tokens.lastUsed')} class="py-2 pr-3">{token.last_used_at ? formatDateTime(token.last_used_at, i18n.locale) : tx('dms.tokens.neverUsed')}</td>
						<td data-label={tx('dms.tokens.state')} class="py-2 pr-3" data-testid="token-state">
							{tx(state === 'active' ? 'dms.tokens.state.active' : state === 'revoked' ? 'dms.tokens.state.revoked' : 'dms.tokens.state.expired')}
						</td>
						<td class="py-2">
							{#if state === 'active'}
								<Button
									type="button"
									size="sm"
									variant="outline"
									aria-label={tx('dms.tokens.revokeNamed', { name: token.name })}
									onclick={() => ((revoking = token), (revokeError = null))}
									data-testid="token-revoke"
								>
									{tx('dms.tokens.revoke')}
								</Button>
							{/if}
						</td>
					</tr>
				{/each}
			</tbody>
		</table>
	</div>
{/if}

<ConnectedClients />

<ConfirmDialog
	open={revoking !== null}
	title={tx('dms.tokens.revoke')}
	confirmLabel={tx('dms.tokens.revoke')}
	destructive
	busy={revokeBusy}
	error={revokeError}
	testid="token-revoke-dialog"
	onconfirm={confirmRevoke}
	oncancel={() => (revoking = null)}
>
	<p>{tx('dms.tokens.revokeText', { name: revoking?.name ?? '' })}</p>
</ConfirmDialog>
