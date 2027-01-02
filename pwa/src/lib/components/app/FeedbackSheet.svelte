<script lang="ts">
	import { onMount, tick } from 'svelte';
	import { ApiError, feedbackApi, type FeedbackPreview } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Textarea } from '#lib/components/ui/textarea';
	import { feedback, surroundings } from '#lib/feedback.svelte';
	import { errorMessage, t } from '#lib/i18n/index.svelte';
	import ImageMarkup, { type MarkupLabels } from '#lib/image-markup/ImageMarkup.svelte';
	import type { Markup } from '#lib/image-markup/markup';
	import ErrorBanner from './ErrorBanner.svelte';
	import FormField from './FormField.svelte';
	import LoadError from './LoadError.svelte';
	import Sheet from './Sheet.svelte';

	let { path }: { path: string } = $props();

	// Sent exactly as shown, also if the phone was turned in between.
	let at = surroundings('/');
	let preview = $state.raw<FeedbackPreview | null>(null);
	let loadError = $state<string | null>(null);
	let error = $state<string | null>(null);
	let messageError = $state<string | undefined>();
	/** The request id of a picture that did not arrive; the text above already says what happened. */
	let reference = $state<string | null>(null);
	let busy = $state(false);
	let step = $state<'write' | 'edit' | 'sent'>('write');
	/** What is being marked; only "apply" turns it into the picture that is sent. */
	let marking = $state.raw<Markup>(feedback.markup);
	let fileInput = $state<HTMLInputElement | null>(null);

	const lines = $derived(preview ? (feedback.withDevice ? [...preview.basic, ...preview.device] : preview.basic) : []);
	/** The card is there, its picture is not. */
	const pictureMissing = $derived(feedback.receipt !== null && step === 'write');

	const labels: MarkupLabels = $derived({
		tools: { crop: t('feedback.tool.crop'), frame: t('feedback.tool.frame'), arrow: t('feedback.tool.arrow'), line: t('feedback.tool.line'), cover: t('feedback.tool.cover') },
		toolGroup: t('feedback.tools'),
		undo: t('feedback.undo'),
		whole: t('feedback.whole'),
		surface: t('feedback.surface'),
		keyboardHelp: t('feedback.keyboardHelp'),
		touchHelp: t('feedback.touchHelp'),
		started: t('feedback.said.started'),
		added: t('feedback.said.added'),
		cropped: t('feedback.said.cropped'),
		undone: t('feedback.said.undone'),
		corners: { nw: t('feedback.corner.nw'), ne: t('feedback.corner.ne'), sw: t('feedback.corner.sw'), se: t('feedback.corner.se') }
	});

	async function load() {
		loadError = null;
		at = surroundings(path);
		try {
			preview = await feedbackApi.preview(at);
		} catch (e) {
			loadError = errorMessage(e);
		}
	}
	onMount(() => void load());

	/** The button that was pressed is gone after a change of step: the focus goes to what comes next. */
	async function show(next: typeof step, focus: string) {
		step = next;
		error = null;
		await tick();
		document.querySelector<HTMLElement>(`[data-testid="${focus}"]`)?.focus();
	}

	function edit() {
		marking = feedback.markup;
		void show('edit', 'markup-frame');
	}

	async function apply() {
		busy = true;
		try {
			await feedback.apply(marking);
			busy = false; // a disabled button cannot take the focus
			await show('write', 'feedback-edit');
		} catch {
			error = t('feedback.applyFailed');
		} finally {
			busy = false;
		}
	}

	function close() {
		if (step === 'edit') void show('write', 'feedback-edit');
		else feedback.close();
	}

	async function send(event: SubmitEvent) {
		event.preventDefault();
		error = null;
		reference = null;
		messageError = undefined;
		if (!feedback.receipt && !feedback.draft.trim()) {
			messageError = t('feedback.messageRequired');
			document.getElementById('feedback-message')?.focus();
			return;
		}
		busy = true;
		try {
			if (!feedback.receipt) {
				feedback.receipt = (await feedbackApi.send({ ...at, message: feedback.draft, device: feedback.withDevice })).receipt;
				feedback.dropDraft();
			}
			if (feedback.picture && !feedback.leftOut) await feedbackApi.picture(feedback.receipt, feedback.picture.file);
			await show('sent', 'feedback-sent');
		} catch (e) {
			// after the end of the sign-in this panel comes back with everything still in it
			if (e instanceof ApiError && e.fieldErrors.some((entry) => entry.field === 'message')) messageError = errorMessage(e);
			else if (e instanceof ApiError && e.code === 'feedback_image_failed') {
				reference = e.requestId ?? null;
				await tick();
				document.getElementById('feedback-picture-missing')?.focus();
			} else error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	function paste(event: ClipboardEvent) {
		if (step !== 'write' || busy) return;
		const file = [...(event.clipboardData?.files ?? [])].find((f) => f.type.startsWith('image/'));
		if (!file) return;
		event.preventDefault();
		void feedback.choose(file);
	}

	function chosen() {
		const file = fileInput?.files?.[0];
		if (file) void feedback.choose(file);
		if (fileInput) fileInput.value = '';
	}
</script>

<svelte:window onpaste={paste} />

<Sheet
	open
	title={step === 'edit' ? t('feedback.editTitle') : t('feedback.title')}
	closeLabel={step === 'edit' ? t('feedback.back') : t('feedback.close')}
	dirty={step === 'edit' && marking !== feedback.markup}
	{busy}
	testid="feedback"
	onclose={close}
>
	{#if step === 'sent'}
		<div class="space-y-4">
			<div tabindex="-1" role="status" class="outline-none" data-testid="feedback-sent">
				<p class="font-semibold">{t('feedback.sentTitle')}</p>
				<p class="text-sm">{t('feedback.sentText')}</p>
			</div>
			<Button type="button" onclick={() => feedback.close()} data-testid="feedback-done">{t('feedback.done')}</Button>
		</div>
	{:else if step === 'edit' && feedback.source}
		<ErrorBanner message={error} />
		<ImageMarkup picture={feedback.source} bind:markup={marking} {labels} />
		<div class="bg-card sticky -bottom-4 mt-4 flex justify-end border-t py-3 sm:-bottom-6" data-testid="feedback-edit-footer">
			<Button type="button" disabled={busy} onclick={apply} data-testid="feedback-apply">{t('feedback.apply')}</Button>
		</div>
	{:else}
		<!-- the bar at the bottom must not cover what has the focus -->
		<form class="space-y-5 [&_:is(button,input,textarea)]:scroll-mb-28" novalidate onsubmit={send}>
			{#if pictureMissing}
				<div id="feedback-picture-missing" tabindex="-1" role="status" aria-atomic="true" class="scroll-mt-20 text-sm outline-none" data-testid="feedback-picture-missing">
					<p class="font-semibold">{t('feedback.pictureMissingTitle')}</p>
					<p>{t('feedback.pictureMissingText')}</p>
					{#if reference}<p class="text-muted-foreground text-xs break-words" data-testid="feedback-reference">{t('error.reference', { id: reference })}</p>{/if}
				</div>
			{:else}
				<FormField id="feedback-message" label={t('feedback.message')} error={messageError}>
					{#snippet children({ id, invalid, describedby })}
						<Textarea
							{id}
							lines={4}
							maxlength={4000}
							bind:value={feedback.draft}
							oninput={() => {
								feedback.keep();
								messageError = undefined;
							}}
							placeholder={t('feedback.placeholder')}
							aria-invalid={invalid}
							aria-describedby={describedby}
							data-testid="feedback-message"
						/>
					{/snippet}
				</FormField>
			{/if}

			<!-- on a phone the buttons stand beside the picture, so that they are in view at once -->
			<section aria-labelledby="feedback-picture-title" class="text-sm max-sm:grid max-sm:grid-cols-[minmax(0,1fr)_auto] max-sm:items-start max-sm:gap-x-3 max-sm:gap-y-2 max-sm:*:col-span-2 sm:space-y-2">
				<h3 id="feedback-picture-title" class="font-semibold">{t('feedback.picture')}</h3>
				{#if feedback.loading}
					<div class="bg-muted h-40 animate-pulse rounded-lg motion-reduce:animate-none" role="status"><span class="sr-only">{t('feedback.pictureLoading')}</span></div>
				{:else if feedback.picture && !feedback.leftOut}
					<img src={feedback.picture.url} alt={t('feedback.pictureAlt')} class="bg-muted mx-auto max-h-[38dvh] max-w-full rounded-lg border object-contain max-sm:col-span-1! max-sm:max-h-[30dvh]" data-testid="feedback-picture" />
					<p class="max-sm:order-1">{t('feedback.pictureCustomers')}</p>
				{:else if feedback.picture}
					<p data-testid="feedback-left-out">{t('feedback.leftOut')}</p>
				{/if}
				{#if feedback.problem}
					<p role="status" class="font-medium {feedback.picture && !feedback.leftOut ? 'max-sm:order-1' : ''}" data-testid="feedback-problem">{t(`feedback.problem.${feedback.problem}`)}</p>
				{/if}
				{#if !feedback.loading}
					<div class="flex flex-wrap gap-2 max-sm:*:min-h-11! {feedback.picture && !feedback.leftOut ? 'max-sm:col-span-1! max-sm:flex-col' : ''}">
						{#if feedback.picture}
							{#if !feedback.leftOut}
								<Button type="button" variant="outline" disabled={busy} onclick={edit} data-testid="feedback-edit">{t('feedback.edit')}</Button>
							{/if}
							<Button type="button" variant="outline" disabled={busy} onclick={() => (feedback.leftOut = !feedback.leftOut)} data-testid="feedback-leave-out">
								{feedback.leftOut ? t('feedback.takeAlong') : t('feedback.leaveOut')}
							</Button>
						{/if}
						<Button type="button" variant="outline" disabled={busy} onclick={() => fileInput?.click()} data-testid="feedback-choose">{t('feedback.choose')}</Button>
						<input bind:this={fileInput} type="file" accept="image/*" class="hidden" tabindex="-1" aria-label={t('feedback.choose')} onchange={chosen} data-testid="feedback-file" />
					</div>
					<p class="text-muted-foreground text-xs max-sm:order-1">{t('feedback.pasteHint')}</p>
				{/if}
			</section>

			{#if !pictureMissing}
				<section aria-labelledby="feedback-along-title" class="space-y-2 text-sm">
					<h3 id="feedback-along-title" class="font-semibold">{t('feedback.along')}</h3>
					{#if loadError}
						<LoadError title={t('feedback.loadFailed')} text={loadError} testid="feedback-load-error" onretry={load} />
					{:else if !preview}
						<div class="bg-muted h-24 animate-pulse rounded-lg motion-reduce:animate-none" role="status"><span class="sr-only">{t('feedback.loading')}</span></div>
					{:else}
						<dl class="divide-y" data-testid="feedback-along">
							{#each lines as line (line.key)}
								<div class="flex flex-wrap justify-between gap-x-4 py-1.5"><dt class="text-muted-foreground">{t(`feedback.line.${line.key}`)}</dt><dd class="font-medium break-words">{line.value}</dd></div>
							{/each}
						</dl>
						<label class="flex min-h-11 items-center gap-2">
							<input type="checkbox" class="size-4 shrink-0" bind:checked={feedback.withDevice} data-testid="feedback-device" />
							<span>{t('feedback.withDevice')}</span>
						</label>
					{/if}
					<p class="text-muted-foreground">{t('feedback.notAlong')}</p>
					<p class="text-muted-foreground" data-testid="feedback-where">{t('feedback.where')}</p>
				</section>
			{/if}

			<div class="bg-card sticky -bottom-4 border-t py-3 sm:-bottom-6" data-testid="feedback-footer">
				<ErrorBanner message={error} />
				<div class="flex flex-wrap justify-end gap-2">
					<!-- an address the server could not name is not sent: without the list there is nothing to agree to -->
					<Button type="submit" disabled={busy || feedback.loading || (!pictureMissing && !preview) || (pictureMissing && (!feedback.picture || feedback.leftOut))} data-testid="feedback-send">
						{busy ? t('feedback.sending') : pictureMissing ? t('feedback.sendPicture') : t('feedback.send')}
					</Button>
				</div>
			</div>
		</form>
	{/if}
</Sheet>
