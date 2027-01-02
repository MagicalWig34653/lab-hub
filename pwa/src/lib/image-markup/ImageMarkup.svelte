<script lang="ts" module>
	/** Every word of this part comes from the app that uses it. */
	export interface MarkupLabels {
		tools: Record<'crop' | 'frame' | 'arrow' | 'line' | 'cover', string>;
		toolGroup: string;
		undo: string;
		whole: string;
		surface: string;
		keyboardHelp: string;
		touchHelp: string;
		started: string;
		added: string;
		cropped: string;
		undone: string;
		corners: Record<'nw' | 'ne' | 'sw' | 'se', string>;
	}
</script>

<script lang="ts">
	import { tick } from 'svelte';
	import { boxOf, cornerPoint, CORNERS, counts, MIN_CROP, moveCorner, paint, type Corner, type Mark, type Markup, type Point, type Tool } from './markup';

	/**
	 * Cut out and mark a picture with mouse, finger or keyboard. Uses nothing of the app around it: words come in as `labels`, colours are the
	 * variables of the page with a fallback. The result is `markup`; `finish` in markup.ts makes the picture that is sent.
	 */
	let { picture, markup = $bindable(), labels }: { picture: HTMLCanvasElement; markup: Markup; labels: MarkupLabels } = $props();

	const TOOLS: { id: Tool; icon: string }[] = [
		{ id: 'crop', icon: 'M6 2v14a2 2 0 0 0 2 2h14M18 22V8a2 2 0 0 0-2-2H2' },
		{ id: 'frame', icon: 'M4 5h16v14H4z' },
		{ id: 'arrow', icon: 'M5 19 19 5M10 5h9v9' },
		{ id: 'line', icon: 'M3 17c4-9 6-9 7-4s4 5 6 0 3-6 5-6' },
		{ id: 'cover', icon: 'M3 6h18v12H3zM3 18 15 6M9 18 21 6M3 12l6-6M15 18l6-6' }
	];
	let tool = $state<Tool>('frame');
	let canvas = $state<HTMLCanvasElement | null>(null);
	let history = $state.raw<Markup[]>([]);
	let draft = $state.raw<Mark | null>(null);
	/** The cut-out while it is being drawn or a corner is being dragged. */
	let cutting = $state.raw<Markup['crop']>(null);
	let said = $state('');
	const width = $derived(picture.width);
	const height = $derived(picture.height);
	const crop = $derived(cutting ?? markup.crop);

	$effect(() => {
		if (!canvas) return;
		canvas.width = width;
		canvas.height = height;
		paint(canvas, picture, draft ? [...markup.marks, draft] : markup.marks);
	});

	function change(next: Markup, message: string) {
		history = [...history, markup];
		markup = next;
		said = message;
	}
	function undo() {
		const before = history.at(-1);
		if (!before) return;
		history = history.slice(0, -1);
		markup = before;
		said = labels.undone;
	}

	// --- one way to draw for pointer and keyboard: begin, go on, end ---
	let origin: Point | null = $state.raw(null);
	function begin(at: Point) {
		origin = at;
		draft = tool === 'crop' ? null : tool === 'line' ? { kind: 'line', points: [at] } : { kind: tool, from: at, to: at };
	}
	function go(at: Point) {
		if (!origin) return;
		if (tool === 'crop') cutting = boxOf(origin, at, width, height);
		else if (draft?.kind === 'line') draft = { kind: 'line', points: [...draft.points, at] };
		else if (draft) draft = { ...draft, to: at };
	}
	function end() {
		if (cutting && cutting.width >= MIN_CROP && cutting.height >= MIN_CROP) change({ ...markup, crop: cutting }, labels.cropped);
		else if (draft && counts(draft)) change({ ...markup, marks: [...markup.marks, draft] }, labels.added);
		stop();
	}
	function stop() {
		origin = null;
		draft = null;
		cutting = null;
	}

	function pointOf(event: PointerEvent): Point {
		const shown = canvas!.getBoundingClientRect();
		const at = (value: number, max: number) => Math.min(max, Math.max(0, value));
		return { x: at(((event.clientX - shown.left) * width) / shown.width, width), y: at(((event.clientY - shown.top) * height) / shown.height, height) };
	}
	/** Two fingers move the picture where it is taller than the screen; one finger always draws. */
	const fingers = new Map<number, number>();
	let scroller: HTMLElement | null = null;
	const middle = () => [...fingers.values()].reduce((sum, y) => sum + y, 0) / fingers.size;
	function scrollerOf(from: HTMLElement): HTMLElement | null {
		for (let el = from.parentElement; el; el = el.parentElement) if (el.scrollHeight > el.clientHeight && /auto|scroll/.test(getComputedStyle(el).overflowY)) return el;
		return null;
	}
	function move(event: PointerEvent) {
		if (scroller && fingers.has(event.pointerId)) {
			const before = middle();
			fingers.set(event.pointerId, event.clientY);
			if (fingers.size > 1) scroller.scrollTop += before - middle();
		} else if (event.isPrimary && origin && !cursor) go(pointOf(event));
	}
	function lift(event: PointerEvent) {
		fingers.delete(event.pointerId);
		if (fingers.size === 0) scroller = null;
		if (event.type === 'pointercancel') stop();
		else if (event.isPrimary) end();
	}
	function down(event: PointerEvent) {
		if (event.pointerType === 'touch') {
			if (event.isPrimary) fingers.clear();
			fingers.set(event.pointerId, event.clientY);
			if (fingers.size > 1) {
				stop();
				scroller = scrollerOf(event.currentTarget as HTMLElement);
			}
		}
		if (event.button !== 0 || !event.isPrimary) return;
		cursor = null;
		(event.currentTarget as HTMLElement).setPointerCapture(event.pointerId);
		begin(pointOf(event));
	}

	// --- keyboard: the arrow keys move a cross, Enter begins and ends ---
	let cursor = $state.raw<Point | null>(null);
	let cross = $state<HTMLElement | null>(null);
	const STEPS: Record<string, [number, number]> = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
	function moved(from: Point, event: KeyboardEvent): Point | null {
		const step = STEPS[event.key];
		if (!step) return null;
		const far = (Math.max(width, height) / 100) * (event.shiftKey ? 5 : 1);
		return { x: Math.min(width, Math.max(0, from.x + step[0] * far)), y: Math.min(height, Math.max(0, from.y + step[1] * far)) };
	}
	function key(event: KeyboardEvent) {
		if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'z') {
			event.preventDefault();
			undo();
			return;
		}
		const here = cursor ?? { x: width / 2, y: height / 2 };
		const next = moved(here, event);
		if (next) {
			event.preventDefault();
			cursor = next;
			go(next);
			void tick().then(() => cross?.scrollIntoView({ block: 'nearest' }));
		} else if (event.key === 'Enter' || event.key === ' ') {
			event.preventDefault();
			cursor = here;
			if (origin) end();
			else {
				begin(here);
				said = labels.started;
			}
		} else if (event.key === 'Escape' && origin) {
			event.preventDefault();
			event.stopPropagation();
			stop();
		}
	}

	function dragCorner(event: PointerEvent, corner: Corner) {
		event.stopPropagation();
		const button = event.currentTarget as HTMLElement;
		if (event.type === 'pointerdown') {
			button.setPointerCapture(event.pointerId);
			cutting = markup.crop;
		} else if (event.type === 'pointermove' && cutting) cutting = moveCorner(cutting, corner, pointOf(event), width, height);
		else if (event.type !== 'pointermove') end();
	}
	function keyCorner(event: KeyboardEvent, corner: Corner) {
		const next = markup.crop && moved(cornerPoint(markup.crop, corner), event);
		if (!next) return;
		event.preventDefault();
		event.stopPropagation();
		change({ ...markup, crop: moveCorner(markup.crop!, corner, next, width, height) }, '');
	}
	const percent = (value: number, of: number) => `${(value * 100) / of}%`;
</script>

<div class="image-markup">
	<div class="tools" role="group" aria-label={labels.toolGroup}>
		{#each TOOLS as { id, icon } (id)}
			<button type="button" class="tool" aria-pressed={tool === id} onclick={() => { stop(); tool = id; }} data-testid="markup-{id}">
				<svg viewBox="0 0 24 24" aria-hidden="true"><path d={icon} /></svg>{labels.tools[id]}
			</button>
		{/each}
		<button type="button" class="tool" disabled={history.length === 0} onclick={undo} data-testid="markup-undo">
			<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 14 4 9l5-5M4 9h10a6 6 0 0 1 0 12h-3" /></svg>{labels.undo}
		</button>
		{#if markup.crop}
			<button type="button" class="tool" onclick={() => change({ ...markup, crop: null }, '')} data-testid="markup-whole">{labels.whole}</button>
		{/if}
	</div>

	<p class="help touch" data-testid="markup-touch-help">{labels.touchHelp}</p>
	<div class="stage">
		<!-- svelte-ignore a11y_no_noninteractive_element_interactions, a11y_no_noninteractive_tabindex -->
		<div
			class="surface"
			role="application"
			aria-label={labels.surface}
			aria-describedby="image-markup-help"
			tabindex="0"
			onpointerdown={down}
			onpointermove={move}
			onpointerup={lift}
			onpointercancel={lift}
			onkeydown={key}
			onblur={() => { if (cursor) stop(); cursor = null; }}
			data-testid="markup-surface"
		>
			<canvas bind:this={canvas}></canvas>
			{#if crop}
				<div class="cut" style:left={percent(crop.x, width)} style:top={percent(crop.y, height)} style:width={percent(crop.width, width)} style:height={percent(crop.height, height)} data-testid="markup-cut"></div>
			{/if}
			{#if cursor}<div bind:this={cross} class="cursor" style:left={percent(cursor.x, width)} style:top={percent(cursor.y, height)}></div>{/if}
		</div>
		{#if crop && (!origin || cutting === null)}
			{#each CORNERS as corner (corner)}
				{@const at = cornerPoint(crop, corner)}
				<button
					type="button"
					class="corner"
					aria-label={labels.corners[corner]}
					style:left={percent(at.x, width)}
					style:top={percent(at.y, height)}
					onpointerdown={(event) => dragCorner(event, corner)}
					onpointermove={(event) => dragCorner(event, corner)}
					onpointerup={(event) => dragCorner(event, corner)}
					onpointercancel={(event) => dragCorner(event, corner)}
					onkeydown={(event) => keyCorner(event, corner)}
					data-testid="markup-corner-{corner}"
				></button>
			{/each}
		{/if}
	</div>
	<p id="image-markup-help" class="help">{labels.keyboardHelp}</p>
	<p class="said" role="status">{said}</p>
</div>

<style>
	.tools {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		margin-bottom: 0.75rem;
	}
	.tool {
		display: inline-flex;
		min-height: 44px;
		align-items: center;
		gap: 0.4rem;
		padding: 0 0.8rem;
		border: 1px solid var(--border, #8a8a8a);
		border-radius: 10px;
		background: transparent;
		color: inherit;
		font-size: 0.875rem;
		font-weight: 500;
	}
	.tool[aria-pressed='true'] {
		border-color: var(--foreground, #111);
		background: var(--foreground, #111);
		color: var(--background, #fff);
	}
	.tool:disabled {
		opacity: 0.5;
	}
	.tool svg {
		width: 18px;
		height: 18px;
		flex: none;
		fill: none;
		stroke: currentColor;
		stroke-width: 2;
		stroke-linecap: round;
		stroke-linejoin: round;
	}
	.stage {
		position: relative;
		width: fit-content;
		max-width: 100%;
		margin-inline: auto;
	}
	.surface {
		position: relative;
		overflow: hidden;
		border: 1px solid var(--border, #8a8a8a);
		cursor: crosshair;
		touch-action: none;
		user-select: none;
		-webkit-user-select: none;
	}
	.surface:focus-visible,
	.tool:focus-visible,
	.corner:focus-visible {
		outline: 3px solid var(--ring, #1a6dff);
		outline-offset: 2px;
	}
	canvas {
		display: block;
		max-width: 100%;
		/* leaves room for the tools above and the button below, also on a phone */
		max-height: max(220px, min(58dvh, calc(92dvh - 350px)));
	}
	.cut {
		position: absolute;
		box-sizing: border-box;
		border: 2px solid #fff;
		outline: 1px solid #111;
		box-shadow: 0 0 0 9999px rgb(0 0 0 / 0.55);
		pointer-events: none;
	}
	.cursor {
		position: absolute;
		/* clear of a bar at the bottom */
		scroll-margin: 24px 0 110px;
		width: 24px;
		height: 24px;
		margin: -12px 0 0 -12px;
		border: 2px solid #fff;
		border-radius: 50%;
		outline: 2px solid #111;
		pointer-events: none;
	}
	.corner {
		position: absolute;
		width: 44px;
		height: 44px;
		margin: -22px 0 0 -22px;
		border-radius: 50%;
		background: radial-gradient(circle, #111 0 7px, #fff 7.5px 10px, transparent 10.5px);
		touch-action: none;
	}
	.help {
		margin-top: 0.75rem;
		font-size: 0.8125rem;
		color: var(--muted-foreground, #555);
	}
	.said {
		position: absolute;
		width: 1px;
		height: 1px;
		overflow: hidden;
		clip-path: inset(50%);
	}
	.touch {
		display: none;
		margin: 0 0 0.5rem;
	}
	/* a phone, upright or on its side: the full width to mark with a finger */
	@media (max-width: 639px) or ((pointer: coarse) and (max-height: 500px)) {
		canvas {
			width: 100%;
			max-height: none;
		}
		.stage {
			width: 100%;
		}
	}
	/* no keyboard there, and no room to spare; it stays as the description of the surface */
	@media ((pointer: coarse) and (hover: none)) or (max-width: 639px) {
		.help:not(.touch) {
			display: none;
		}
	}
	@media (pointer: coarse) and ((max-width: 639px) or (max-height: 500px)) {
		.touch {
			display: block;
		}
	}
</style>
