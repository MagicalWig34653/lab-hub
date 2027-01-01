import { createMockFeedback } from './feedback.ts';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { createDmsMock, type SeedExtraction } from './dms.ts';
import { createSettingsMock } from './dms-settings.ts';
import { createTokenStore } from './dms-sources.ts';
import { createInvoiceMock } from './invoice.ts';

/**
 * In-memory mock of the lab-hub auth API (contracts/openapi.yaml, WP-K1/K2). Test double only: it does not verify
 * WebAuthn signatures, it checks challenge ids, the setup token, invitations, the session cookie and the CSRF header.
 * Fixtures are synthetic. State lives in this object, so each test run starts from `createMockApi()`.
 */

type BackupSettings = { exclude: string[]; target: string; secret_set: boolean; s3?: Record<string, unknown>; sftp?: Record<string, unknown> };

/** Card 2EB68EE8: the rules of PUT /system/backup/settings the page depends on (required fields, secret bound to the destination). */
function saveBackupSettings(old: BackupSettings, body: Record<string, unknown>): BackupSettings | string {
	const target = body.target as string;
	const chosen = (target === 'none' ? {} : (body[target] ?? {})) as Record<string, unknown>;
	const required = target === 's3' ? ['endpoint', 'bucket', 'access_key'] : target === 'sftp' ? ['host', 'user'] : [];
	const missing = required.find((key) => !chosen[key]);
	if (missing) return `${target}.${missing}`;
	const keys = target === 's3' ? ['endpoint', 'access_key'] : ['host', 'port', 'user', 'auth'];
	const moved = old.target !== target || keys.some((k) => (old as never as Record<string, Record<string, unknown>>)[target]?.[k] !== chosen[k]);
	if (target !== 'none' && !body.secret && (moved || !old.secret_set)) return 'secret';
	const next: BackupSettings = { exclude: body.exclude as string[], target, secret_set: target !== 'none' };
	if (target === 's3') next.s3 = chosen;
	if (target === 'sftp') next.sftp = chosen;
	return next;
}

export const MOCK_SETUP_TOKEN = 'mock-setup-token';
/** Consent request of a client that names no scope: it is offered everything the companies can grant (any other id asks for documents only). */
export const MOCK_OPEN_REQUEST = '7c1d2e3f-4a5b-4c6d-8e7f-90a1b2c3d4e5';
const DOCUMENT_SCOPES = ['dms.read', 'dms.suggest'];
const OPEN_SCOPES = [
	...DOCUMENT_SCOPES, 'invoice.customers.read', 'invoice.customers.write', 'invoice.documents.finalize', 'invoice.documents.read', 'invoice.items.read', 'invoice.items.write'
];
export const MOCK_INVITE_TOKEN = 'mock-invite-token';
export const MOCK_RECOVERY_CODE = 'AAAA-BBBB-CCCC';

type Json = Record<string, unknown>;

interface MockPasskey {
	id: string;
	credentialId: string;
	name: string;
	createdAt: string;
}

interface MockUser {
	id: string;
	handle: string;
	display_name: string;
	is_operator: boolean;
	passkeys: MockPasskey[];
	recoveryCodes: Set<string>;
	accent?: string | null;
	/** Card 093FA4B6. An empty handle means: added by the operator, not signed in yet. */
	may_create_company: boolean;
	disabled: boolean;
	lastSeen?: string;
	events: { action: string; at: string }[];
}

interface MockSession {
	id: string;
	userId: string;
	kind: 'normal' | 'recovery';
	csrf: string;
	createdAt: string;
}

interface MockTenant {
	id: string;
	name: string;
	modules: Set<string>;
	roles: Map<string, string>;
}

interface MockInvitation {
	tenantId: string | null;
	role: string;
	used: boolean;
	id?: string;
	/** Link to one account (first sign-in or a further passkey). */
	userId?: string;
	handle?: string;
	invited?: string;
	invitedBy?: string;
	createdAt?: string;
	declined?: boolean;
}

/** Module catalogue of the mock installation (the real one is `GET /api/v1/modules`). Navigation mirrors DMSModule. */
const MOCK_MODULES = [
	{ key: 'dms', requires: [] as string[], enhances: [] as string[], installed: true },
	{ key: 'invoice', requires: [] as string[], enhances: ['dms'] as string[], installed: true }
];
const MOCK_NAVIGATION = [
	{ module: 'dms', key: 'dms', label_key: 'nav.dms', path: '/dms' },
	{ module: 'invoice', key: 'invoice', label_key: 'nav.invoice', path: '/invoice' }
];
const ROLES = ['owner', 'accountant', 'member', 'tax_advisor', 'customer_viewer'];
const DMS_READ = [
	'dms.document.read',
	'dms.document.create',
	'dms.document.update',
	'dms.document.download_original',
	'dms.suggestion.read',
	'dms.suggestion.decide',
	'dms.rule.read',
	'contact.contact.read',
	'contact.link.read'
];
const INVOICE_WRITE = ['invoice.master.read', 'invoice.document.read', 'invoice.payment.read', 'invoice.document.create', 'invoice.document.update'];
const CONTACT_WRITE = ['contact.contact.create', 'contact.contact.update'];
const OWNER_PERMISSIONS = [
	...DMS_READ,
	...INVOICE_WRITE,
	'invoice.document.finalize',
	'invoice.payment.write',
	'invoice.master.manage',
	...CONTACT_WRITE,
	'contact.contact.delete',
	'dms.document.trash',
	'dms.document.purge',
	'dms.document.retention',
	'dms.rule.manage',
	'dms.master.manage',
	'dms.tag.manage',
	'dms.integrity.run',
	'dms.settings.read',
	'dms.settings.manage',
	'dms.export.run',
	'dms.source.read',
	'dms.source.manage',
	'dms.import.read',
	'dms.import.manage',
	'dms.scan.use',
	'tenant.tenant.read',
	'tenant.member.read',
	'tenant.member.invite',
	'tenant.member.manage',
	'tenant.module.read',
	'tenant.module.manage',
	'tenant.webhook.read',
	'tenant.webhook.manage'
];
const MEMBER_PERMISSIONS = ['tenant.tenant.read', 'tenant.member.read', 'tenant.module.read', ...DMS_READ, ...INVOICE_WRITE, ...CONTACT_WRITE];
const ACCOUNTANT_PERMISSIONS = [...MEMBER_PERMISSIONS, 'contact.contact.delete', 'invoice.master.manage', 'invoice.document.finalize', 'invoice.payment.write', 'dms.settings.read'];
const TAX_ADVISOR_PERMISSIONS = ['tenant.tenant.read', 'tenant.module.read', 'contact.contact.read', 'invoice.master.read', 'invoice.document.read', 'invoice.payment.read'];
/** Reader without download right: sees metadata, cannot fetch the original (AK: original download only with permission). */
const VIEWER_PERMISSIONS = ['tenant.tenant.read', 'tenant.module.read', 'dms.document.read'];

export interface MockApi {
	handle(req: IncomingMessage, res: ServerResponse): Promise<boolean>;
	reset(): void;
}

class ProblemError extends Error {
	readonly status: number;
	readonly code: string;
	readonly title: string;
	readonly errors?: { field: string; code: string }[];

	constructor(status: number, code: string, title: string, errors?: { field: string; code: string }[]) {
		super(code);
		this.errors = errors;
		this.status = status;
		this.code = code;
		this.title = title;
	}
}

const PATH = /^\/api\//;

export function createMockApi(): MockApi {
	let users: MockUser[] = [];
	const uninstalled = new Set<string>();
	/** Test switch: what GET /system/backup answers. */
	let backup: Record<string, unknown> = { state: 'off' };
	const feedback = createMockFeedback();
	const noBackupTarget = () => ({ exclude: [] as string[], target: 'none', secret_set: false }) as BackupSettings;
	let backupSettings = noBackupTarget();
	let sessions = new Map<string, MockSession>();
	let challenges = new Map<string, { purpose: string; handle?: string; displayName?: string; inviteToken?: string }>();
	let tenants: MockTenant[] = [];
	/** Name typed into the setup form; the default is what the tests without a name expect. */
	let firstTenantName = '';
	let invitations = new Map<string, MockInvitation>();
	const dms = createDmsMock();
	const docSettings = createSettingsMock((tenantId) => dms.usedBytes(tenantId));
	const invoice = createInvoiceMock((tenantId, id) => dms.contactName(tenantId, id));
	const apiTokens = createTokenStore();
	// WP-AB1: one-time codes and device tokens (same rules as the backend: S256, one attempt per code, module and tenant binding).
	let deviceCodes = new Map<string, { userId: string; tenantId: string; module: string; deviceName: string; challenge: string; redirect: string; used: boolean }>();
	// Karte 7D0C2DE4: OAuth consent for AI clients (MCP) and the person's connected clients
	let oauthGrants: { id: string; client_name: string; tenant_id: string; tenant_name: string; scopes: string[]; created_at: string; last_used_at: string | null }[] = [];
	let devices: { id: string; token: string; userId: string; tenantId: string; module: string; deviceName: string; createdAt: string; revoked: boolean }[] = [];

	function reset() {
		apiTokens.reset();
		deviceCodes = new Map();
		devices = [];
		oauthGrants = [];
		users = [];
		backup = { state: 'off' };
		feedback.reset();
		backupSettings = noBackupTarget();
		uninstalled.clear();
		sessions = new Map();
		challenges = new Map();
		tenants = [];
		firstTenantName = '';
		dms.reset();
		docSettings.reset();
		invoice.reset();
		invitations = new Map([[MOCK_INVITE_TOKEN, { tenantId: null, role: 'member', used: false }]]);
	}
	reset();

	/** Like the real backend (Swift encodes UUIDs in upper case); folders on the server use the lower case form. */
	const tenantId = () => randomUUID().toUpperCase();

	/** Two synthetic tenants exist as soon as the first user does: the main tenant and a second one for tenant switching. */
	function ensureTenants(): [MockTenant, MockTenant] {
		if (tenants.length === 0) {
			tenants = [
				{ id: tenantId(), name: firstTenantName || 'Meine Firma', modules: new Set(), roles: new Map() },
				{ id: tenantId(), name: firstTenantName ? 'Praxis Linde' : 'Zweite Firma', modules: new Set(), roles: new Map() }
			];
		}
		return [tenants[0], tenants[1]];
	}

	function membershipsOf(user: MockUser) {
		return tenants
			.filter((t) => t.roles.has(user.id))
			.map((t) => ({ tenant_id: t.id, name: t.name, role: t.roles.get(user.id)! }));
	}

	function tenantFor(user: MockUser, id: string): MockTenant {
		const tenant = tenants.find((t) => t.id === id);
		if (!tenant || !tenant.roles.has(user.id)) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
		return tenant;
	}

	/** Test switch: no role has the import permissions. */
	let importsDenied = false;
	/** Test switch: no role may read or change the invoice master data. */
	let mastersDenied = false;

	function permissionsOf(role: string): string[] {
		const all = role === 'owner' ? OWNER_PERMISSIONS : role === 'customer_viewer' ? VIEWER_PERMISSIONS : role === 'accountant' ? ACCOUNTANT_PERMISSIONS : role === 'tax_advisor' ? TAX_ADVISOR_PERMISSIONS : MEMBER_PERMISSIONS;
		return all.filter((p) => !(importsDenied && p.startsWith('dms.import.')) && !(mastersDenied && p.startsWith('invoice.master.')));
	}

	function require(user: MockUser, tenant: MockTenant, permission: string) {
		if (!permissionsOf(tenant.roles.get(user.id)!).includes(permission)) {
			throw new ProblemError(403, 'forbidden', 'Keine Berechtigung');
		}
	}

	const installed = (key: string) => !uninstalled.has(key);
	function moduleState(tenant: MockTenant, key: string) {
		const catalogue = MOCK_MODULES.find((m) => m.key === key)!;
		const enabled = tenant.modules.has(key);
		return { key, requires: catalogue.requires, enhances: catalogue.enhances, installed: installed(key), enabled, effective: installed(key) && enabled };
	}

	function send(res: ServerResponse, status: number, body?: unknown, headers: Record<string, string> = {}) {
		const payload = body === undefined ? '' : JSON.stringify(body);
		res.writeHead(status, {
			'content-type': status >= 400 ? 'application/problem+json' : 'application/json',
			'x-request-id': randomUUID(),
			...headers
		});
		res.end(payload);
	}

	function problem(res: ServerResponse, error: ProblemError) {
		send(res, error.status, {
			type: `https://hub.example.org/problems/${error.code}`,
			title: error.title,
			status: error.status,
			code: error.code,
			request_id: randomUUID(),
			...(error.errors ? { errors: error.errors } : {})
		});
	}

	async function readRaw(req: IncomingMessage): Promise<Buffer> {
		const chunks: Buffer[] = [];
		for await (const chunk of req) chunks.push(chunk as Buffer);
		return Buffer.concat(chunks);
	}

	function parseBody(raw: Buffer): Json {
		if (raw.length === 0) return {};
		try {
			return JSON.parse(raw.toString('utf8')) as Json;
		} catch {
			throw new ProblemError(400, 'bad_request', 'Ungueltige Anfrage');
		}
	}

	function sessionResponse(user: MockUser, session: MockSession, token: string) {
		return {
			user: { id: user.id, handle: user.handle, display_name: user.display_name, is_operator: user.is_operator, may_create_company: user.may_create_company },
			memberships: membershipsOf(user),
			kind: session.kind,
			expires_at: new Date(Date.now() + 30 * 86400_000).toISOString(),
			csrf_token: session.csrf,
			_token: token
		};
	}

	function startSession(res: ServerResponse, status: number, user: MockUser, kind: 'normal' | 'recovery') {
		user.lastSeen = new Date().toISOString();
		const token = randomUUID();
		const session: MockSession = { id: randomUUID(), userId: user.id, kind, csrf: randomUUID(), createdAt: new Date().toISOString() };
		sessions.set(token, session);
		const { _token, ...body } = sessionResponse(user, session, token);
		void _token;
		send(res, status, body, { 'set-cookie': `lh_session=${token}; HttpOnly; SameSite=Lax; Path=/` });
	}

	function cookieToken(req: IncomingMessage): string | null {
		const header = req.headers.cookie ?? '';
		const match = /(?:^|;\s*)lh_session=([^;]+)/.exec(header);
		return match ? match[1] : null;
	}

	function requireSession(req: IncomingMessage, write: boolean) {
		const token = cookieToken(req);
		const session = token ? sessions.get(token) : undefined;
		if (!token || !session) throw new ProblemError(401, 'unauthorized', 'Nicht angemeldet');
		if (write && req.headers['x-csrf-token'] !== session.csrf) {
			throw new ProblemError(403, 'csrf_invalid', 'CSRF-Pruefung fehlgeschlagen');
		}
		const user = users.find((u) => u.id === session.userId)!;
		return { token, session, user };
	}

	function passkeyOptions(purpose: string, handle?: string, displayName?: string, inviteToken?: string) {
		const challengeId = randomUUID();
		challenges.set(challengeId, { purpose, handle, displayName, inviteToken });
		const challenge = Buffer.from(randomUUID()).toString('base64url');
		const publicKey =
			purpose === 'login'
				? { challenge, rpId: undefined, timeout: 60000, userVerification: 'required' }
				: {
						challenge,
						rp: { name: 'LAB hub' },
						user: {
							id: Buffer.from(randomUUID()).toString('base64url'),
							name: handle ?? 'user',
							displayName: displayName ?? handle ?? 'user'
						},
						pubKeyCredParams: [
							{ type: 'public-key', alg: -7 },
							{ type: 'public-key', alg: -257 }
						],
						authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
						timeout: 60000,
						attestation: 'none'
					};
		return { challenge_id: challengeId, public_key: publicKey };
	}

	function takeChallenge(body: Json, purpose: string) {
		const id = String(body.challenge_id ?? '');
		const entry = challenges.get(id);
		const credential = body.credential as { id?: unknown } | undefined;
		if (!entry || entry.purpose !== purpose || typeof credential?.id !== 'string') {
			throw new ProblemError(400, 'passkey_invalid', 'Passkey ungueltig');
		}
		challenges.delete(id);
		return { entry, credentialId: credential.id };
	}

	function newUser(handle: string, displayName: string, operator: boolean): MockUser {
		if (users.some((u) => u.handle === handle)) throw new ProblemError(409, 'handle_taken', 'Kennung vergeben');
		const user: MockUser = {
			id: randomUUID(),
			handle,
			display_name: displayName,
			is_operator: operator,
			passkeys: [],
			may_create_company: true,
			disabled: false,
			events: [],
			// One preset code lets the recovery-login flow be tested; the real backend issues none until the user generates them.
			recoveryCodes: new Set([MOCK_RECOVERY_CODE])
		};
		users.push(user);
		return user;
	}

	function addPasskey(user: MockUser, credentialId: string, name: string): MockPasskey {
		const passkey = { id: randomUUID(), credentialId, name, createdAt: new Date().toISOString() };
		user.passkeys.push(passkey);
		return passkey;
	}

	function passkeyInfo(p: MockPasskey) {
		return { id: p.id, name: p.name, created_at: p.createdAt, last_used_at: null, backed_up: false };
	}

	async function route(req: IncomingMessage, res: ServerResponse, path: string) {
		const method = req.method ?? 'GET';
		const write = method !== 'GET' && method !== 'HEAD';
		const raw = write ? await readRaw(req) : Buffer.alloc(0);
		const isBinary = (req.headers['content-type'] ?? '').match(/^(application\/octet-stream|image\/)/) !== null;
		const body = write && !isBinary ? parseBody(raw) : {};
		const query = new URL(req.url ?? '/', 'http://localhost').searchParams;

		if (method === 'GET' && path === '/api/version') return send(res, 200, { server: 'mock', api: '1', schema: null });

		if (method === 'GET' && path === '/api/v1/auth/setup') return send(res, 200, { needed: users.length === 0 });
		if (method === 'POST' && path === '/api/v1/auth/bootstrap/options') {
			if (users.length > 0) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			if (body.setup_token !== MOCK_SETUP_TOKEN) throw new ProblemError(403, 'setup_token_invalid', 'Setup-Token ungueltig');
			firstTenantName = typeof body.tenant_name === 'string' ? body.tenant_name.trim() : '';
			return send(res, 200, passkeyOptions('bootstrap', String(body.handle), String(body.display_name)));
		}
		if (method === 'POST' && path === '/api/v1/auth/bootstrap/verify') {
			const { entry, credentialId } = takeChallenge(body, 'bootstrap');
			if (users.length > 0) throw new ProblemError(409, 'conflict', 'Bereits eingerichtet');
			const user = newUser(entry.handle ?? 'owner', entry.displayName ?? 'owner', true);
			const [main, second] = ensureTenants();
			main.roles.set(user.id, 'owner');
			second.roles.set(user.id, 'member');
			addPasskey(user, credentialId, 'Passkey');
			return startSession(res, 201, user, 'normal');
		}
		if (method === 'POST' && path === '/api/v1/auth/invitations/lookup') {
			const invitation = invitations.get(String(body.invite_token));
			if (!invitation || invitation.used) throw new ProblemError(410, 'invitation_invalid', 'Einladung ungueltig oder abgelaufen');
			const expires_at = new Date(Date.now() + 72 * 3600_000).toISOString();
			const account = users.find((u) => u.id === invitation.userId);
			if (account) return send(res, 200, { kind: account.handle ? 'login' : 'account', display_name: account.display_name, expires_at });
			return send(res, 200, { kind: 'company', company: tenants.find((t) => t.id === invitation.tenantId)?.name ?? 'Meine Firma', role: invitation.role, expires_at });
		}
		if (method === 'POST' && path === '/api/v1/auth/register/options') {
			const invitation = invitations.get(String(body.invite_token));
			if (!invitation || invitation.used) {
				throw new ProblemError(410, 'invitation_invalid', 'Einladung ungueltig oder abgelaufen');
			}
			const known = users.find((u) => u.id === invitation.userId);
			if (known?.handle) return send(res, 200, passkeyOptions('register', known.handle, known.display_name, String(body.invite_token)));
			if (users.some((u) => u.handle === body.handle)) throw new ProblemError(409, 'handle_taken', 'Kennung vergeben');
			return send(res, 200, passkeyOptions('register', String(body.handle), String(body.display_name), String(body.invite_token)));
		}
		if (method === 'POST' && path === '/api/v1/auth/register/verify') {
			const { entry, credentialId } = takeChallenge(body, 'register');
			const invitation = invitations.get(entry.inviteToken ?? '');
			if (!invitation || invitation.used) throw new ProblemError(410, 'invitation_invalid', 'Einladung ungueltig oder abgelaufen');
			invitation.used = true;
			const account = users.find((u) => u.id === invitation.userId);
			if (account) {
				if (account.handle) account.events.unshift({ action: 'user.login_link_used', at: new Date().toISOString() });
				account.handle = entry.handle ?? account.handle;
				account.display_name = entry.displayName ?? account.display_name;
				addPasskey(account, credentialId, 'Passkey');
				return startSession(res, 201, account, 'normal');
			}
			const user = newUser(entry.handle ?? 'user', entry.displayName ?? 'user', false);
			const tenant = invitation.tenantId ? tenants.find((t) => t.id === invitation.tenantId)! : ensureTenants()[0];
			tenant.roles.set(user.id, invitation.role);
			addPasskey(user, credentialId, 'Passkey');
			return startSession(res, 201, user, 'normal');
		}
		if (method === 'POST' && path === '/api/v1/auth/login/options') return send(res, 200, passkeyOptions('login'));
		if (method === 'POST' && path === '/api/v1/auth/login/verify') {
			const { credentialId } = takeChallenge(body, 'login');
			const user = users.find((u) => u.passkeys.some((p) => p.credentialId === credentialId));
			if (!user || user.disabled) throw new ProblemError(401, 'login_failed', 'Anmeldung fehlgeschlagen');
			return startSession(res, 200, user, 'normal');
		}
		if (method === 'POST' && path === '/api/v1/auth/recovery/login') {
			const user = users.find((u) => u.handle === body.handle);
			if (!user || !user.recoveryCodes.delete(String(body.code))) {
				throw new ProblemError(401, 'login_failed', 'Anmeldung fehlgeschlagen');
			}
			return startSession(res, 200, user, 'recovery');
		}

		if (method === 'GET' && path === '/api/v1/auth/session') {
			const { token, session, user } = requireSession(req, false);
			const { _token, ...out } = sessionResponse(user, session, token);
			void _token;
			return send(res, 200, out);
		}
		if (method === 'POST' && path === '/api/v1/auth/logout') {
			const { token } = requireSession(req, true);
			sessions.delete(token);
			return send(res, 204, undefined, { 'set-cookie': 'lh_session=; HttpOnly; Path=/; Max-Age=0' });
		}

		if (method === 'POST' && path === '/api/v1/me/passkeys/options') {
			const { user } = requireSession(req, true);
			return send(res, 200, passkeyOptions('add', user.handle, user.display_name));
		}
		if (method === 'POST' && path === '/api/v1/me/passkeys/verify') {
			const { session, user } = requireSession(req, true);
			const { credentialId } = takeChallenge(body, 'add');
			const passkey = addPasskey(user, credentialId, String(body.name ?? 'Passkey'));
			session.kind = 'normal';
			return send(res, 201, passkeyInfo(passkey));
		}

		// Everything below is closed to emergency (recovery) sessions, like the backend (recovery_session_restricted).
		const auth = () => {
			const a = requireSession(req, write);
			if (a.session.kind === 'recovery') {
				throw new ProblemError(403, 'recovery_session_restricted', 'Nur Passkey anlegen erlaubt');
			}
			return a;
		};
		const parts = path.slice('/api/v1/'.length).split('/');

		if (method === 'POST' && path === '/api/v1/auth/logout-all') {
			const { user } = auth();
			let revoked = 0;
			for (const [token, s] of [...sessions]) {
				if (s.userId === user.id) {
					sessions.delete(token);
					revoked++;
				}
			}
			return send(res, 200, { revoked }, { 'set-cookie': 'lh_session=; HttpOnly; Path=/; Max-Age=0' });
		}
		if (method === 'GET' && path === '/api/v1/auth/sessions') {
			const { token, user } = auth();
			const items = [...sessions]
				.filter(([, s]) => s.userId === user.id)
				.map(([tk, s]) => ({
					id: s.id,
					kind: s.kind,
					created_at: s.createdAt,
					last_seen_at: s.createdAt,
					expires_at: new Date(Date.now() + 30 * 86400_000).toISOString(),
					current: tk === token
				}));
			return send(res, 200, { items });
		}
		if (method === 'DELETE' && parts[0] === 'auth' && parts[1] === 'sessions' && parts.length === 3) {
			const { user } = auth();
			const entry = [...sessions].find(([, s]) => s.id === parts[2] && s.userId === user.id);
			if (!entry) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			sessions.delete(entry[0]);
			return send(res, 204);
		}

		if (method === 'POST' && path === '/api/v1/auth/device-codes') {
			const { user } = auth();
			const invalid = (field: string) => new ProblemError(422, 'validation_failed', `Ungueltig: ${field}`);
			const tenant = tenants.find((t) => t.id === body.tenant_id);
			if (body.code_challenge_method !== 'S256') throw invalid('code_challenge_method');
			if (!/^[A-Za-z0-9_-]{43}$/.test(String(body.code_challenge))) throw invalid('code_challenge');
			const redirect = String(body.redirect_uri ?? '');
			if (!/^([a-z][a-z0-9+-]*(\.[a-z0-9+-]+)+:|http:\/\/(127\.0\.0\.1|\[::1\])[:/])[^#]*$/.test(redirect)) throw invalid('redirect_uri');
			if (!tenant || !tenant.roles.has(user.id)) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			if (!tenant.modules.has(String(body.module))) throw new ProblemError(404, 'module_disabled', 'Modul nicht aktiv');
			const code = randomBytes(32).toString('base64url');
			deviceCodes.set(code, { userId: user.id, tenantId: tenant.id, module: String(body.module), deviceName: String(body.device_name),
				challenge: String(body.code_challenge), redirect, used: false });
			const target = new URL(redirect);
			target.searchParams.append('code', code);
			if (typeof body.state === 'string') target.searchParams.append('state', body.state);
			return send(res, 201, { code, expires_at: new Date(Date.now() + 120_000).toISOString(), redirect_to: target.toString() });
		}
		if (method === 'POST' && path === '/api/v1/auth/device-tokens') {
			const entry = deviceCodes.get(String(body.code));
			const fail = () => new ProblemError(400, 'invalid_grant', 'Anmeldecode ungueltig');
			if (!entry || entry.used) throw fail();
			entry.used = true;
			const challenge = createHash('sha256').update(String(body.code_verifier)).digest('base64url');
			if (challenge !== entry.challenge || body.redirect_uri !== entry.redirect) throw fail();
			const device = { id: randomUUID(), token: 'lhd_' + randomBytes(32).toString('base64url'), userId: entry.userId, tenantId: entry.tenantId,
				module: entry.module, deviceName: entry.deviceName, createdAt: new Date().toISOString(), revoked: false };
			devices.push(device);
			return send(res, 201, { id: device.id, token: device.token, module: device.module, tenant_id: device.tenantId, device_name: device.deviceName,
				expires_at: new Date(Date.now() + 365 * 86400_000).toISOString() });
		}
		if (method === 'GET' && path === '/api/v1/auth/devices') {
			const { user } = auth();
			const items = devices
				.filter((d) => d.userId === user.id && !d.revoked)
				.reverse()
				.map((d) => ({ id: d.id, device_name: d.deviceName, module: d.module, tenant_id: d.tenantId,
					tenant_name: tenants.find((t) => t.id === d.tenantId)?.name ?? '', created_at: d.createdAt, last_used_at: null,
					expires_at: new Date(Date.parse(d.createdAt) + 365 * 86400_000).toISOString() }));
			return send(res, 200, { items });
		}
		if (method === 'DELETE' && parts[0] === 'auth' && parts[1] === 'devices' && parts.length === 3) {
			const { user } = auth();
			const device = devices.find((d) => d.id === parts[2] && d.userId === user.id);
			if (!device) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			device.revoked = true;
			return send(res, 204);
		}

		// WP-ST7: accent colour per user (same validation as the backend).
		if (method === 'GET' && path === '/api/v1/me/preferences') {
			return send(res, 200, { accent: auth().user.accent ?? null });
		}
		if (method === 'PUT' && path === '/api/v1/me/preferences') {
			const { user } = auth();
			const value = body.accent;
			const match = typeof value === 'string' ? /^#([0-9a-f]{3}|[0-9a-f]{6})$/i.exec(value) : null;
			if (value !== null && !match) throw new ProblemError(422, 'validation_failed', 'Die Eingaben sind ungültig.');
			const digits = match?.[1].toLowerCase();
			user.accent = digits ? '#' + (digits.length === 3 ? [...digits].map((d) => d + d).join('') : digits) : null;
			return send(res, 200, { accent: user.accent });
		}
		if (method === 'GET' && path === '/api/v1/me/recovery-codes') {
			return send(res, 200, { remaining: auth().user.recoveryCodes.size });
		}
		if (method === 'POST' && path === '/api/v1/me/recovery-codes') {
			const { user } = auth();
			const codes = Array.from({ length: 8 }, (_, i) => `MOCK-${String(i + 1).padStart(4, '0')}-${randomUUID().slice(0, 4).toUpperCase()}`);
			user.recoveryCodes = new Set(codes);
			return send(res, 201, { codes });
		}
		if (method === 'GET' && path === '/api/v1/me/passkeys') {
			return send(res, 200, { items: auth().user.passkeys.map(passkeyInfo) });
		}
		if (method === 'DELETE' && parts[0] === 'me' && parts[1] === 'passkeys' && parts.length === 3) {
			const { user } = auth();
			const index = user.passkeys.findIndex((p) => p.id === parts[2]);
			if (index < 0) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			if (user.passkeys.length === 1) throw new ProblemError(409, 'last_passkey', 'Letzter Passkey');
			user.passkeys.splice(index, 1);
			return send(res, 204);
		}

		if (parts[0] === 'auth' && parts[1] === 'oauth') {
			const { user } = auth();
			if (method === 'GET' && parts[2] === 'requests' && parts.length === 4) {
				const open = parts[3] === MOCK_OPEN_REQUEST;
				return send(res, 200, {
					id: parts[3], client_name: open ? 'T3 Code' : 'Claude Code', redirect_host: 'client.example.org', expires_at: new Date(Date.now() + 600_000).toISOString(),
					scopes: (open ? OPEN_SCOPES : DOCUMENT_SCOPES).map((name) => ({
						name, selected: /\.(read|suggest)$/.test(name), instance: false,
						tenants: tenants.filter((t) => t.roles.has(user.id) && moduleState(t, name.split('.')[0]).effective).map((t) => t.id)
					}))
				});
			}
			if (method === 'POST' && parts[2] === 'requests' && parts[4] === 'decision') {
				const tenant = tenants.find((t) => t.id === body.tenant_id);
				if (body.approve !== true) return send(res, 200, { redirect_to: 'https://client.example.org/callback?error=access_denied&state=st-1&iss=http%3A%2F%2Flocalhost' });
				if (!tenant || !tenant.roles.has(user.id)) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
				const off = ((body.scopes as string[]) ?? []).filter((name) => !moduleState(tenant, name.split('.')[0]).effective);
				if (off.length) throw new ProblemError(404, 'module_disabled', 'Modul nicht aktiv', off.map((name) => ({ field: name, code: name.split('.')[0] })));
				oauthGrants.unshift({ id: randomUUID(), client_name: parts[3] === MOCK_OPEN_REQUEST ? 'T3 Code' : 'Claude Code', tenant_id: tenant.id, tenant_name: tenant.name, scopes: (body.scopes as string[]) ?? [], created_at: new Date().toISOString(), last_used_at: null });
				return send(res, 200, { redirect_to: 'https://client.example.org/callback?code=synthetic-code&state=st-1&iss=http%3A%2F%2Flocalhost' });
			}
			if (method === 'GET' && parts[2] === 'grants') return send(res, 200, { items: oauthGrants });
			if (method === 'PATCH' && parts[2] === 'grants') {
				const grant = oauthGrants.find((g) => g.id === parts[3]);
				if (!grant) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
				grant.scopes = grant.scopes.filter((name) => !(body.withdraw_scopes as string[]).includes(name));
				if (!grant.scopes.length) oauthGrants = oauthGrants.filter((g) => g !== grant);
				return send(res, 200, { scopes: grant.scopes });
			}
			if (method === 'DELETE' && parts[2] === 'grants') {
				oauthGrants = oauthGrants.filter((g) => g.id !== parts[3]);
				return send(res, 204);
			}
			throw new ProblemError(404, 'not_found', 'Nicht gefunden');
		}

		if (parts[0] === 'auth' && parts[1] === 'api-tokens') {
			const { user } = auth();
			const result = apiTokens.handle(method, parts.slice(2), body, user.id);
			if ('code' in result) throw new ProblemError(result.status, result.code, result.title);
			return send(res, result.status, result.body);
		}

		if (path.startsWith('/api/v1/feedback') || path.startsWith('/api/v1/system/feedback')) {
			const answer = feedback.handle(method, path, query, body, raw, String(req.headers['x-feedback-receipt'] ?? ''), auth().user);
			if (!answer) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			if (answer.code) throw new ProblemError(answer.status, answer.code, 'Rückmeldung', answer.errors);
			return send(res, answer.status, answer.body);
		}

		// Card 2EB68EE8: state of the scheduled backup (operator only)
		if (method === 'GET' && path === '/api/v1/system/backup') {
			const { user } = auth();
			if (!user.is_operator) throw new ProblemError(403, 'forbidden', 'Verboten');
			if (backup.state === 'error') throw new ProblemError(500, 'internal_error', 'Interner Fehler');
			return send(res, 200, { requested: false, running: false, last_excluded: [], target: backupSettings.target, upload: { state: 'none' }, ...backup });
		}
		if (path === '/api/v1/system/backup/settings' || path === '/api/v1/system/backup/run') {
			const { user } = auth();
			if (!user.is_operator) throw new ProblemError(403, 'forbidden', 'Verboten');
			if (method === 'GET') return send(res, 200, backupSettings);
			if (method === 'POST') {
				if (backup.state === 'off') throw new ProblemError(409, 'backup_off', 'Keine Sicherung');
				backup = { ...backup, requested: true };
				return send(res, 202);
			}
			const next = saveBackupSettings(backupSettings, body);
			if (typeof next === 'string') {
				const problem = { type: 'https://hub.example.org/errors/validation_failed', title: 'Eingabe ungueltig', status: 422, code: 'validation_failed', request_id: 'mock' };
				return send(res, 422, { ...problem, errors: [{ field: next, code: 'required' }] }, { 'Content-Type': 'application/problem+json' });
			}
			backupSettings = next;
			return send(res, 200, backupSettings);
		}

		if (method === 'GET' && path === '/api/v1/modules') {
			auth();
			return send(res, 200, { items: MOCK_MODULES.map((m) => ({ ...m, installed: installed(m.key) })) });
		}
		if (method === 'PUT' && parts[0] === 'modules' && parts.length === 2) {
			const { user } = auth();
			if (!user.is_operator) throw new ProblemError(403, 'forbidden', 'Verboten');
			if (!MOCK_MODULES.some((m) => m.key === parts[1])) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			if (typeof body.enabled !== 'boolean') throw new ProblemError(422, 'validation_failed', 'Eingabe ungueltig');
			if (body.enabled) uninstalled.delete(parts[1]);
			else uninstalled.add(parts[1]);
			return send(res, 200, { key: parts[1], installed: body.enabled });
		}
		// Card 22D52A15: document settings of the installation (operator only)
		if (parts[0] === 'operator' && parts[1] === 'dms' && parts[2] === 'settings') {
			const { user } = auth();
			if (!user.is_operator) throw new ProblemError(403, 'forbidden', 'Verboten');
			return docSettings.handleOperator(
				method,
				parts.slice(3),
				body,
				tenants.filter((t) => t.roles.has(user.id)).map((t) => ({ id: t.id, name: t.name })),
				(status, payload) => send(res, status, payload),
				(status, code, title) => {
					throw new ProblemError(status, code, title);
				}
			);
		}
		// Card 093FA4B6: accounts (operator), invitations of the own account
		if (parts[0] === 'operator' && parts[1] === 'users') {
			const { user } = auth();
			if (!user.is_operator) throw new ProblemError(403, 'forbidden', 'Verboten');
			const now = () => new Date().toISOString();
			const info = (u: MockUser) => ({
				id: u.id, display_name: u.display_name, handle: u.handle || undefined, state: u.disabled ? 'disabled' : u.handle ? 'active' : 'pending', is_operator: u.is_operator,
				may_create_company: u.may_create_company, company_count: membershipsOf(u).length, last_seen_at: u.lastSeen, signed_in: [...sessions.values()].some((s) => s.userId === u.id), created_at: now(),
				link_expires_at: [...invitations.values()].some((i) => i.userId === u.id && !i.used) ? new Date(Date.now() + 7 * 86400_000).toISOString() : undefined
			});
			const newLink = (u: MockUser) => {
				for (const i of invitations.values()) if (i.userId === u.id) i.used = true;
				const token = `mock-invite-${randomUUID()}`;
				invitations.set(token, { tenantId: null, role: '', used: false, userId: u.id });
				return { id: u.id, token, link: `/invite/${token}`, expires_at: new Date(Date.now() + 7 * 86400_000).toISOString() };
			};
			const endSessions = (u: MockUser) => {
				for (const [key, s] of sessions) if (s.userId === u.id) sessions.delete(key);
			};
			if (parts.length === 2 && method === 'GET') return send(res, 200, { items: [...users].sort((a, b) => a.display_name.localeCompare(b.display_name)).map(info) });
			if (parts.length === 2 && method === 'POST') {
				const name = String(body.display_name ?? '').trim();
				if (!name || name.length > 80) throw new ProblemError(422, 'validation_failed', 'Eingabe ungueltig');
				const known = users.find((u) => body.id && u.id === body.id);
				if (known) {
					if (known.handle || known.disabled || known.display_name !== name || known.may_create_company !== (body.may_create_company !== false)) throw new ProblemError(409, 'conflict', 'Konflikt');
					return send(res, 201, newLink(known));
				}
				const added = newUser(`pending-${randomUUID()}`, name, false);
				added.handle = '';
				if (body.id) added.id = String(body.id);
				added.may_create_company = body.may_create_company !== false;
				return send(res, 201, newLink(added));
			}
			const target = users.find((u) => u.id === parts[2]);
			if (!target) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			const guard = (owner: boolean) => {
				if (target.id === user.id) throw new ProblemError(409, 'own_account', 'Eigenes Konto');
				const last = owner && tenants.some((t) => t.roles.get(target.id) === 'owner' && ![...t.roles].some(([id, r]) => r === 'owner' && id !== target.id && !users.find((u) => u.id === id)?.disabled));
				if (last) throw new ProblemError(409, 'user_last_owner', 'Letzter Inhaber');
			};
			const note = (action: string) => target.events.unshift({ action: `user.${action}`, at: now() });
			if (method === 'PATCH') {
				if (typeof body.display_name === 'string') { target.display_name = body.display_name.trim(); note('renamed'); }
				if (typeof body.may_create_company === 'boolean') { target.may_create_company = body.may_create_company; note(body.may_create_company ? 'company_allowed' : 'company_denied'); }
				if (typeof body.is_operator === 'boolean') { guard(false); target.is_operator = body.is_operator; note(body.is_operator ? 'operator_granted' : 'operator_revoked'); }
				if (typeof body.disabled === 'boolean') {
					if (body.disabled) { guard(true); endSessions(target); }
					target.disabled = body.disabled;
					note(body.disabled ? 'blocked' : 'unblocked');
				}
				return send(res, 200, info(target));
			}
			guard(method === 'DELETE');
			endSessions(target);
			if (parts[3] === 'link') { note('login_link_created'); return send(res, 201, newLink(target)); }
			if (parts[3] === 'sign-out') { note('signed_out'); return send(res, 204); }
			if (method === 'DELETE') {
				for (const t of tenants) t.roles.delete(target.id);
				users = users.filter((u) => u !== target);
				return send(res, 204);
			}
		}
		if (method === 'GET' && path === '/api/v1/me/account-events') return send(res, 200, { items: auth().user.events.slice(0, 20) });
		if (parts[0] === 'me' && parts[1] === 'invitations') {
			const { user } = auth();
			const company = (i: MockInvitation) => tenants.find((t) => t.id === i.tenantId)!;
			const joinCompany = (i: MockInvitation | undefined) => {
				if (!i || i.used || i.userId) throw new ProblemError(410, 'invitation_invalid', 'Einladung ungueltig');
				if (company(i).roles.has(user.id)) throw new ProblemError(409, 'already_member', 'Schon Mitglied');
				i.used = true;
				company(i).roles.set(user.id, i.role);
				return send(res, 200, { tenant_id: company(i).id, name: company(i).name, role: i.role });
			};
			const mine = [...invitations.values()].filter((i) => i.invited === user.id && !i.used && !i.declined);
			if (method === 'GET') return send(res, 200, { items: mine.map((i) => ({ id: i.id, company: company(i).name, role: i.role, invited_by: i.invitedBy, expires_at: new Date(Date.now() + 72 * 3600_000).toISOString() })) });
			if (parts[2] === 'join') return joinCompany(invitations.get(String(body.invite_token)));
			const invitation = mine.find((i) => i.id === parts[2]);
			if (parts[3] === 'accept') return joinCompany(invitation);
			if (!invitation) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
			invitation.declined = true;
			return send(res, 204);
		}

		if (method === 'GET' && path === '/api/v1/tenants') {
			const { user } = auth();
			return send(res, 200, { items: membershipsOf(user).map((m) => ({ id: m.tenant_id, name: m.name, role: m.role })) });
		}

		if (method === 'POST' && path === '/api/v1/tenants') {
			const { user } = auth();
			if (!user.is_operator && (!user.may_create_company || membershipsOf(user).length > 0)) throw new ProblemError(403, 'forbidden', 'Keine Berechtigung');
			const name = typeof body.name === 'string' ? body.name.trim() : '';
			if (name.length < 1 || name.length > 80) throw new ProblemError(422, 'validation_failed', 'Eingabe ungueltig');
			const created: MockTenant = { id: tenantId(), name, modules: new Set(), roles: new Map([[user.id, 'owner']]) };
			tenants.push(created);
			return send(res, 201, { id: created.id, name, role: 'owner' });
		}

		if (parts[0] === 'tenants' && parts.length >= 2) {
			const { user } = auth();
			const tenant = tenantFor(user, parts[1]);
			const role = tenant.roles.get(user.id)!;
			const sub = parts.slice(2).join('/');

			if (method === 'GET' && sub === '') {
				return send(res, 200, { id: tenant.id, name: tenant.name, role, permissions: permissionsOf(role) });
			}
			if (method === 'GET' && sub === 'modules') {
				require(user, tenant, 'tenant.module.read');
				return send(res, 200, {
					items: MOCK_MODULES.map((m) => moduleState(tenant, m.key)),
					navigation: MOCK_NAVIGATION.filter((n) => moduleState(tenant, n.module).effective)
				});
			}
			if (method === 'PUT' && parts[2] === 'modules' && parts.length === 4) {
				require(user, tenant, 'tenant.module.manage');
				if (!MOCK_MODULES.some((m) => m.key === parts[3])) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
				if (typeof body.enabled !== 'boolean') throw new ProblemError(422, 'validation_failed', 'Eingabe ungueltig');
				if (body.enabled) tenant.modules.add(parts[3]);
				else tenant.modules.delete(parts[3]);
				return send(res, 200, moduleState(tenant, parts[3]));
			}
			if (parts[2] === 'dms' || parts[2] === 'invoice' || parts[2] === 'contacts' || (method === 'GET' && sub === 'links')) {
				// Contacts and links belong to the core; they are served while the DMS or the invoice module is on.
				const owner = parts[2] === 'invoice' ? 'invoice' : 'dms';
				const active = parts[2] === 'dms' || parts[2] === 'invoice' ? tenant.modules.has(owner) : tenant.modules.has('dms') || tenant.modules.has('invoice');
				if (!active) throw new ProblemError(404, 'module_disabled', 'Modul nicht aktiviert');
				const ctx = {
					method,
					parts: parts.slice(2),
					query,
					headers: req.headers,
					json: body,
					raw,
					tenantId: tenant.id,
					permissions: permissionsOf(role),
					send: (status: number, payload?: unknown, headers?: Record<string, string>) => send(res, status, payload, headers),
					sendRaw: (status: number, buffer: Buffer, headers: Record<string, string>) => {
						res.writeHead(status, { 'x-request-id': randomUUID(), ...headers });
						res.end(buffer);
					},
					fail: (status: number, code: string, title: string): never => {
						throw new ProblemError(status, code, title);
					}
				};
				if (sub === 'links') {
					require(user, tenant, 'contact.link.read');
					return dms.links(ctx);
				}
				if (parts[2] === 'contacts') return dms.contacts(ctx);
				if (sub === 'invoice/takeover' && method === 'POST') return dms.takeover(ctx);
				if (parts[2] === 'invoice') {
					if (invoice.handle(ctx)) return;
				} else if (docSettings.handleTenant(ctx) || dms.handle(ctx)) return;
			}
			if (method === 'GET' && sub === 'members') {
				require(user, tenant, 'tenant.member.read');
				const items = [...tenant.roles].map(([id, r]) => {
					const u = users.find((x) => x.id === id)!;
					return { user_id: id, handle: u.handle, display_name: u.display_name, role: r, created_at: new Date().toISOString() };
				});
				return send(res, 200, { items });
			}
			if (method === 'PATCH' && parts[2] === 'members' && parts.length === 4) {
				require(user, tenant, 'tenant.member.manage');
				if (!tenant.roles.has(parts[3])) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
				if (!ROLES.includes(String(body.role))) throw new ProblemError(422, 'validation_failed', 'Eingabe ungueltig');
				const owners = [...tenant.roles.values()].filter((r) => r === 'owner').length;
				if (tenant.roles.get(parts[3]) === 'owner' && body.role !== 'owner' && owners === 1) {
					throw new ProblemError(409, 'last_owner', 'Letzter Inhaber');
				}
				tenant.roles.set(parts[3], String(body.role));
				return send(res, 200, { user_id: parts[3], role: body.role });
			}
			if (method === 'DELETE' && parts[2] === 'members' && parts.length === 4) {
				require(user, tenant, 'tenant.member.manage');
				if (!tenant.roles.has(parts[3])) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
				const owners = [...tenant.roles.values()].filter((r) => r === 'owner').length;
				if (tenant.roles.get(parts[3]) === 'owner' && owners === 1) throw new ProblemError(409, 'last_owner', 'Letzter Inhaber');
				tenant.roles.delete(parts[3]);
				return send(res, 204);
			}
			if (method === 'DELETE' && sub === 'membership') {
				if (role === 'owner' && [...tenant.roles.values()].filter((r) => r === 'owner').length === 1) throw new ProblemError(409, 'last_owner', 'Letzter Inhaber');
				tenant.roles.delete(user.id);
				return send(res, 204);
			}
			if (method === 'GET' && sub === 'invitations') {
				require(user, tenant, 'tenant.member.invite');
				const items = [...invitations.values()].filter((i) => i.tenantId === tenant.id && !i.used).reverse();
				return send(res, 200, { items: items.map((i) => ({ id: i.id, handle: i.handle, role: i.role, created_at: i.createdAt, expires_at: new Date(Date.now() + 72 * 3600_000).toISOString() })) });
			}
			if (method === 'DELETE' && parts[2] === 'invitations') {
				require(user, tenant, 'tenant.member.invite');
				const open = [...invitations.values()].find((i) => i.id === parts[3] && !i.used);
				if (!open) throw new ProblemError(404, 'not_found', 'Nicht gefunden');
				open.used = true;
				return send(res, 204);
			}
			if (method === 'POST' && sub === 'invitations') {
				require(user, tenant, 'tenant.member.invite');
				const inviteRole = typeof body.role === 'string' ? body.role : 'member';
				if (!ROLES.includes(inviteRole)) throw new ProblemError(422, 'validation_failed', 'Eingabe ungueltig');
				const token = `mock-invite-${randomUUID()}`;
				const handle = typeof body.handle === 'string' ? body.handle : undefined;
				const invited = handle ? users.find((u) => u.handle === handle) : undefined;
				if (invited && tenant.roles.has(invited.id)) throw new ProblemError(409, 'already_member', 'Schon Mitglied');
				for (const i of invitations.values()) if (handle && i.handle === handle && i.tenantId === tenant.id) i.used = true;
				const id = randomUUID();
				invitations.set(token, { tenantId: tenant.id, role: inviteRole, used: false, id, handle, invited: invited?.id, invitedBy: user.display_name, createdAt: new Date().toISOString() });
				return send(res, 201, {
					id,
					handle,
					token,
					role: inviteRole,
					expires_at: new Date(Date.now() + 72 * 3600_000).toISOString(),
					link: `/invite/${token}`
				});
			}
		}

		throw new ProblemError(404, 'not_found', 'Nicht gefunden');
	}

	return {
		reset,
		async handle(req, res) {
			const path = (req.url ?? '').split('?')[0];
			if (!PATH.test(path)) return false;
			if (path === '/api/__mock/dms/seed' && req.method === 'POST') {
				// Test helper: `count` synthetic documents in the first tenant (pagination tests).
				const raw = await readRaw(req);
				const { count, ...options } = JSON.parse(raw.toString('utf8') || '{}') as { count?: number; expire_exports?: boolean; trashed?: boolean; doc_date?: string; title?: string; tamper?: boolean; extraction?: SeedExtraction; suggest?: boolean; mail?: boolean; type_name?: string };
				dms.seed(tenants[0].id, count ?? 0, options);
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/dms/imports/deny' && req.method === 'POST') {
				// Test helper: take the import permissions away (visibility and 403).
				importsDenied = true;
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/invoice/deny-masters' && req.method === 'POST') {
				// Test helper: take the invoice master data permissions away (page shows the missing permission).
				mastersDenied = true;
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/invoice/items' && req.method === 'POST') {
				const { items } = JSON.parse((await readRaw(req)).toString('utf8')) as { items: Record<string, unknown>[] };
				invoice.seedItems(tenants[0].id, items);
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/role' && req.method === 'POST') {
				// Test helper: everyone in the main tenant gets this role (also the last owner).
				const { role } = JSON.parse((await readRaw(req)).toString('utf8')) as { role: string };
				for (const id of tenants[0].roles.keys()) tenants[0].roles.set(id, role);
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/contacts' && req.method === 'POST') {
				// Test helper: `{ contacts: [{ name, … }], clear }` for the main tenant.
				const { contacts = [], clear = false } = JSON.parse((await readRaw(req)).toString('utf8') || '{}');
				dms.seedContacts(ensureTenants()[0].id, contacts, clear);
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/invoice/sender' && req.method === 'POST') {
				// Test helper: changes the stored sender data, also what the page does not show.
				invoice.setSender(JSON.parse((await readRaw(req)).toString('utf8') || '{}'));
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/invoice/no-sender' && req.method === 'POST') {
				// Test helper: no sender data stored; the document detail names it before finalize (acceptance round 2, N6).
				invoice.noSender();
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/feedback' && req.method === 'POST') {
				send(res, 200, feedback.control(JSON.parse((await readRaw(req)).toString('utf8') || '{}')));
				return true;
			}
			if (path === '/api/__mock/backup' && req.method === 'POST') {
				// Test helper: state of the backup service (`{ state: 'error' }`: the request itself fails).
				backup = JSON.parse((await readRaw(req)).toString('utf8') || '{}') as Record<string, unknown>;
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/invoice/open-items' && req.method === 'POST') {
				// Test helper: final invoices with due dates in the first tenant (start page, card 3388EE4C).
				const { due_in_days } = JSON.parse((await readRaw(req)).toString('utf8')) as { due_in_days: (number | null)[] };
				invoice.seedOpenItems(tenants[0].id, due_in_days);
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/recovery-codes' && req.method === 'POST') {
				// Test helper: the number of unused recovery codes of every user (card 150CC483: none left).
				const { remaining } = JSON.parse((await readRaw(req)).toString('utf8')) as { remaining: number };
				for (const user of users) user.recoveryCodes = new Set(Array.from({ length: remaining }, (_, i) => `code-${i}`));
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/invoice/fresh' && req.method === 'POST') {
				// Test helper: tenants start without invoice document types and series, like a real fresh tenant (card 3E3CDA78).
				invoice.fresh();
				send(res, 204);
				return true;
			}
			if (path === '/api/__mock/reset' && req.method === 'POST') {
				importsDenied = false;
				mastersDenied = false;
				reset();
				send(res, 204);
				return true;
			}
			try {
				await route(req, res, path);
			} catch (error) {
				if (error instanceof ProblemError) problem(res, error);
				else problem(res, new ProblemError(500, 'internal_error', 'Interner Fehler'));
			}
			return true;
		}
	};
}
