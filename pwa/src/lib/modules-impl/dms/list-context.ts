/** The list a document was opened from, so that its page can step to the previous and next one (card 62A39513). */
export interface ListContext {
	tenant: string;
	/** Request of the list without position. */
	query: string;
	total: number;
	offset: number;
	id: string;
	/** Address of the list (folder, search, filters) for the way back. */
	address: string;
}

let context: ListContext | null = null;

export const rememberList = (value: ListContext): void => {
	context = value;
};

/** `null` when the document was not opened from the list, e.g. by a shared link. */
export const listOf = (tenant: string, id: string): ListContext | null => (context?.tenant === tenant && context.id === id ? context : null);
