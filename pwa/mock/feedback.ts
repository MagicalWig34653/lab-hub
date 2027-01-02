import { randomUUID } from 'node:crypto';

// Card E0C68776: feedback to the operator. `trouble` makes the next calls fail the way the backend reports it.
interface MockCard {
	message: string;
	page: string;
	device: boolean;
	/** base64 of exactly the file that arrived */
	picture: string | null;
}
type Answer = { status: number; body?: unknown; code?: string; errors?: { field: string; code: string }[] };
const PROJECTS = [
	{ id: 'p1', name: 'Rückmeldungen' },
	{ id: 'p2', name: 'Ideen' }
];
const PAGES: Record<string, string> = { '/dashboard': 'Start', '/settings/appearance': 'Darstellung', '/settings/feedback': 'Rückmeldungen' };

export function createMockFeedback() {
	const fresh = () => ({
		connected: false,
		ended: false,
		unreachable: false,
		/** Todolino released no project at all */
		empty: false,
		project: null as string | null,
		address: undefined as string | undefined,
		trouble: null as { on: 'message' | 'picture' | 'preview' | 'status'; code: string; status?: number } | null,
		cards: [] as MockCard[]
	});
	let state = fresh();
	const receipts = new Map<string, MockCard>();

	const status = () => ({
		connected: state.connected,
		address: state.address,
		project: PROJECTS.find((p) => p.id === state.project),
		projects: state.connected && !state.ended && !state.unreachable && !state.empty ? PROJECTS : [],
		ended: state.ended,
		unreachable: state.unreachable
	});
	const trouble = (on: string): Answer | null => (state.trouble?.on === on ? { status: state.trouble.status ?? 503, code: state.trouble.code } : null);

	return {
		reset() {
			state = fresh();
			receipts.clear();
		},
		/** Test switch; answers with what has arrived. */
		control(change: Partial<ReturnType<typeof fresh>>) {
			state = { ...state, ...change };
			return state.cards;
		},
		handle(method: string, path: string, query: URLSearchParams, body: Record<string, unknown>, raw: Buffer, receipt: string, user: { display_name: string; is_operator: boolean }): Answer | null {
			if (path === '/api/v1/feedback' && method === 'GET') {
				return (
					trouble('preview') ?? {
						status: 200,
						body: {
							ready: state.connected && !state.ended && state.project !== null,
							basic: [
								{ key: 'from', value: user.display_name },
								{ key: 'page', value: PAGES[query.get('page') ?? ''] ?? 'Andere Seite' },
								{ key: 'version', value: '1.0.0' }
							],
							device: [
								{ key: 'device', value: 'Chrome auf dem Mac' },
								{ key: 'screen', value: `${query.get('width')} × ${query.get('height')}, ${query.get('theme') === 'dark' ? 'dunkel' : 'hell'}` }
							]
						}
					}
				);
			}
			if (path === '/api/v1/feedback' && method === 'POST') {
				const failed = trouble('message');
				if (failed) return failed;
				const card = { message: String(body.message), page: PAGES[String(body.page)] ?? 'Andere Seite', device: body.device === true, picture: null };
				state.cards.push(card);
				const id = randomUUID();
				receipts.set(id, card);
				return { status: 201, body: { receipt: id } };
			}
			if (path === '/api/v1/feedback/image' && method === 'PUT') {
				const failed = trouble('picture');
				if (failed) return failed;
				const card = receipts.get(receipt);
				if (!card) return { status: 422, code: 'validation_failed', errors: [{ field: 'receipt', code: 'invalid' }] };
				card.picture = raw.toString('base64');
				return { status: 204 };
			}
			if (!path.startsWith('/api/v1/system/feedback')) return null;
			if (!user.is_operator) return { status: 403, code: 'forbidden' };
			const action = `${method} ${path.slice('/api/v1/system/feedback'.length)}`;
			if (action === 'GET ') return trouble('status') ?? { status: 200, body: status() };
			if (action === 'DELETE ') {
				state = { ...fresh(), cards: state.cards };
				return { status: 204 };
			}
			if (action === 'POST /connect') {
				const address = String(body.address ?? '');
				const code = !address ? 'required' : !address.startsWith('https://') ? 'https_required' : null;
				if (code) return { status: 422, code: 'validation_failed', errors: [{ field: 'address', code }] };
				state.address = address;
				// stands in for the consent page of Todolino, which sends the browser back here
				return { status: 200, body: { url: '/settings/feedback?code=mock-code&state=mock-state' } };
			}
			if (action === 'POST /finish') {
				if (body.code !== 'mock-code' || body.state !== 'mock-state') return { status: 409, code: 'todolino_refused' };
				state.connected = true;
				state.ended = false;
				return { status: 200, body: status() };
			}
			if (action === 'PUT /project') {
				if (!PROJECTS.some((p) => p.id === body.id)) return { status: 422, code: 'validation_failed', errors: [{ field: 'id', code: 'invalid' }] };
				state.project = String(body.id);
				return { status: 200, body: status() };
			}
			return null;
		}
	};
}
