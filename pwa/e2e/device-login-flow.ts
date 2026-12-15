import { createHash, randomBytes } from 'node:crypto';
import { expect } from './systemprotokolle';
import type { APIRequestContext, Page } from '@playwright/test';

// WP-AB1: the sign-in of a module app as the app sees it, shared by the real-backend spec (e2e/device-login.spec.ts) and the mock spec.
// The "app" is this test: it opens /app-login like the system browser would, catches the loopback redirect (RFC 8252 7.3) and
// exchanges code + PKCE verifier with its own request context (no cookies). All names are synthetic.

export const LOOPBACK = 'http://127.0.0.1:53111/callback';

export function pkce() {
	const verifier = randomBytes(32).toString('base64url');
	return { verifier, challenge: createHash('sha256').update(verifier).digest('base64url') };
}

export function appLoginUrl(challenge: string, extra: Record<string, string> = {}) {
	const query = new URLSearchParams({
		module: 'dms',
		code_challenge: challenge,
		code_challenge_method: 'S256',
		redirect_uri: LOOPBACK,
		state: 'e2e-state-1',
		device_name: 'iPhone Beispiel',
		...extra
	});
	return `/app-login?${query}`;
}

export async function shot(page: Page, dir: string | undefined, name: string) {
	if (!dir) return;
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await page.waitForLoadState('networkidle');
		await page.mouse.move(0, 0);
		await page.screenshot({ path: `${dir}/${name}-${mode}.png`, animations: 'disabled' });
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

/** Browser part: confirm in /app-login, return the code the app receives. */
export async function confirmInBrowser(page: Page, challenge: string, screenshots?: string): Promise<string> {
	let redirected: URL | null = null;
	await page.route('http://127.0.0.1:53111/**', async (route) => {
		redirected = new URL(route.request().url());
		await route.fulfill({ status: 200, contentType: 'text/plain', body: 'app' });
	});
	await page.goto(appLoginUrl(challenge));
	await expect(page.getByTestId('app-login-lead')).toContainText('„docs“');
	await expect(page.getByTestId('app-login-lead')).toContainText('iPhone Beispiel');
	await shot(page, screenshots, 'app-login');
	await page.getByTestId('app-login-allow').click();
	await expect.poll(() => redirected?.toString() ?? '').toContain('code=');
	const url = redirected as URL | null;
	expect(url!.searchParams.get('state')).toBe('e2e-state-1');
	await page.unroute('http://127.0.0.1:53111/**');
	return url!.searchParams.get('code')!;
}

/** App part: exchange code + verifier for the device token. */
export async function exchange(request: APIRequestContext, code: string, verifier: string) {
	return request.post('/api/v1/auth/device-tokens', { data: { code, code_verifier: verifier, redirect_uri: LOOPBACK } });
}
