<script lang="ts">
	import type { Snippet } from 'svelte';
	import { ApiError, contactApi, type Contact, type ContactInput } from '#lib/api/client';
	import { CreateOnce } from '#lib/api/create-once';
	import CountrySelect from '#lib/components/app/CountrySelect.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import FormField from '#lib/components/app/FormField.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { glide } from '#lib/motion/glide';
	import { CUSTOMER_FIELDS, customerForm, customerInput, customerName, customerProblems, stillWrong, emptyCustomer, type FieldErrors } from './customers';
	import { checkMessage, focusFirstInvalid, notSaved, serverFieldErrors } from './form-errors';

	/** The one customer form: on the page, and in the sheet over a document (`sheet`). Without `contact` it creates a customer. */
	let {
		tenant,
		contact = null,
		readonly = false,
		gone = false,
		sheet = false,
		saveLabel,
		dirty = $bindable(false),
		busy = $bindable(false),
		onsaved,
		ongone,
		cancelHref,
		footer
	}: {
		tenant: string;
		contact?: Contact | null;
		readonly?: boolean;
		/** The customer is no longer there: the input stays to copy it, saving is not offered. */
		gone?: boolean;
		sheet?: boolean;
		saveLabel?: string;
		dirty?: boolean;
		busy?: boolean;
		onsaved: (saved: Contact) => void;
		/** The customer was deleted or merged while the form was open. */
		ongone?: () => void;
		cancelHref?: string;
		footer?: Snippet;
	} = $props();

	/** The stored contact the form writes to: the given one, or a known contact taken over while creating. */
	// svelte-ignore state_referenced_locally
	let stored = $state<Contact | null>(contact);
	// svelte-ignore state_referenced_locally
	let form = $state(contact ? customerForm(contact) : emptyCustomer());
	// svelte-ignore state_referenced_locally
	const initial = JSON.stringify(contact ? customerForm(contact) : emptyCustomer());
	$effect(() => {
		dirty = !readonly && JSON.stringify(form) !== initial;
	});

	let errors = $state<FieldErrors>({});
	let failure = $state<string | null>(null);
	let element = $state<HTMLFormElement | null>(null);
	const text = (field: string) => (errors[field] ? tx(errors[field]) : undefined);
	const message = $derived(failure ?? checkMessage(errors));

	// A contact with this very name that is not a customer yet (e.g. from a document): offer it instead of a second entry.
	let known = $state<Contact | null>(null);
	let adopted = $state(false);
	const name = $derived(customerName(form));
	$effect(() => {
		const wanted = name.toLowerCase();
		if (stored || readonly || wanted.length < 2) {
			known = null;
			return;
		}
		let current = true;
		const timer = setTimeout(async () => {
			try {
				const { items } = await contactApi.list(tenant, { q: wanted, role: 'non_customer', sort: 'name', limit: 200 });
				if (current) known = items.find((c) => c.display_name.trim().toLowerCase() === wanted) ?? null;
			} catch {
				if (current) known = null; // only an offer, saving works without it
			}
		}, 300);
		return () => {
			current = false;
			clearTimeout(timer);
		};
	});
	let adopting = $state(false);
	async function adopt() {
		adopting = true;
		failure = null;
		try {
			const found = await contactApi.get(tenant, known!.id);
			const typed = $state.snapshot(form);
			const theirs = customerForm(found);
			// what was typed already wins over what the contact has
			const filled = Object.fromEntries(Object.entries(typed).filter(([k, v]) => v && !(k === 'country' && theirs.country)));
			form = { ...theirs, ...filled };
			stored = found;
			adopted = true;
		} catch (e) {
			failure = errorMessage(e);
		} finally {
			adopting = false;
		}
	}

	const creation = new CreateOnce<ContactInput, Contact>(
		(input, key) => contactApi.create(tenant, input, key),
		(created, input) => contactApi.update(tenant, created.id, input)
	);
	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (readonly || gone || busy) return;
		failure = null;
		errors = customerProblems(form);
		if (Object.keys(errors).length > 0) return void focusFirstInvalid(element);
		busy = true;
		try {
			const input = customerInput($state.snapshot(form), stored);
			const saved = stored ? await contactApi.update(tenant, stored.id, input) : await creation.run(input);
			dirty = false;
			onsaved(saved);
		} catch (e) {
			if (stored && e instanceof ApiError && (e.status === 404 || e.code === 'contact_merged') && ongone) ongone();
			else {
				errors = serverFieldErrors(e, form.kind === 'person' ? { ...CUSTOMER_FIELDS, display_name: 'lastName' } : CUSTOMER_FIELDS) ?? {};
				if (Object.keys(errors).length > 0) void focusFirstInvalid(element);
				else {
					failure = notSaved(e);
					element?.scrollIntoView({ block: 'start' });
				}
			}
		} finally {
			busy = false;
		}
	}

	const uid = $props.id();
	const kinds = ['organization', 'person'] as const;
	function choose(kind: (typeof kinds)[number]) {
		if (readonly) return;
		form.kind = kind;
		errors = {};
	}
	const kindKeys = (event: KeyboardEvent & { currentTarget: HTMLElement }) => {
		if (readonly || !['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].includes(event.key)) return;
		event.preventDefault();
		choose(form.kind === 'person' ? 'organization' : 'person');
		event.currentTarget.querySelectorAll<HTMLElement>('[role="radio"]')[kinds.indexOf(form.kind)]?.focus();
	};
</script>

<form bind:this={element} class={sheet ? 'scroll-mt-4' : 'panel max-w-3xl scroll-mt-24'} onsubmit={save} oninput={() => (errors = stillWrong(errors, customerProblems(form)))} novalidate data-testid="customer-form">
	<ErrorBanner {message} />
	{#if readonly}
		<p class="text-muted-foreground mb-4 text-sm" data-testid="customer-readonly">{tx('invoice.customers.readonly')}</p>
	{:else if stored && !stored.is_customer && !adopted}
		<p class="mb-4 text-sm" data-testid="customer-not-yet">{tx('invoice.customers.notYet')}</p>
	{/if}

	<!-- svelte-ignore a11y_interactive_supports_focus -->
	<div role="radiogroup" aria-label={tx('invoice.customers.kind')} aria-readonly={readonly || undefined} use:glide={'[aria-checked="true"]'} class="bg-muted mb-4 inline-flex gap-1 rounded-xl p-1" onkeydown={kindKeys}>
		{#each kinds as kind (kind)}
			{@const checked = form.kind === kind}
			<button
				type="button"
				role="radio"
				aria-checked={checked}
				tabindex={checked ? 0 : -1}
				disabled={readonly && !checked}
				class="h-10 rounded-lg px-4 text-sm font-medium disabled:opacity-60 {checked ? 'bg-card text-ui-accent-ink shadow-sm' : 'text-muted-foreground hover:text-foreground'}"
				onclick={() => choose(kind)}
				data-testid={`customer-kind-${kind}`}
			>
				{tx(`invoice.customers.${kind}`)}
			</button>
		{/each}
	</div>

	<div class="grid gap-4 sm:grid-cols-2">
		{#if form.kind === 'person'}
			<FormField id={`${uid}-first`} label={tx('invoice.customers.firstName')} bind:value={form.firstName} error={text('firstName')} required {readonly} autocomplete="off" testid="customer-first-name" />
			<FormField id={`${uid}-last`} label={tx('invoice.customers.lastName')} bind:value={form.lastName} error={text('lastName')} required {readonly} autocomplete="off" testid="customer-last-name" />
		{:else}
			<div class="sm:col-span-2">
				<FormField id={`${uid}-name`} label={tx('invoice.customers.name')} bind:value={form.name} error={text('name')} required {readonly} autocomplete="off" testid="customer-name" />
			</div>
		{/if}
		<div class="sm:col-span-2 empty:hidden" aria-live="polite">
			{#if known}
				<div class="bg-muted flex flex-wrap items-center justify-between gap-3 rounded-lg px-3 py-3 text-sm" data-testid="customer-known">
					<p>{tx('invoice.customers.known', { name: known.display_name })}</p>
					<Button type="button" variant="outline" class="h-auto min-h-10 max-w-full shrink py-2 whitespace-normal" disabled={adopting} onclick={adopt} data-testid="customer-adopt">{tx('invoice.customers.adopt')}</Button>
				</div>
			{:else if adopted}
				<p class="text-sm font-medium" data-testid="customer-adopted">{tx('invoice.customers.adopted')}</p>
			{/if}
		</div>

		<div class="space-y-4">
			<FormField id={`${uid}-street`} label={tx('invoice.field.street')} bind:value={form.street} error={text('street')} {readonly} autocomplete="off" testid="customer-street" />
			<div class="grid grid-cols-[2fr_3fr] gap-3">
				<FormField id={`${uid}-postal`} label={tx('invoice.field.postalCode')} bind:value={form.postalCode} error={text('postalCode')} {readonly} autocomplete="off" testid="customer-postal-code" />
				<FormField id={`${uid}-city`} label={tx('invoice.field.city')} bind:value={form.city} error={text('city')} {readonly} autocomplete="off" testid="customer-city" />
			</div>
			<FormField id={`${uid}-country`} label={tx('invoice.field.country')} error={text('country')}>
				{#snippet children({ id, invalid, describedby })}
					<CountrySelect {id} bind:value={form.country} disabled={readonly} {invalid} {describedby} testid="customer-country" />
				{/snippet}
			</FormField>
		</div>
		<div class="space-y-4">
			<FormField id={`${uid}-email`} label={tx('invoice.field.email')} bind:value={form.email} error={text('email')} {readonly} type="email" autocomplete="off" testid="customer-email" />
			<FormField id={`${uid}-vat`} label={tx('invoice.field.vatId')} bind:value={form.vatId} error={text('vatId')} {readonly} autocomplete="off" spellcheck={false} testid="customer-vat-id" />
			<FormField id={`${uid}-note`} label={tx('invoice.customers.note')} bind:value={form.note} error={text('note')} {readonly} autocomplete="off" testid="customer-note" />
		</div>
	</div>

	{#if !readonly && !gone}
		<div class="mt-6 flex gap-2 max-sm:flex-col">
			<Button type="submit" working={busy} failed={!!message} disabled={busy} data-testid="customer-save">{saveLabel ?? tx(sheet ? 'invoice.customers.saveAndChoose' : 'invoice.customers.save')}</Button>
			{#if cancelHref}<Button href={cancelHref} variant="outline" data-testid="customer-cancel">{tx('common.cancel')}</Button>{/if}
		</div>
	{/if}
	{@render footer?.()}
</form>
