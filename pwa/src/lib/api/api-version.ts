/** Major version of the API this build was made for (`GET /api/version`, field `api`; ARCHITEKTUR section 5). */
export const EXPECTED_API = '1';

export type ApiVersionState = 'ok' | 'mismatch' | 'unknown';

/** `unknown` (offline, proxy page, odd body) never raises the notice: the failing calls report themselves. */
export async function checkApiVersion(fetcher: (url: string) => Promise<Response> = (url) => fetch(url, { cache: 'no-store' })): Promise<ApiVersionState> {
	try {
		const response = await fetcher('/api/version');
		if (!response.ok) return 'unknown';
		const { api } = (await response.json()) as { api?: unknown };
		if (typeof api !== 'string') return 'unknown';
		return api === EXPECTED_API ? 'ok' : 'mismatch';
	} catch {
		return 'unknown';
	}
}
