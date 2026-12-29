<script module lang="ts">
	/** What was just done. Opening another company builds the page anew, so this outlives the component. */
	let notice = $state<{ kind: 'created' | 'left'; name: string } | null>(null);
</script>

<script lang="ts">
	import { onMount } from 'svelte';
	import { beforeNavigate } from '$app/navigation';
	import { ApiError, tenantApi } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { Label } from '#lib/components/ui/label';
	import { errorMessage, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';
	import { workspace } from '#lib/workspace.svelte';

	// Card 2197CF55: the operator creates a company, invites its owner (members page) and may leave it again.
	const isOperator = $derived(session.current?.user.is_operator ?? false);
	const companies = $derived(workspace.memberships);

	/** Companies whose only owner is the user: leaving is refused there, so the page says why instead of offering it. */
	let onlyOwner = $state<Record<string, boolean>>({});
	let name = $state('');
	let nameError = $state(false);
	let creating = $state(false);
	let error = $state<string | null>(null);
	let leaving = $state<{ id: string; name: string } | null>(null);
	let leaveBusy = $state(false);
	let leaveError = $state<string | null>(null);

	beforeNavigate(() => (notice = null));
	// The form sits at the end of the page: bring the result, which stands at the top, into view.
	onMount(() => {
		if (notice) window.scrollTo({ top: 0 });
	});
	const roleText = (role: string) => t('companies.role', { role: t(`role.${role}` as MessageKey) });

	$effect(() => {
		for (const company of companies) if (company.role === 'owner') void countOwners(company.tenant_id);
	});

	async function countOwners(id: string) {
		try {
			const members = (await tenantApi.members(id)).items;
			onlyOwner = { ...onlyOwner, [id]: members.filter((m) => m.role === 'owner').length < 2 };
		} catch {
			// Unknown: offer leaving, the server decides.
			onlyOwner = { ...onlyOwner, [id]: false };
		}
	}

	async function create(event: SubmitEvent) {
		event.preventDefault();
		error = null;
		notice = null;
		const wanted = name.trim();
		nameError = wanted.length < 1 || wanted.length > 80;
		if (nameError) return;
		creating = true;
		try {
			const company = await tenantApi.create(wanted);
			name = '';
			notice = { kind: 'created', name: company.name };
			await session.refresh();
			await workspace.switchTo(company.id);
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'name')) nameError = true;
			else error = errorMessage(e);
		} finally {
			creating = false;
		}
	}

	async function leave() {
		const company = leaving;
		const user = session.current?.user.id;
		if (!company || !user) return;
		leaveBusy = true;
		leaveError = null;
		try {
			await tenantApi.removeMember(company.id, user);
		} catch (e) {
			// 404: no longer a member, an earlier answer was lost.
			if (!(e instanceof ApiError && e.status === 404)) {
				if (e instanceof ApiError && e.code === 'last_owner') void countOwners(company.id);
				leaveError = e instanceof ApiError && e.code === 'last_owner' ? t('companies.onlyOwner') : errorMessage(e);
				leaveBusy = false;
				return;
			}
		}
		notice = { kind: 'left', name: company.name };
		leaving = null;
		leaveBusy = false;
		try {
			await session.refresh();
			await workspace.init();
		} catch (e) {
			error = errorMessage(e);
		}
	}
</script>

<svelte:head><title>{t('settings.companies')} · {t('app.name')}</title></svelte:head>

<div class="space-y-6">
	{#if notice?.kind === 'created'}
		<Alert.Root data-testid="company-created" role="status">
			<Alert.Title>{t('companies.createdTitle', { name: notice.name })}</Alert.Title>
			<Alert.Description>{t('companies.createdText')}</Alert.Description>
			<Button class="my-2 justify-self-start" href="/settings/members?invite=owner" data-testid="company-invite-owner">{t('companies.inviteOwner')}</Button>
		</Alert.Root>
	{/if}

	<Card.Root>
		<Card.Header>
			<Card.Title><h2 class="panel-title">{t('companies.own')}</h2></Card.Title>
			{#if companies.length > 1}<Card.Description>{t('companies.ownText')}</Card.Description>{/if}
		</Card.Header>
		<Card.Content class="space-y-4">
			{#if notice?.kind === 'left'}<p role="status" class="text-sm" data-testid="company-left">{t('companies.left', { name: notice.name })}</p>{/if}
			{#if companies.length === 0}
				<p class="text-muted-foreground text-sm" data-testid="company-empty">{t('companies.empty')}</p>
			{:else}
				<ul class="divide-y" data-testid="company-list">
					{#each companies as company (company.tenant_id)}
						<li class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2 py-3" data-testid="company-item">
							<div class="min-w-0">
								<div class="flex flex-wrap items-center gap-2 font-medium">
									<span class="min-w-0 break-words">{company.name}</span>
									{#if company.tenant_id === workspace.activeId}<span class="bg-muted rounded-full px-2.5 py-0.5 text-xs font-semibold">{t('companies.active')}</span>{/if}
								</div>
								<div class="text-muted-foreground text-xs">{roleText(company.role)}</div>
								{#if onlyOwner[company.tenant_id]}<p class="text-muted-foreground mt-1 max-w-prose text-xs" data-testid="company-only-owner">{t('companies.onlyOwner')}</p>{/if}
								{#if company.role !== 'owner'}<p class="text-muted-foreground mt-1 max-w-prose text-xs" data-testid="company-ask-owner">{t('companies.askOwner')}</p>{/if}
							</div>
							{#if company.role === 'owner' && onlyOwner[company.tenant_id] === false}
								<Button
									variant="outline"
									size="sm"
									aria-label={t('companies.leaveNamed', { name: company.name })}
									onclick={() => {
										leaveError = null;
										leaving = { id: company.tenant_id, name: company.name };
									}}
									data-testid="company-leave"
								>
									{t('companies.leave')}
								</Button>
							{/if}
						</li>
					{/each}
				</ul>
			{/if}
			{#if !isOperator}<p class="text-muted-foreground text-sm" data-testid="company-ask-operator">{t('companies.askOperator')}</p>{/if}
		</Card.Content>
	</Card.Root>

	{#if isOperator}
		<Card.Root>
			<Card.Header>
				<Card.Title><h2 class="panel-title">{t('companies.new')}</h2></Card.Title>
				<Card.Description>{t('companies.newText')}</Card.Description>
			</Card.Header>
			<Card.Content class="space-y-4">
				<ErrorBanner message={error} />
				<form class="flex flex-wrap items-end gap-3" novalidate onsubmit={create}>
					<div class="w-full max-w-sm space-y-2">
						<Label for="company-name">{t('companies.name')}</Label>
						<Input id="company-name" maxlength={80} autocomplete="off" bind:value={name} oninput={() => (nameError = false)} aria-invalid={nameError} aria-describedby={nameError ? 'company-name-error' : undefined} data-testid="company-name" />
					</div>
					<Button type="submit" working={creating} failed={!!error} disabled={creating} data-testid="company-create">{t('companies.create')}</Button>
				</form>
				{#if nameError}<p id="company-name-error" role="alert" class="text-destructive text-sm">{t('companies.nameMissing')}</p>{/if}
			</Card.Content>
		</Card.Root>
	{/if}
</div>

<ConfirmDialog
	open={leaving !== null}
	title={t('companies.leaveTitle')}
	confirmLabel={t('companies.leaveConfirm')}
	destructive
	busy={leaveBusy}
	error={leaveError}
	testid="company-leave-dialog"
	onconfirm={leave}
	oncancel={() => (leaving = null)}
>
	<p>{t('companies.leaveText', { name: leaving?.name ?? '' })}</p>
</ConfirmDialog>
