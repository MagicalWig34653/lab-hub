<script lang="ts">
	import type { Snippet } from 'svelte';
	import type { HTMLInputAttributes } from 'svelte/elements';
	import { Input } from '#lib/components/ui/input';

	/** Labelled input with hint and error directly below it. `readonly` keeps the value readable for people who may only view. */
	let {
		id,
		label,
		value = $bindable(''),
		error,
		hint,
		required = false,
		readonly = false,
		testid,
		children,
		...rest
	}: {
		id: string;
		label: string;
		value?: string;
		error?: string;
		hint?: string;
		required?: boolean;
		readonly?: boolean;
		testid?: string;
		/** Another control instead of the text input (e.g. a select); it gets the ids for its own aria attributes. */
		children?: Snippet<[{ id: string; invalid: boolean; describedby: string | undefined }]>;
		type?: 'text' | 'email' | 'tel';
	} & Pick<HTMLInputAttributes, 'inputmode' | 'autocomplete' | 'maxlength' | 'autocapitalize' | 'spellcheck'> = $props();

	const describedby = $derived([hint ? `${id}-hint` : '', error ? `${id}-error` : ''].filter(Boolean).join(' ') || undefined);
</script>

<div class="text-sm">
	<label class="mb-1 block font-medium" for={id}>{label}{#if required}<span aria-hidden="true"> *</span>{/if}</label>
	{#if children}
		{@render children({ id, invalid: !!error, describedby })}
	{:else}
		<Input
			{id}
			bind:value
			{readonly}
			aria-required={required || undefined}
			aria-invalid={!!error}
			aria-describedby={describedby}
			class={readonly ? 'bg-muted' : ''}
			data-testid={testid}
			{...rest}
		/>
	{/if}
	{#if hint}<p id={`${id}-hint`} class="text-muted-foreground mt-1 text-xs">{hint}</p>{/if}
	{#if error}<p id={`${id}-error`} class="text-destructive mt-1 text-xs" data-testid={testid && `${testid}-error`}>{error}</p>{/if}
</div>
