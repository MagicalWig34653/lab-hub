import { feedbackApi } from '#lib/api/client';
import { empty, finish, openPicture, type Markup } from '#lib/image-markup/markup';
import { draw, snapshot } from '#lib/screenshot/capture';
import { theme } from '#lib/theme/theme.svelte';

// Card E0C68776: feedback to the operator. What somebody began stays when the sign-in ends, for the same account only: the text also over a reload
// (session storage of this tab), the picture only in memory.

const DRAFT = 'lh.feedback';
/** The server takes 5 MB. */
const MAX_BYTES = 4_900_000;

/** Why there is no picture of the page, or not all of it. */
export type PictureProblem = 'capture' | 'document' | 'file' | null;

class FeedbackStore {
	/** Whether feedback can be sent here at all; without it there is no button. */
	ready = $state(false);
	open = $state(false);
	owner = $state<string | null>(null);
	draft = $state('');
	withDevice = $state(true);
	/** The card is made; only its picture is still missing. */
	receipt = $state<string | null>(null);
	loading = $state(false);
	/** The person sends the text alone; the picture stays at hand. */
	leftOut = $state(false);
	problem = $state<PictureProblem>(null);
	source = $state.raw<HTMLCanvasElement | null>(null);
	markup = $state.raw<Markup>(empty());
	/** Exactly the file that is sent, and its address for showing it. */
	picture = $state.raw<{ file: Blob; url: string } | null>(null);
	private turn = 0;

	async look() {
		try {
			this.ready = (await feedbackApi.preview(surroundings('/'))).ready;
		} catch {
			this.ready = false;
		}
	}

	/** Copies the page before anything opens, then opens the panel. */
	begin(owner: string, missingLabel: string) {
		let shot: ReturnType<typeof snapshot> | null = null;
		try {
			shot = snapshot(missingLabel);
		} catch {
			// told below, like a picture that cannot be drawn
		}
		if (this.owner !== owner) this.restore(owner);
		this.dropPicture();
		this.receipt = null;
		this.open = true;
		const turn = ++this.turn;
		if (!shot) {
			this.problem = 'capture';
			return;
		}
		this.loading = true;
		void draw(shot)
			.then(async (canvas) => {
				if (turn !== this.turn) return;
				this.source = canvas;
				await this.apply(empty());
				this.problem = shot.missing ? 'document' : null;
			})
			.catch(() => {
				if (turn === this.turn) this.problem = 'capture';
			})
			.finally(() => {
				if (turn === this.turn) this.loading = false;
			});
	}

	/** Makes the file that is sent from what was marked. */
	async apply(markup: Markup) {
		if (!this.source) return;
		const file = await finish(this.source, markup, MAX_BYTES);
		this.markup = markup;
		this.show(file);
	}

	/** A picture the person chose or pasted instead. */
	async choose(file: Blob) {
		const turn = ++this.turn;
		this.loading = true;
		try {
			const canvas = await openPicture(file);
			if (turn !== this.turn) return;
			this.source = canvas;
			await this.apply(empty());
			this.problem = null;
			this.leftOut = false;
		} catch {
			if (turn === this.turn) this.problem = 'file';
		} finally {
			if (turn === this.turn) this.loading = false;
		}
	}

	private show(file: Blob) {
		if (this.picture) URL.revokeObjectURL(this.picture.url);
		this.picture = { file, url: URL.createObjectURL(file) };
	}

	dropPicture() {
		this.turn++;
		if (this.picture) URL.revokeObjectURL(this.picture.url);
		this.picture = null;
		this.source = null;
		this.markup = empty();
		this.problem = null;
		this.loading = false;
		this.leftOut = false;
	}

	keep() {
		try {
			sessionStorage.setItem(DRAFT, JSON.stringify({ owner: this.owner, text: this.draft }));
		} catch {
			// no storage: the text stays as long as the page
		}
	}

	private restore(owner: string) {
		this.owner = owner;
		this.draft = '';
		try {
			const kept = JSON.parse(sessionStorage.getItem(DRAFT) ?? 'null') as { owner: string; text: string } | null;
			if (kept?.owner === owner) this.draft = kept.text;
			else if (kept) sessionStorage.removeItem(DRAFT);
		} catch {
			// nothing was kept
		}
	}

	dropDraft() {
		this.draft = '';
		try {
			sessionStorage.removeItem(DRAFT);
		} catch {
			// no storage, nothing to forget
		}
	}

	close() {
		this.open = false;
		this.receipt = null;
		this.dropPicture();
	}

	/** Signed out on purpose, or somebody else signed in: nothing of the other person stays. */
	forget() {
		this.close();
		this.dropDraft();
		this.owner = null;
		this.ready = false;
	}
}

export const feedback = new FeedbackStore();

/** The page (without search text) and the screen a message is written on. */
export function surroundings(page: string) {
	return {
		page,
		width: window.innerWidth,
		height: window.innerHeight,
		theme: theme.dark ? ('dark' as const) : ('light' as const)
	};
}
