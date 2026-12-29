import { redirect } from '@sveltejs/kit';
import { authApi } from '#lib/api/client';

/** A fresh installation has nobody who could sign in: go to the setup page (card 2D8F1458). If the server does not answer, stay here. */
export async function load() {
	const { needed } = await authApi.setup().catch(() => ({ needed: false }));
	if (needed) redirect(307, '/setup');
}
