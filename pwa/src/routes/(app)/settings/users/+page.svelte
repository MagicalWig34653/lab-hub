<script lang="ts">
	import { onMount } from 'svelte';
	import { ApiError, usersApi, type AccountLink, type ManagedUser } from '#lib/api/client';
	import { CreateOnce, isUnclear } from '#lib/api/create-once';
	import ActionMenu, { type MenuAction } from '#lib/components/app/ActionMenu.svelte';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import OneTimeLink from '#lib/components/app/OneTimeLink.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { Label } from '#lib/components/ui/label';
	import { invitationLink } from '#lib/format';
	import { errorMessage, i18n, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';
	import { companyCount, stateText } from '#lib/users';

	// Card 093FA4B6: the operator manages the accounts of the installation and sees of their companies only the number.
	type Step = 'rename' | 'link' | 'signOut' | 'grant' | 'revoke' | 'block' | 'delete';

	const isOperator = $derived(session.current?.user.is_operator ?? false);

	let users = $state<ManagedUser[] | null>(null);
	let loadError = $state<string | null>(null);
	let error = $state<string | null>(null);
	let done = $state<string | null>(null);
	let link = $state<{ title: string; text: string; link: string; expires: string } | null>(null);

	let adding = $state(false);
	let name = $state('');
	let mayCreate = $state(true);
	let nameError = $state(false);
	let addBusy = $state(false);
	let addError = $state<string | null>(null);
	// After a lost answer the second try gets the same account; what was corrected in between goes into it.
	const newCreation = () =>
		new CreateOnce<Parameters<typeof usersApi.add>[0], AccountLink>(usersApi.add, async (created, input) => {
			await usersApi.update(created.id, input);
			return created;
		});
	let creation = newCreation();
	let nameInput = $state<HTMLInputElement | null>(null);

	let step = $state<{ kind: Step; user: ManagedUser } | null>(null);
	let stepBusy = $state(false);
	let stepError = $state<string | null>(null);
	let newName = $state('');
	let top = $state<HTMLDivElement | null>(null);

	onMount(() => {
		if (isOperator) void load();
	});

	async function load() {
		loadError = null;
		try {
			users = (await usersApi.list()).items;
		} catch (e) {
			if (users) error = errorMessage(e);
			else loadError = errorMessage(e);
		}
	}

	const showLink = (created: AccountLink, person: string, text: string) => {
		link = { title: t('users.linkFor', { name: person }), text, link: invitationLink(created.link, created.token, location.origin), expires: created.expires_at };
		done = null;
	};

	/** The result stands above the list: bring it into view. */
	const showTop = () => top?.scrollIntoView({ block: 'nearest' });

	async function add(event: SubmitEvent) {
		event.preventDefault();
		const wanted = name.trim();
		nameError = wanted.length < 1 || wanted.length > 80;
		if (nameError) return nameInput?.focus();
		addBusy = true;
		addError = null;
		try {
			showLink(await creation.run({ display_name: wanted, may_create_company: mayCreate }), wanted, t('users.linkNew'));
			name = '';
			mayCreate = true;
			adding = false;
			await load();
			showTop();
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'display_name')) nameError = true;
			else if (isUnclear(e)) {
				addError = t('users.addUnclear', { name: wanted });
				void load();
			} else addError = errorMessage(e);
		} finally {
			addBusy = false;
		}
	}

	function ask(kind: Step, user: ManagedUser) {
		stepError = null;
		newName = user.display_name;
		step = { kind, user };
	}

	/** Steps that take nothing away run at once; the sentence above the list says what happened. */
	async function change(user: ManagedUser, body: { may_create_company?: boolean; disabled?: boolean }, message: MessageKey) {
		error = done = null;
		try {
			await usersApi.update(user.id, body);
			link = null;
			done = t(message, { name: user.display_name });
		} catch (e) {
			error = errorMessage(e);
		}
		await load();
		showTop();
	}

	function reason(e: unknown): string {
		if (e instanceof ApiError && e.code === 'user_last_owner' && e.detail) return t('users.lastOwnerOf', { companies: e.detail });
		return errorMessage(e);
	}

	async function confirm() {
		if (!step) return;
		const { kind, user } = step;
		const person = user.display_name;
		stepBusy = true;
		stepError = null;
		error = null;
		try {
			if (kind === 'rename') {
				const wanted = newName.trim();
				if (wanted.length < 1 || wanted.length > 80) {
					stepError = t('users.nameMissing');
					return;
				}
				await usersApi.update(user.id, { display_name: wanted });
				if (user.id === session.current?.user.id) await session.refresh();
				done = t('users.done.rename', { name: wanted });
			} else if (kind === 'link') {
				showLink(await usersApi.link(user.id), person, t(user.state === 'pending' ? 'users.linkNew' : 'users.linkAgain'));
			} else {
				if (kind === 'signOut') await usersApi.signOut(user.id);
				else if (kind === 'delete') await usersApi.remove(user.id);
				else await usersApi.update(user.id, kind === 'block' ? { disabled: true } : { is_operator: kind === 'grant' });
				done = t(`users.done.${kind}`, { name: person });
			}
			if (kind !== 'link') link = null;
			step = null;
			await load();
			showTop();
		} catch (e) {
			stepError = reason(e);
			void load();
		} finally {
			stepBusy = false;
		}
	}

	function actions(user: ManagedUser): MenuAction[] {
		const open = (kind: Step, label: string, destructive = false): MenuAction => ({ id: kind, label, destructive, run: () => ask(kind, user) });
		const rename = open('rename', t('users.menu.rename'));
		if (user.id === session.current?.user.id) return [rename];
		const blocked = user.state === 'disabled';
		const pending = user.state === 'pending';
		return [
			rename,
			...(blocked ? [] : [open('link', t(pending ? 'users.menu.linkPending' : 'users.menu.link'))]),
			...(blocked || pending ? [] : [open('signOut', t('users.menu.signOut'))]),
			{
				id: 'company', label: t(user.may_create_company ? 'users.menu.denyCompany' : 'users.menu.allowCompany'),
				run: () => void change(user, { may_create_company: !user.may_create_company }, user.may_create_company ? 'users.done.deny' : 'users.done.allow')
			},
			...(user.is_operator ? [open('revoke', t('users.menu.revoke'))] : blocked || pending ? [] : [open('grant', t('users.menu.grant'))]),
			blocked ? { id: 'unblock', label: t('users.menu.unblock'), run: () => void change(user, { disabled: false }, 'users.done.unblock') } : open('block', t('users.menu.block'), true),
			open('delete', t('users.menu.delete'), true)
		];
	}
</script>

<svelte:head><title>{t('settings.users')} · {t('app.name')}</title></svelte:head>

{#if !isOperator}
	<Alert.Root data-testid="users-forbidden"><Alert.Description>{t('error.forbidden')}</Alert.Description></Alert.Root>
{:else}
	<div class="space-y-6">
		<div bind:this={top} class="scroll-mt-20 space-y-4 empty:hidden">
			{#if link}<OneTimeLink title={link.title} text={link.text} link={link.link} expiresAt={link.expires} />{/if}
			{#if done}<Alert.Root role="status" data-testid="users-done"><Alert.Description>{done}</Alert.Description></Alert.Root>{/if}
			{#if error}<ErrorBanner message={error} />{/if}
		</div>

		<Card.Root class="overflow-visible">
			<Card.Header>
				<div class="flex flex-wrap items-center justify-between gap-3">
					<Card.Title><h2 class="panel-title">{t('users.list')}</h2></Card.Title>
					{#if !adding}
						<Button
							onclick={() => {
								creation = newCreation();
								adding = true;
								addError = null;
							}}
							class="h-auto min-h-10 max-w-full whitespace-normal" data-testid="users-add">{t('users.add')}</Button>
					{/if}
				</div>
			</Card.Header>
			<Card.Content class="space-y-4">
				{#if adding}
					<form class="bg-muted/50 space-y-4 rounded-[10px] border p-4" novalidate onsubmit={add} aria-labelledby="users-add-title" data-testid="users-form">
						<div>
							<h3 id="users-add-title" class="font-semibold">{t('users.add')}</h3>
							<p class="text-muted-foreground text-sm">{t('users.addText')}</p>
						</div>
						<ErrorBanner message={addError} />
						<div class="max-w-sm space-y-2">
							<Label for="user-name">{t('users.name')}</Label>
							<Input id="user-name" bind:ref={nameInput} maxlength={80} autocomplete="off" autofocus bind:value={name} oninput={() => (nameError = false)} aria-invalid={nameError} aria-describedby={nameError ? 'user-name-error' : undefined} data-testid="users-name" />
							{#if nameError}<p id="user-name-error" role="alert" class="text-destructive text-sm">{t('users.nameMissing')}</p>{/if}
						</div>
						<label class="flex min-h-11 items-center gap-3 text-sm">
							<input type="checkbox" class="accent-primary size-5" bind:checked={mayCreate} data-testid="users-may-create" />
							{t('users.mayCreate')}
						</label>
						<div class="flex flex-wrap gap-2">
							<Button type="submit" working={addBusy} failed={!!addError} disabled={addBusy} data-testid="users-create">{t('users.create')}</Button>
							<Button type="button" variant="outline" disabled={addBusy} onclick={() => (adding = false)}>{t('common.cancel')}</Button>
						</div>
					</form>
				{/if}
				{#if loadError}
					<LoadError title={t('users.loadFailed')} text={loadError} testid="users-load-error" onretry={load} />
				{:else if !users}
					<div role="status" data-testid="users-loading">
						<span class="sr-only">{t('common.loading')}</span>
						<div class="divide-y" aria-hidden="true">
							{#each [1, 2, 3] as row (row)}
								<div class="flex items-center justify-between gap-4 py-3"><div class="space-y-2"><div class="bg-muted h-4 w-36 rounded motion-safe:animate-pulse"></div><div class="bg-muted h-3 w-20 rounded motion-safe:animate-pulse"></div></div><div class="bg-muted h-4 w-24 rounded motion-safe:animate-pulse"></div></div>
							{/each}
						</div>
					</div>
				{:else}
					<ul class="divide-y" data-testid="user-list">
						{#each users as user (user.id)}
							<li class="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-3 py-2 md:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_minmax(0,1.5fr)_auto]" data-testid="user-row" data-handle={user.handle ?? ''}>
								<div class="min-w-0">
									<div class="font-medium break-words">{user.display_name}</div>
									<div class="text-muted-foreground text-xs">{user.handle ?? t('users.noHandle')}</div>
								</div>
								<div class="col-start-1 mt-1 flex flex-wrap gap-x-3 text-sm md:contents">
									<div>
										{companyCount(user.company_count, t)}
										{#if !user.may_create_company}<span class="text-muted-foreground block text-xs">{t('users.noOwnCompany')}</span>{/if}
									</div>
									<div class={user.state === 'disabled' ? 'text-destructive font-medium' : 'text-muted-foreground'} data-testid="user-state">{stateText(user, new Date(), i18n.locale, t)}</div>
								</div>
								<div class="col-start-2 row-span-2 row-start-1 md:col-start-auto md:row-span-1 md:row-start-auto">
									<ActionMenu label={t('users.actionsFor', { name: user.display_name })} actions={actions(user)} testid="user-actions" />
								</div>
							</li>
						{/each}
					</ul>
					{#if users.length === 1}<p class="text-muted-foreground text-sm" data-testid="users-only-you">{t('users.onlyYou')}</p>{/if}
				{/if}
			</Card.Content>
		</Card.Root>
	</div>
{/if}

<ConfirmDialog
	open={step !== null}
	title={step ? t(`users.ask.${step.kind}.title`, { name: step.user.display_name }) : ''}
	confirmLabel={step ? t(`users.ask.${step.kind}.confirm`) : ''}
	destructive={step?.kind === 'block' || step?.kind === 'delete'}
	busy={stepBusy}
	error={stepError}
	testid="user-dialog"
	onconfirm={confirm}
	oncancel={() => (step = null)}
>
	{#if step?.kind === 'rename'}
		<form
			class="space-y-2"
			onsubmit={(e) => {
				e.preventDefault();
				void confirm();
			}}
		>
			<Label for="user-new-name">{t('users.name')}</Label>
			<Input id="user-new-name" maxlength={80} autocomplete="off" bind:value={newName} data-testid="users-new-name" />
		</form>
	{:else if step?.kind === 'link' && step.user.state === 'pending'}
		<p>{t('users.ask.link.textPending')}</p>
	{:else if step}
		<p>{t(`users.ask.${step.kind}.text` as MessageKey, { name: step.user.display_name })}</p>
	{/if}
</ConfirmDialog>
