import { createHash } from 'node:crypto';

// Same CSP as the backend's PWAStaticMiddleware.contentSecurityPolicy (kept in sync by csp.test.ts): own scripts plus the
// SHA-256 of every inline script in index.html, no 'unsafe-inline' or eval for scripts.
export function contentSecurityPolicy(indexHtml: string): string {
	const hashes = [...indexHtml.matchAll(/<script(\s[^>]*)?>([\s\S]*?)<\/script>/gi)]
		.filter((m) => !/src=/i.test(m[1] ?? ''))
		.map((m) => `'sha256-${createHash('sha256').update(m[2]).digest('base64')}'`);
	return [
		"default-src 'self'",
		`script-src ${["'self'", ...hashes].join(' ')}`,
		"style-src 'self' 'unsafe-inline'",
		"img-src 'self' blob: data:",
		"font-src 'self'",
		"connect-src 'self'",
		"frame-src 'self' blob:",
		"worker-src 'self'",
		"manifest-src 'self'",
		"object-src 'none'",
		"base-uri 'self'",
		"form-action 'self'",
		"frame-ancestors 'none'"
	].join('; ');
}
