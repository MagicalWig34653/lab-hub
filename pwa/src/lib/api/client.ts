import { ApiError, problemFromResponse } from './errors';
import type { components, operations, paths } from './types';
import type { TablePage } from '#lib/table/paged-list.svelte';

export { ApiError } from './errors';

type Schemas = components['schemas'];
export type SessionResponse = Schemas['SessionResponse'];
export type PasskeyInfo = Schemas['PasskeyInfo'];
export type Preferences = Schemas['Preferences'];
export type PasskeyOptionsResponse = Schemas['PasskeyOptionsResponse'];
export type TenantMembership = Schemas['TenantMembership'];
export type Role = Schemas['Role'];
export type SessionInfo = Schemas['SessionInfo'];
export type Member = Schemas['Member'];
export type DmsDocument = Schemas['DmsDocument'];
export type DmsFile = Schemas['DmsFile'];
export type DmsMaster = Schemas['DmsMaster'];
export type DmsSearchHit = Schemas['DmsSearchHit'];
export type DmsSearchPage = Schemas['DmsSearchPage'];
export type DmsFacets = Schemas['DmsFacets'];
export type DmsProcessing = Schemas['DmsProcessing'];
export type DmsExtraction = Schemas['DmsExtraction'];
export type DmsFact = Schemas['DmsFact'];
export type DmsDocumentKind = Schemas['DmsDocumentKind'];
export type DmsDocumentSource = Schemas['DmsDocumentSource'];
export type DmsCurrencyTotal = Schemas['DmsCurrencyTotal'];
export type DmsStats = Schemas['DmsStats'];
export type DmsSavedView = Schemas['DmsSavedView'];
export type DmsFolder = Schemas['DmsFolder'];
export type DmsSavedViewFilter = Schemas['DmsSavedViewFilter'];
export type DmsBulkResult = Schemas['DmsBulkResult'];
export type DmsBulkTarget = { id: string; rev: number };
export type DmsTablePage = Schemas['DmsTablePage'];
export type DmsTableItem = Schemas['DmsTableItem'];
export type DmsBulkPrevious = Schemas['DmsBulkPrevious'];
export type DmsAutoFolder = Schemas['DmsAutoFolder'];
export type DmsSelectionItem = Schemas['DmsSelectionItem'];
export type DmsOrigin = Schemas['DmsOrigin'];
/** Changes of a bulk edit: `null` clears type or correspondent; tags are added or removed (WP-PA5). */
export interface DmsBulkChanges {
	folder_id?: string | null;
	document_type_id?: string | null;
	correspondent_id?: string | null;
	add_tag_ids?: string[];
	remove_tag_ids?: string[];
}
export type DmsOperatorSettings = Schemas['DmsOperatorSettings'];
export type DmsTenantSettings = Schemas['DmsTenantSettings'];
export type Link = Schemas['Link'];
export type Contact = Schemas['Contact'];
export type InvoiceTakeover = Schemas['InvoiceTakeover'];
export type InvoiceTakeoverReport = Schemas['InvoiceTakeoverReport'];
export type ContactInput = Schemas['ContactInput'];
export type InvoiceDocument = Schemas['InvoiceDocument'];
export type InvoiceDocumentType = Schemas['InvoiceDocumentType'];
export type InvoiceDocumentTypeInput = Schemas['InvoiceDocumentTypeInput'];
export type InvoiceSeries = Schemas['InvoiceSeries'];
export type InvoiceSeriesInput = Schemas['InvoiceSeriesInput'];
export type InvoiceSettings = Schemas['InvoiceSettings'];
export type InvoiceSettingsPatch = Schemas['InvoiceSettingsPatch'];
export type InvoiceItem = Schemas['InvoiceItem'];
export type InvoiceCustomer = Schemas['InvoiceCustomer'];
/** Stock keeping comes later; the server keeps what is stored. */
export type InvoiceItemInput = Omit<Schemas['InvoiceItemInput'], 'track_stock'>;
export type InvoiceLayout = Schemas['InvoiceLayout'];
export type InvoiceStandardLayout = Schemas['InvoiceStandardLayout'];
export type InvoiceLayoutFont = Schemas['InvoiceLayoutFont'];
export type InvoiceImportedLayoutParams = Schemas['InvoiceImportedLayoutParams'];
export type InvoiceLayoutPatch = NonNullable<Ops['updateInvoiceLayout']['requestBody']>['content']['application/json'];
export type InvoiceForeignOrder = Schemas['InvoiceForeignOrder'];
export type InvoiceForeignOrderEvent = Schemas['InvoiceForeignOrderEvent'];
export type InvoiceForeignOrderInput = Schemas['InvoiceForeignOrderInput'];
export type InvoiceForeignOrderPatch = Schemas['InvoiceForeignOrderPatch'];
export type InvoiceForeignOrderStatus = Schemas['InvoiceForeignOrderStatus'];
export type InvoiceForeignOrderSummary = Schemas['InvoiceForeignOrderSummary'];
export type InvoiceOpenItemsSummary = Schemas['InvoiceOpenItemsSummary'];
export type OpenItemFilter = 'open' | 'overdue' | 'due_soon';
export type DmsRule = Schemas['DmsRule'];
export type DmsRuleInput = Schemas['DmsRuleInput'];
export type DmsRulePreview = Schemas['DmsRulePreview'];
export type DmsSuggestion = Schemas['DmsSuggestion'];
export type DmsDuplicate = Schemas['DmsDuplicate'];
export type DmsRetention = Schemas['DmsRetention'];
export type DmsPurge = Schemas['DmsPurge'];
export type DmsDeletionLogEntry = Schemas['DmsDeletionLogEntry'];
export type DmsIntegrityRun = Schemas['DmsIntegrityRun'];
export type DmsImport = Schemas['DmsImport'];
export type DmsImportInput = Schemas['DmsImportInput'];
export type DmsImportReport = Schemas['DmsImportReport'];
export type DmsNote = Schemas['DmsNote'];
export type DmsExport = Schemas['DmsExport'];
export type DmsExportParams = Schemas['DmsExportParams'];
export type DmsScanDevice = Schemas['DmsScanDevice'];
export type DmsScanJob = Schemas['DmsScanJob'];
export type DmsScanJobCreate = Schemas['DmsScanJobCreate'];
export type DmsSource = Schemas['DmsSource'];
export type DmsSourceInput = Schemas['DmsSourceInput'];
export type ApiToken = Schemas['ApiToken'];
export type Device = Schemas['Device'];
export type DeviceCode = Schemas['DeviceCode'];
export type OAuthConsent = Schemas['OAuthConsent'];
export type OAuthGrant = Schemas['OAuthGrant'];
export type DeviceCodeRequest = Ops['createDeviceCode']['requestBody']['content']['application/json'];
type Ops = import('./types').operations;
type JsonOf<T> = T extends { content: { 'application/json': infer B } } ? B : never;
export type TenantDetail = JsonOf<Ops['getTenant']['responses'][200]>;
export type TenantModules = JsonOf<Ops['listTenantModules']['responses'][200]>;
export type TenantModuleItem = TenantModules['items'][number];
export type NavigationEntry = TenantModules['navigation'][number];
export type TenantModuleState = JsonOf<Ops['setTenantModule']['responses'][200]>;
export type InvitationPreview = JsonOf<Ops['lookupInvitation']['responses'][200]>;
export type ManagedUser = Schemas['ManagedUser'];
export type AccountLink = Schemas['AccountLink'];
export type AccountEvent = Schemas['AccountEvent'];
export type MyInvitation = Schemas['MyInvitation'];
export type CompanyInvitation = Schemas['CompanyInvitation'];
export type InvitationCreated = JsonOf<Ops['createInvitation']['responses'][201]>;
export type Webhook = Schemas['Webhook'];
export type WebhookDelivery = Schemas['WebhookDelivery'];
type WebhookCreate = JsonOf<Ops['createWebhook']['requestBody']>;
type WebhookCreated = JsonOf<Ops['createWebhook']['responses'][201]>;
/** The contract declares `credential` as a free object (generated as Record<string, never>); we send the WebAuthn JSON. */
type VerifyBody = Omit<Schemas['PasskeyVerifyRequest'], 'credential'> & { credential: { [key: string]: unknown } };

const BASE = '/api/v1';
type Method = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';

let csrfToken: string | null = null;
let sessionEndedHandler: (() => void) | null = null;

/** The session response carries the CSRF token that cookie sessions must send on every write (X-CSRF-Token). */
export function setCsrfToken(token: string | null): void {
	csrfToken = token;
}

/** Called on a 401 for a data call while a session was believed valid (revoked elsewhere, expired). */
export function setSessionEndedHandler(handler: (() => void) | null): void {
	sessionEndedHandler = handler;
}

async function request<T>(method: Method, path: string, body?: unknown, extraHeaders: Record<string, string> = {}, as: 'json' | 'blob' = 'json'): Promise<T> {
	const headers: Record<string, string> = { Accept: 'application/json, application/problem+json', ...extraHeaders };
	// a file goes as it is; the caller names its type where the server checks it
	const file = body instanceof Blob;
	if (body !== undefined) headers['Content-Type'] = file ? (extraHeaders['Content-Type'] ?? 'application/octet-stream') : 'application/json';
	if (method !== 'GET' && csrfToken) headers['X-CSRF-Token'] = csrfToken;
	let response: Response;
	try {
		response = await fetch(BASE + path, {
			method,
			headers,
			credentials: 'same-origin',
			body: body === undefined ? undefined : file ? body : JSON.stringify(body)
		});
	} catch {
		throw new ApiError(0, 'network_error');
	}
	if (!response.ok) {
		const error = await problemFromResponse(response);
		const isAuthCall = path.startsWith('/auth/');
		if (response.status === 401 && csrfToken !== null && !isAuthCall) {
			sessionEndedHandler?.();
			throw new ApiError(401, 'session_ended', error.message, error.requestId);
		}
		throw error;
	}
	if (as === 'blob') return (await response.blob()) as T;
	const text = await response.text();
	return (text ? JSON.parse(text) : undefined) as T;
}

/** Auth routes (WP-K1). Payload and response types come from contracts/openapi.yaml via src/lib/api/types.ts. */
export const authApi = {
	setup: () => request<{ needed: boolean }>('GET', '/auth/setup'),
	bootstrapOptions: (body: Schemas['BootstrapOptionsRequest']) =>
		request<PasskeyOptionsResponse>('POST', '/auth/bootstrap/options', body),
	bootstrapVerify: (body: VerifyBody) => request<SessionResponse>('POST', '/auth/bootstrap/verify', body),
	/** What a one-time link leads to, without using it. */
	lookupInvitation: (token: string) => request<InvitationPreview>('POST', '/auth/invitations/lookup', { invite_token: token }),
	registerOptions: (body: Schemas['RegisterOptionsRequest']) =>
		request<PasskeyOptionsResponse>('POST', '/auth/register/options', body),
	registerVerify: (body: VerifyBody) => request<SessionResponse>('POST', '/auth/register/verify', body),
	loginOptions: () => request<PasskeyOptionsResponse>('POST', '/auth/login/options'),
	loginVerify: (body: VerifyBody) => request<SessionResponse>('POST', '/auth/login/verify', body),
	recoveryLogin: (body: Schemas['RecoveryLoginRequest']) => request<SessionResponse>('POST', '/auth/recovery/login', body),
	session: () => request<SessionResponse>('GET', '/auth/session'),
	logout: () => request<void>('POST', '/auth/logout'),
	logoutAll: () => request<{ revoked: number }>('POST', '/auth/logout-all'),
	sessions: () => request<{ items: SessionInfo[] }>('GET', '/auth/sessions'),
	revokeSession: (id: string) => request<void>('DELETE', `/auth/sessions/${id}`),
	addPasskeyOptions: () => request<PasskeyOptionsResponse>('POST', '/me/passkeys/options'),
	addPasskeyVerify: (body: VerifyBody) => request<PasskeyInfo>('POST', '/me/passkeys/verify', body)
};

/** WP-AB1: sign-in of module apps (device tokens). Only with a session; the app itself exchanges the code without the PWA. */
export const deviceApi = {
	list: () => request<{ items: Device[] }>('GET', '/auth/devices'),
	revoke: (id: string) => request<void>('DELETE', `/auth/devices/${id}`),
	createCode: (body: DeviceCodeRequest) => request<DeviceCode>('POST', '/auth/device-codes', body)
};

/** MCP/OAuth (Karte 7D0C2DE4): consent for AI clients and the person's connected clients. Only with a session. */
export const oauthApi = {
	request: (id: string) => request<OAuthConsent>('GET', `/auth/oauth/requests/${id}`),
	decide: (id: string, body: { approve: boolean; tenant_id?: string; scopes?: string[] }) => request<{ redirect_to: string }>('POST', `/auth/oauth/requests/${id}/decision`, body),
	grants: () => request<{ items: OAuthGrant[] }>('GET', '/auth/oauth/grants'),
	/** Only takes rights away; the answer lists what is left (nothing left = the connection has ended). */
	withdrawScopes: (id: string, scopes: string[]) => request<{ scopes: string[] }>('PATCH', `/auth/oauth/grants/${id}`, { withdraw_scopes: scopes }),
	revokeGrant: (id: string) => request<void>('DELETE', `/auth/oauth/grants/${id}`)
};

/** Own account (`/me/…`): passkeys and recovery codes. Adding a passkey lives in `authApi` (also allowed in an emergency session). */
export const meApi = {
	passkeys: () => request<{ items: PasskeyInfo[] }>('GET', '/me/passkeys'),
	revokePasskey: (id: string) => request<void>('DELETE', `/me/passkeys/${id}`),
	recoveryCodeStatus: () => request<{ remaining: number }>('GET', '/me/recovery-codes'),
	generateRecoveryCodes: () => request<{ codes: string[] }>('POST', '/me/recovery-codes'),
	/** What the operator changed on the own account. */
	accountEvents: () => request<{ items: AccountEvent[] }>('GET', '/me/account-events'),
	// WP-ST7: accent colour of the own account
	getPreferences: () => request<Preferences>('GET', '/me/preferences'),
	updatePreferences: (body: Preferences) => request<Preferences>('PUT', '/me/preferences', body)
};

export type InstalledModule = JsonOf<Ops['listModules']['responses'][200]>['items'][number];

/** State of the scheduled backup (card 2EB68EE8); operator only. */
export type BackupStatus = paths['/api/v1/system/backup']['get']['responses'][200]['content']['application/json'];
export type BackupSettings = components['schemas']['BackupSettings'];
export type BackupSettingsInput = JsonOf<NonNullable<Ops['updateBackupSettings']['requestBody']>>;
export const systemApi = {
	backup: () => request<BackupStatus>('GET', '/system/backup'),
	backupSettings: () => request<BackupSettings>('GET', '/system/backup/settings'),
	saveBackupSettings: (body: BackupSettingsInput) => request<BackupSettings>('PUT', '/system/backup/settings', body),
	runBackup: () => request<void>('POST', '/system/backup/run')
};

/** Accounts of the installation (card 093FA4B6): operator only. */
export const usersApi = {
	list: () => request<{ items: ManagedUser[] }>('GET', '/operator/users'),
	/** `id`: the same request under the same id adds nobody twice, see `CreateOnce`. */
	add: (body: { display_name: string; may_create_company: boolean }, id: string) => request<AccountLink>('POST', '/operator/users', { id, ...body }),
	update: (id: string, body: { display_name?: string; may_create_company?: boolean; disabled?: boolean; is_operator?: boolean }) =>
		request<ManagedUser>('PATCH', `/operator/users/${id}`, body),
	link: (id: string) => request<AccountLink>('POST', `/operator/users/${id}/link`),
	signOut: (id: string) => request<void>('POST', `/operator/users/${id}/sign-out`),
	remove: (id: string) => request<void>('DELETE', `/operator/users/${id}`)
};

/** Invitations for the own account. */
export const invitationsApi = {
	mine: () => request<{ items: MyInvitation[] }>('GET', '/me/invitations'),
	join: (token: string) => request<Schemas['TenantJoined']>('POST', '/me/invitations/join', { invite_token: token }),
	accept: (id: string) => request<Schemas['TenantJoined']>('POST', `/me/invitations/${id}/accept`),
	decline: (id: string) => request<void>('POST', `/me/invitations/${id}/decline`)
};

/** Installation-wide module switch (K3); `setInstalled` is allowed for the operator only. */
export const operatorApi = {
	modules: () => request<{ items: InstalledModule[] }>('GET', '/modules'),
	setInstalled: (module: string, enabled: boolean) =>
		request<{ key: string; installed: boolean }>('PUT', `/modules/${module}`, { enabled }),
	/** Document settings of the installation (card 22D52A15): operator only. `null` = program default. */
	dmsSettings: () => request<DmsOperatorSettings>('GET', '/operator/dms/settings'),
	updateDmsSettings: (body: { ocr_enabled?: boolean | null; max_upload_bytes?: number | null; default_quota_bytes?: number | null; default_retention_years?: number | null }) =>
		request<DmsOperatorSettings>('PUT', '/operator/dms/settings', body),
	setTenantQuota: (tenant: string, quotaBytes: number | null) =>
		request<{ tenant_id: string; quota_bytes: number | null; effective_quota_bytes: number }>('PUT', `/operator/dms/settings/tenants/${tenant}`, { quota_bytes: quotaBytes })
};

/** Tenant-scoped routes (WP-K2/K3): the tenant id is always part of the path. */
export const tenantApi = {
	list: () => request<{ items: TenantMembership[] }>('GET', '/tenants'),
	/** The operator at any time, everybody else only without a company; the caller becomes the owner. */
	create: (name: string) => request<TenantMembership>('POST', '/tenants', { name }),
	get: (tenant: string) => request<TenantDetail>('GET', `/tenants/${tenant}`),
	modules: (tenant: string) => request<TenantModules>('GET', `/tenants/${tenant}/modules`),
	setModule: (tenant: string, module: string, enabled: boolean) =>
		request<TenantModuleState>('PUT', `/tenants/${tenant}/modules/${module}`, { enabled }),
	members: (tenant: string) => request<{ items: Member[] }>('GET', `/tenants/${tenant}/members`),
	changeRole: (tenant: string, user: string, role: Role) =>
		request<{ user_id: string; role: Role }>('PATCH', `/tenants/${tenant}/members/${user}`, { role }),
	removeMember: (tenant: string, user: string) => request<void>('DELETE', `/tenants/${tenant}/members/${user}`),
	/** Ends the own membership; the last owner stays. */
	leave: (tenant: string) => request<void>('DELETE', `/tenants/${tenant}/membership`),
	invitations: (tenant: string) => request<{ items: CompanyInvitation[] }>('GET', `/tenants/${tenant}/invitations`),
	withdrawInvitation: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/invitations/${id}`),
	invite: (tenant: string, body: { handle?: string; role?: Role; expires_in_hours?: number }) =>
		request<InvitationCreated>('POST', `/tenants/${tenant}/invitations`, body),
	/** Document settings of the tenant (card 22D52A15): retention, upload size, text recognition; the quota is read-only. */
	dmsSettings: (tenant: string) => request<DmsTenantSettings>('GET', `/tenants/${tenant}/dms/settings`),
	updateDmsSettings: (tenant: string, body: { ocr_enabled?: boolean | null; max_upload_bytes?: number | null; retention_years?: number | null }) =>
		request<DmsTenantSettings>('PUT', `/tenants/${tenant}/dms/settings`, body)
};

export const webhookApi = {
	list: (tenant: string) => request<JsonOf<Ops['listWebhooks']['responses'][200]>>('GET', `/tenants/${tenant}/webhooks`),
	create: (tenant: string, body: WebhookCreate) => request<WebhookCreated>('POST', `/tenants/${tenant}/webhooks`, body),
	deliveries: (tenant: string, id: string) => request<JsonOf<Ops['listWebhookDeliveries']['responses'][200]>>('GET', `/tenants/${tenant}/webhooks/${id}/deliveries`),
	remove: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/webhooks/${id}`)
};

type Query = Record<string, string | number | boolean | undefined | null>;

function withQuery(path: string, query: Query): string {
	const params = new URLSearchParams();
	for (const [key, value] of Object.entries(query)) {
		if (value !== undefined && value !== null && value !== '') params.set(key, String(value));
	}
	const text = params.toString();
	return text ? `${path}?${text}` : path;
}

/** A route of a sorted and filtered table: filter names repeat, so the query comes ready made. */
const tableRequest = <T>(path: string, query: URLSearchParams) => request<T>('GET', query.size ? `${path}?${query}` : path);

export interface DocumentPage {
	items: DmsDocument[];
	next_cursor?: string | null;
	total?: number | null;
	/** Only with `totals=true`: sum per currency of the whole filtered set (decimal strings). */
	totals?: DmsCurrencyTotal[];
}

export interface DocumentListQuery {
	kind_conflict?: boolean;
	trashed?: boolean;
	status?: DmsDocument['status'];
	document_type_id?: string;
	tag_id?: string;
	correspondent_id?: string;
	q?: string;
	cursor?: string | null;
	limit?: number;
	/** Ask for `total` (expensive on large tenants; used by the dashboard card only). */
	count?: boolean;
	// WP-D7 extraction filters and sorting (same for every document kind).
	kind?: DmsDocumentKind;
	kind_certain?: boolean;
	currency?: string;
	amount_min?: string;
	amount_max?: string;
	extracted_from?: string;
	extracted_to?: string;
	due_from?: string;
	due_to?: string;
	reference?: string;
	sort?: 'created_at' | 'amount' | 'extracted_date' | 'due_date';
	order?: 'asc' | 'desc';
	// WP-D9
	source?: DmsDocumentSource;
	has_open_suggestions?: boolean;
	totals?: boolean;
}

export interface SearchQuery {
	/** Empty or omitted: browse without a search term (snippet is null). */
	q?: string;
	cursor?: string | null;
	limit?: number;
	facets?: boolean;
	/** Also return `total`, the number of all matches. */
	count?: boolean;
	document_type_id?: string;
	correspondent_id?: string;
	/** Comma separated tag ids; every tag must match. */
	tag_id?: string;
	date_from?: string;
	date_to?: string;
	// WP-D9: same extraction filters, source, open suggestions and sorting as the list
	kind?: DmsDocumentKind;
	kind_certain?: boolean;
	currency?: string;
	amount_min?: string;
	amount_max?: string;
	extracted_from?: string;
	extracted_to?: string;
	due_from?: string;
	due_to?: string;
	reference?: string;
	source?: DmsDocumentSource;
	has_open_suggestions?: boolean;
	/** `relevance` is the default (cursor on the score). */
	sort?: 'relevance' | 'created_at' | 'amount' | 'extracted_date' | 'due_date';
	order?: 'asc' | 'desc';
}

export interface UploadOptions {
	filename: string;
	idempotencyKey: string;
	/** Folder the document goes into. */
	folder?: string;
	onProgress?: (fraction: number) => void;
	signal?: AbortSignal;
}

/**
 * Upload of one file: raw body, no multipart (contract `dmsUpload`). XMLHttpRequest instead of fetch because only XHR
 * reports upload progress. Same cookie + CSRF rules as `request`.
 */
function uploadFile(tenant: string, file: Blob, options: UploadOptions): Promise<DmsDocument> {
	return new Promise((resolve, reject) => {
		const xhr = new XMLHttpRequest();
		xhr.open('POST', withQuery(`${BASE}/tenants/${tenant}/dms/uploads`, { filename: options.filename, folder_id: options.folder }));
		xhr.withCredentials = true;
		xhr.setRequestHeader('Accept', 'application/json, application/problem+json');
		xhr.setRequestHeader('Content-Type', 'application/octet-stream');
		xhr.setRequestHeader('Idempotency-Key', options.idempotencyKey);
		if (csrfToken) xhr.setRequestHeader('X-CSRF-Token', csrfToken);
		xhr.upload.onprogress = (event) => {
			if (event.lengthComputable) options.onProgress?.(event.loaded / event.total);
		};
		xhr.onerror = () => reject(new ApiError(0, 'network_error'));
		xhr.onabort = () => reject(new ApiError(0, 'aborted'));
		xhr.onload = () => {
			let parsed: unknown;
			try {
				parsed = xhr.responseText ? JSON.parse(xhr.responseText) : undefined;
			} catch {
				parsed = undefined;
			}
			if (xhr.status >= 200 && xhr.status < 300) return resolve(parsed as DmsDocument);
			const problem = (parsed ?? {}) as Partial<Schemas['Problem']>;
			if (xhr.status === 401 && csrfToken !== null) sessionEndedHandler?.();
			reject(
				new ApiError(
					xhr.status,
					typeof problem.code === 'string' ? problem.code : `http_${xhr.status}`,
					typeof problem.title === 'string' ? problem.title : xhr.statusText,
					typeof problem.request_id === 'string' ? problem.request_id : undefined
				)
			);
		};
		options.signal?.addEventListener('abort', () => xhr.abort(), { once: true });
		xhr.send(file);
	});
}

/** DMS routes (WP-D2/S1). Master data lists are small (no paging in the contract). */
export const dmsApi = {
	documents: (tenant: string, query: DocumentListQuery = {}) =>
		request<DocumentPage>('GET', withQuery(`/tenants/${tenant}/dms/documents`, { ...query })),
	search: (tenant: string, query: SearchQuery) =>
		request<DmsSearchPage>('GET', withQuery(`/tenants/${tenant}/dms/search`, { ...query })),
	/** Counters of the dashboard card (WP-D9); `today` = local day of the client (yyyy-MM-dd). */
	stats: (tenant: string, today?: string) => request<DmsStats>('GET', withQuery(`/tenants/${tenant}/dms/stats`, { today })),
	document: (tenant: string, id: string) => request<DmsDocument>('GET', `/tenants/${tenant}/dms/documents/${id}`),
	processing: (tenant: string, id: string) => request<DmsProcessing>('GET', `/tenants/${tenant}/dms/documents/${id}/processing`),
	/** Document kind and facts (WP-D7); 404 while nothing was extracted. */
	extraction: (tenant: string, id: string) => request<DmsExtraction>('GET', `/tenants/${tenant}/dms/documents/${id}/extraction`),
	runExtraction: (tenant: string, id: string) => request<DmsExtraction>('POST', `/tenants/${tenant}/dms/documents/${id}/extraction/run`),
	retryProcessing: (tenant: string, id: string) => request<DmsProcessing>('POST', `/tenants/${tenant}/dms/documents/${id}/processing/retry`),
	update: (tenant: string, id: string, patch: Record<string, unknown>, rev?: number) =>
		request<DmsDocument>('PATCH', `/tenants/${tenant}/dms/documents/${id}`, patch, rev === undefined ? undefined : { 'If-Match': String(rev) }),
	archive: (tenant: string, id: string) => request<DmsDocument>('POST', `/tenants/${tenant}/dms/documents/${id}/archive`),
	trash: (tenant: string, id: string, reason: string) =>
		request<DmsDocument>('POST', `/tenants/${tenant}/dms/documents/${id}/trash`, { reason }),
	restore: (tenant: string, id: string) => request<DmsDocument>('POST', `/tenants/${tenant}/dms/documents/${id}/restore`),
	/** Every match of a search as a bulk target (id, rev) with its title; no page, no upper limit ("select all"). */
	searchSelection: (tenant: string, query: SearchQuery) =>
		request<{ items: DmsSelectionItem[] }>('GET', withQuery(`/tenants/${tenant}/dms/search/selection`, { ...query })),
	/** WP-PA5: bulk edit and bulk trash; one result per document (rev conflicts only affect their document). */
	bulkEdit: (tenant: string, documents: DmsBulkTarget[], changes: DmsBulkChanges) =>
		request<DmsBulkResult>('POST', `/tenants/${tenant}/dms/documents/bulk`, { documents, ...changes }),
	bulkTrash: (tenant: string, documents: DmsBulkTarget[], reason: string) =>
		request<DmsBulkResult>('POST', `/tenants/${tenant}/dms/documents/bulk-trash`, { documents, reason }),
	/** "All documents" (card 62A39513): filtered and sorted by the server, readable from any position. */
	table: (tenant: string, query: URLSearchParams) => tableRequest<DmsTablePage>(`/tenants/${tenant}/dms/table`, query),
	/** Every match of the list as a bulk target. */
	tableSelection: (tenant: string, query: URLSearchParams) =>
		tableRequest<{ items: DmsSelectionItem[]; total: number }>(`/tenants/${tenant}/dms/table/selection`, query),
	bulkRevert: (tenant: string, documents: (DmsBulkTarget & { previous: DmsBulkPrevious })[]) =>
		request<DmsBulkResult>('POST', `/tenants/${tenant}/dms/documents/bulk-revert`, { documents }),
	bulkRestore: (tenant: string, documents: DmsBulkTarget[]) =>
		request<DmsBulkResult>('POST', `/tenants/${tenant}/dms/documents/bulk-restore`, { documents }),
	/** The originals of a selection as one ZIP file. */
	zip: (tenant: string, ids: string[]) => request<Blob>('POST', `/tenants/${tenant}/dms/documents/zip`, { ids }, {}, 'blob'),
	/** Folder tree of the company, parents first. */
	folders: (tenant: string) => request<{ items: DmsFolder[]; inbox: number }>('GET', `/tenants/${tenant}/dms/folders`),
	createFolder: (tenant: string, name: string, parent: string | null) => request<DmsFolder>('POST', `/tenants/${tenant}/dms/folders`, { name, parent_id: parent }),
	renameFolder: (tenant: string, id: string, name: string) => request<DmsFolder>('PATCH', `/tenants/${tenant}/dms/folders/${id}`, { name }),
	deleteFolder: (tenant: string, id: string, expected: number) => request<unknown>('DELETE', `/tenants/${tenant}/dms/folders/${id}?expected_documents=${expected}`),
	autoFolders: (tenant: string) => request<{ items: DmsAutoFolder[] }>('GET', `/tenants/${tenant}/dms/auto-folders`),
	createAutoFolder: (tenant: string, name: string, filter: Record<string, string>, groupBy: string | null) =>
		request<DmsAutoFolder>('POST', `/tenants/${tenant}/dms/auto-folders`, { name, filter, ...(groupBy ? { group_by: groupBy } : {}) }),
	updateAutoFolder: (tenant: string, id: string, changes: Record<string, unknown>) => request<DmsAutoFolder>('PATCH', `/tenants/${tenant}/dms/auto-folders/${id}`, changes),
	deleteAutoFolder: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/dms/auto-folders/${id}`),
	autoFolderGroups: (tenant: string, id: string, today: string) =>
		request<{ items: { key: string; name?: string | null; documents: number }[] }>('GET', `/tenants/${tenant}/dms/auto-folders/${id}/groups?today=${today}`),
	/** WP-PA5: saved views of the signed-in user. */
	views: (tenant: string) => request<{ items: DmsSavedView[] }>('GET', `/tenants/${tenant}/dms/views`),
	createView: (tenant: string, name: string, filter: DmsSavedViewFilter) =>
		request<DmsSavedView>('POST', `/tenants/${tenant}/dms/views`, { name, filter }),
	deleteView: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/dms/views/${id}`),
	/** URL of the file route (same origin, cookie auth); `inline` for preview, `attachment` for download. */
	fileUrl: (tenant: string, id: string, role: DmsFile['role'], disposition: 'inline' | 'attachment') =>
		withQuery(`${BASE}/tenants/${tenant}/dms/documents/${id}/file`, { role, disposition }),
	/** Fetches a file for inline preview (blob URL in the page; the response carries nosniff + CSP sandbox, so it is never navigated to). */
	fileBlob: async (tenant: string, id: string, role: DmsFile['role']): Promise<Blob> => {
		let response: Response;
		try {
			response = await fetch(withQuery(`${BASE}/tenants/${tenant}/dms/documents/${id}/file`, { role, disposition: 'inline' }), {
				credentials: 'same-origin'
			});
		} catch {
			throw new ApiError(0, 'network_error');
		}
		if (!response.ok) throw await problemFromResponse(response);
		return response.blob();
	},
	types: (tenant: string) => request<{ items: DmsMaster[] }>('GET', `/tenants/${tenant}/dms/types`),
	tags: (tenant: string) => request<{ items: DmsMaster[] }>('GET', `/tenants/${tenant}/dms/tags`),
	builtInKind: (tenant: string, kind: DmsDocumentKind) => request<DmsMaster>('POST', `/tenants/${tenant}/dms/kinds/builtin/${kind}`),
	kindConflicts: (tenant: string) => request<{ count: number }>('GET', `/tenants/${tenant}/dms/kind-conflicts`),
	acknowledgeKindConflicts: (tenant: string) => request<void>('DELETE', `/tenants/${tenant}/dms/kind-conflicts`),
	customFields: (tenant: string) => request<{ items: DmsMaster[] }>('GET', `/tenants/${tenant}/dms/custom-fields`),
	upload: uploadFile,
	notes: (tenant: string, id: string) => request<{ items: DmsNote[] }>('GET', `/tenants/${tenant}/dms/documents/${id}/notes`)
};

export interface Page<T> {
	items: T[];
	next_cursor: string | null;
	total?: number | null;
}

/** Master data resources with their path segment (contract: dms/types, tags, tag-groups, storage-paths, custom-fields). */
export type MasterResource = 'types' | 'tag-groups' | 'tags' | 'storage-paths' | 'custom-fields';

/** WP-D3/D5 routes: rules, suggestions, duplicates, retention and purge, integrity runs, exports, master data maintenance. */
export const dmsAdminApi = {
	suggestions: (tenant: string, query: { state?: 'open' | 'accepted' | 'rejected' | 'all'; kind?: string; document_id?: string; rule_id?: string; cursor?: string | null; limit?: number; count?: boolean } = {}) =>
		request<Page<DmsSuggestion>>('GET', withQuery(`/tenants/${tenant}/dms/suggestions`, { ...query })),
	documentSuggestions: (tenant: string, document: string, state: 'open' | 'accepted' | 'rejected' | 'all' = 'open') =>
		request<Page<DmsSuggestion>>('GET', withQuery(`/tenants/${tenant}/dms/documents/${document}/suggestions`, { state })),
	acceptSuggestion: (tenant: string, id: string) => request<DmsSuggestion>('POST', `/tenants/${tenant}/dms/suggestions/${id}/accept`),
	rejectSuggestion: (tenant: string, id: string) => request<DmsSuggestion>('POST', `/tenants/${tenant}/dms/suggestions/${id}/reject`),

	/** Every rule, page by page: the list must not end at the page limit of the server. */
	rules: async (tenant: string) => {
		const items: DmsRule[] = [];
		let cursor: string | null | undefined;
		do {
			const page: Page<DmsRule> = await request<Page<DmsRule>>('GET', withQuery(`/tenants/${tenant}/dms/rules`, { limit: 200, cursor }));
			items.push(...page.items);
			cursor = page.next_cursor;
		} while (cursor);
		return { items };
	},
	createRule: (tenant: string, body: DmsRuleInput) => request<DmsRule>('POST', `/tenants/${tenant}/dms/rules`, body),
	updateRule: (tenant: string, id: string, body: DmsRuleInput) => request<DmsRule>('PATCH', `/tenants/${tenant}/dms/rules/${id}`, body),
	deleteRule: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/dms/rules/${id}`),
	previewDraft: (tenant: string, body: DmsRuleInput) => request<DmsRulePreview>('POST', `/tenants/${tenant}/dms/rules/preview`, body),
	previewRule: (tenant: string, id: string, limit?: number) =>
		request<DmsRulePreview>('POST', `/tenants/${tenant}/dms/rules/${id}/preview`, limit === undefined ? undefined : { limit }),

	duplicates: (tenant: string, query: { state?: 'open' | 'confirmed' | 'dismissed' | 'all'; method?: string; document_id?: string; cursor?: string | null; limit?: number } = {}) =>
		request<Page<DmsDuplicate>>('GET', withQuery(`/tenants/${tenant}/dms/duplicates`, { ...query })),
	resolveDuplicate: (tenant: string, id: string, state: 'confirmed' | 'dismissed') =>
		request<DmsDuplicate>('POST', `/tenants/${tenant}/dms/duplicates/${id}/resolve`, { state }),

	retention: (tenant: string, document: string) => request<DmsRetention>('GET', `/tenants/${tenant}/dms/documents/${document}/retention`),
	setRetention: (tenant: string, document: string, body: { legal_hold?: boolean; retention_until?: string }) =>
		request<DmsRetention>('PATCH', `/tenants/${tenant}/dms/documents/${document}/retention`, body),
	purge: (tenant: string, document: string) => request<DmsPurge>('POST', `/tenants/${tenant}/dms/documents/${document}/purge`),
	deletionLog: (tenant: string, cursor?: string | null) => request<Page<DmsDeletionLogEntry>>('GET', withQuery(`/tenants/${tenant}/dms/deletion-log`, { cursor })),

	integrityRuns: (tenant: string) => request<{ items: DmsIntegrityRun[] }>('GET', `/tenants/${tenant}/dms/integrity-runs`),
	integrityRun: (tenant: string, id: string) => request<DmsIntegrityRun>('GET', `/tenants/${tenant}/dms/integrity-runs/${id}`),
	startIntegrityRun: (tenant: string) => request<DmsIntegrityRun>('POST', `/tenants/${tenant}/dms/integrity-runs`),

	exports: (tenant: string) => request<{ items: DmsExport[] }>('GET', `/tenants/${tenant}/dms/exports`),
	exportJob: (tenant: string, id: string) => request<DmsExport>('GET', `/tenants/${tenant}/dms/exports/${id}`),
	startExport: (tenant: string, params: DmsExportParams) => request<DmsExport>('POST', `/tenants/${tenant}/dms/exports`, params),
	exportFileUrl: (tenant: string, id: string) => `${BASE}/tenants/${tenant}/dms/exports/${id}/file`,

	masters: (tenant: string, resource: MasterResource) => request<{ items: DmsMaster[] }>('GET', `/tenants/${tenant}/dms/${resource}`),
	createMaster: (tenant: string, resource: MasterResource, body: Record<string, unknown>) =>
		request<DmsMaster>('POST', `/tenants/${tenant}/dms/${resource}`, body),
	updateMaster: (tenant: string, resource: MasterResource, id: string, body: Record<string, unknown>) =>
		request<DmsMaster>('PATCH', `/tenants/${tenant}/dms/${resource}/${id}`, body),
	deleteMaster: (tenant: string, resource: MasterResource, id: string) => request<void>('DELETE', `/tenants/${tenant}/dms/${resource}/${id}`)
};

/** WP-D6/PA2 routes: Paperless import runs. The token is only sent with `start`, never returned. */
export const dmsImportApi = {
	list: (tenant: string) => request<{ items: DmsImport[] }>('GET', `/tenants/${tenant}/dms/imports`),
	start: (tenant: string, body: DmsImportInput) => request<DmsImport>('POST', `/tenants/${tenant}/dms/imports`, body),
	cancel: (tenant: string, id: string) => request<DmsImport>('POST', `/tenants/${tenant}/dms/imports/${id}/cancel`),
	report: (tenant: string, id: string) => request<DmsImportReport>('GET', `/tenants/${tenant}/dms/imports/${id}/report`),
	reportUrl: (tenant: string, id: string) => `${BASE}/tenants/${tenant}/dms/imports/${id}/report`
};

/** Contacts are the correspondents of documents (K5); only listing is needed here. */
/** WP-D4 routes: DMS sources (mail, consume folder). The password is only ever sent, never returned. */
export interface DmsSourceTest {
	ok: boolean;
	unseen?: number;
	error?: string;
}
export type DmsSourcePatch = Partial<Pick<DmsSourceInput, 'name' | 'config' | 'password' | 'enabled' | 'include_existing_mails'>>;
/** Folders of a mail server, and whether it keeps colours. Without `password` the stored one of `source` is used, for its own connection only. */
export interface MailFolders {
	ok: boolean;
	folders?: { name: string; delimiter?: string | null }[];
	colors?: boolean;
	error?: string;
}

export const dmsSourcesApi = {
	list: (tenant: string) => request<{ items: DmsSource[] }>('GET', `/tenants/${tenant}/dms/sources`),
	create: (tenant: string, body: DmsSourceInput) => request<DmsSource>('POST', `/tenants/${tenant}/dms/sources`, body),
	update: (tenant: string, id: string, body: DmsSourcePatch) => request<DmsSource>('PATCH', `/tenants/${tenant}/dms/sources/${id}`, body),
	remove: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/dms/sources/${id}`),
	run: (tenant: string, id: string) => request<DmsSource>('POST', `/tenants/${tenant}/dms/sources/${id}/run`),
	mailFolders: (tenant: string, body: { source?: string; host: string; port: number; username: string; password?: string }) => request<MailFolders>('POST', `/tenants/${tenant}/dms/sources/mail-folders`, body),
	test: (tenant: string, id: string) => request<DmsSourceTest>('POST', `/tenants/${tenant}/dms/sources/${id}/test`)
};

/** WP-BR3: scanning through the Scan-Bridge (user routes; the bridge itself uses `scan/bridge*` with its token). */
const scanBase = (tenant: string) => `/tenants/${tenant}/dms/scan`;
export const dmsScanApi = {
	devices: (tenant: string) => request<{ items: DmsScanDevice[] }>('GET', `${scanBase(tenant)}/devices`),
	/** `archive` has a server default; the generated type marks it as required. */
	create: (tenant: string, body: Omit<DmsScanJobCreate, 'archive'>) => request<DmsScanJob>('POST', `${scanBase(tenant)}/jobs`, body),
	job: (tenant: string, id: string) => request<DmsScanJob>('GET', `${scanBase(tenant)}/jobs/${id}`),
	nextPage: (tenant: string, id: string) => request<DmsScanJob>('POST', `${scanBase(tenant)}/jobs/${id}/next-page`),
	finish: (tenant: string, id: string) => request<DmsScanJob>('POST', `${scanBase(tenant)}/jobs/${id}/finish`),
	cancel: (tenant: string, id: string) => request<DmsScanJob>('POST', `${scanBase(tenant)}/jobs/${id}/cancel`)
};

/** WP-D4 (F-05 minimal): personal API tokens for the share/scan API. The plain token is only in the create response. */
export const apiTokenApi = {
	list: () => request<{ items: ApiToken[] }>('GET', '/auth/api-tokens'),
	create: (body: { name: string; scopes: ('dms.upload' | 'dms.scan.bridge' | 'dms.read' | 'dms.suggest')[]; tenant_id?: string; expires_in_days?: number }) => request<ApiToken>('POST', '/auth/api-tokens', body),
	revoke: (id: string) => request<void>('DELETE', `/auth/api-tokens/${id}`)
};

/** Core links (K5): links of one object in both directions, e.g. mail and attachment (`kind` `mail_attachment`, from = attachment). Needs `contact.link.read`. */
export const linkApi = {
	list: (tenant: string, type: string, id: string) => request<{ items: Link[] }>('GET', withQuery(`/tenants/${tenant}/links`, { type, id }))
};

export const contactApi = {
	list: (tenant: string, query: { q?: string; limit?: number; cursor?: string | null; role?: 'customer' | 'supplier' | 'non_customer'; sort?: 'created' | 'name' } = {}) =>
		request<{ items: Contact[]; next_cursor: string | null }>('GET', withQuery(`/tenants/${tenant}/contacts`, { ...query })),
	/** Every contact by name, page by page: a selection list must not end at the page limit of the server. */
	all: async (tenant: string, role?: 'supplier') => {
		const items: Contact[] = [];
		let cursor: string | null = null;
		do {
			const page: { items: Contact[]; next_cursor: string | null } = await contactApi.list(tenant, { role, sort: 'name', limit: 200, cursor });
			items.push(...page.items);
			cursor = page.next_cursor;
		} while (cursor);
		return items;
	},
	get: (tenant: string, id: string) => request<Contact>('GET', `/tenants/${tenant}/contacts/${id}`),
	/** `key`: the same request under the same key creates nothing twice, see `CreateOnce`. */
	create: (tenant: string, input: ContactInput, key: string) => request<Contact>('POST', `/tenants/${tenant}/contacts`, input, { 'Idempotency-Key': key }),
	update: (tenant: string, id: string, input: ContactInput) => request<Contact>('PATCH', `/tenants/${tenant}/contacts/${id}`, input),
	remove: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/contacts/${id}`)
};

/** Invoice master data (WP-R1 routes): number series, document types and the sender data (`settings`). */
export const invoiceMasterApi = {
	series: (tenant: string) => request<{ items: InvoiceSeries[] }>('GET', `/tenants/${tenant}/invoice/series`),
	createSeries: (tenant: string, input: InvoiceSeriesInput) => request<InvoiceSeries>('POST', `/tenants/${tenant}/invoice/series`, input),
	updateSeries: (tenant: string, id: string, input: Partial<InvoiceSeriesInput>) => request<InvoiceSeries>('PATCH', `/tenants/${tenant}/invoice/series/${id}`, input),
	deleteSeries: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/invoice/series/${id}`),
	types: (tenant: string) => request<{ items: InvoiceDocumentType[] }>('GET', `/tenants/${tenant}/invoice/document-types`),
	createType: (tenant: string, input: InvoiceDocumentTypeInput) => request<InvoiceDocumentType>('POST', `/tenants/${tenant}/invoice/document-types`, input),
	updateType: (tenant: string, id: string, input: Partial<InvoiceDocumentTypeInput>) =>
		request<InvoiceDocumentType>('PATCH', `/tenants/${tenant}/invoice/document-types/${id}`, input),
	deleteType: (tenant: string, id: string) => request<void>('DELETE', `/tenants/${tenant}/invoice/document-types/${id}`),
	settings: (tenant: string) => request<InvoiceSettings>('GET', `/tenants/${tenant}/invoice/settings`),
	/** Changes only the given fields; `null` clears one. */
	updateSettings: (tenant: string, input: InvoiceSettingsPatch) => request<InvoiceSettings>('PATCH', `/tenants/${tenant}/invoice/settings`, input),
	/** Customers and articles of another program; `dry_run` only shows what would happen. */
	takeOver: (tenant: string, input: InvoiceTakeover) => request<InvoiceTakeoverReport>('POST', `/tenants/${tenant}/invoice/takeover`, input)
};

/** Articles that documents take their lines from (card 3FC0EF22). */
const itemBase = (tenant: string) => `/tenants/${tenant}/invoice/items`;
export const invoiceItemApi = {
	list: (tenant: string, query: { q?: string; active?: boolean } = {}) =>
		request<{ items: InvoiceItem[]; has_more: boolean }>('GET', withQuery(itemBase(tenant), { ...query })),
	table: (tenant: string, query: URLSearchParams) => tableRequest<TablePage<InvoiceItem>>(itemBase(tenant), query),
	get: (tenant: string, id: string) => request<InvoiceItem>('GET', `${itemBase(tenant)}/${id}`),
	create: (tenant: string, input: InvoiceItemInput, key: string) => request<InvoiceItem>('POST', itemBase(tenant), input, { 'Idempotency-Key': key }),
	update: (tenant: string, id: string, input: Partial<InvoiceItemInput>) => request<InvoiceItem>('PATCH', `${itemBase(tenant)}/${id}`, input),
	remove: (tenant: string, id: string) => request<void>('DELETE', `${itemBase(tenant)}/${id}`)
};

/** Invoice layouts: import, logo, fonts, preview with invented data, layout for new invoices. */
const layoutBase = (tenant: string) => `/tenants/${tenant}/invoice/layouts`;
export const invoiceLayoutApi = {
	list: (tenant: string) => request<{ items: InvoiceLayout[]; standard: InvoiceStandardLayout }>('GET', layoutBase(tenant)),
	standard: (tenant: string) => request<InvoiceStandardLayout>('GET', `${layoutBase(tenant)}/standard`),
	/** `null` takes the logo out. */
	setStandardLogo: (tenant: string, sha256: string | null) => request<InvoiceStandardLayout>('PATCH', `${layoutBase(tenant)}/standard`, { logo_sha256: sha256 }),
	previewStandard: (tenant: string) => request<{ id: string; expires_at: string }>('POST', `${layoutBase(tenant)}/standard/preview`),
	get: (tenant: string, id: string) => request<InvoiceLayout>('GET', `${layoutBase(tenant)}/${id}`),
	importFile: (tenant: string, file: Blob) => request<InvoiceLayout>('POST', `${layoutBase(tenant)}/import`, new Blob([file])),
	update: (tenant: string, id: string, patch: InvoiceLayoutPatch) => request<InvoiceLayout>('PATCH', `${layoutBase(tenant)}/${id}`, patch),
	remove: (tenant: string, id: string) => request<void>('DELETE', `${layoutBase(tenant)}/${id}`),
	uploadLogo: (tenant: string, file: Blob) => request<{ sha256: string }>('POST', `${layoutBase(tenant)}/logos`, file, { 'Content-Type': file.type }),
	fonts: (tenant: string) => request<{ items: InvoiceLayoutFont[] }>('GET', `${layoutBase(tenant)}/fonts`),
	uploadFont: (tenant: string, file: Blob) => request<InvoiceLayoutFont>('POST', `${layoutBase(tenant)}/fonts`, new Blob([file])),
	removeFont: (tenant: string, sha256: string) => request<void>('DELETE', `${layoutBase(tenant)}/fonts/${sha256}`),
	/** `null`: back to the standard layout. */
	setDefault: (tenant: string, id: string | null) => request<void>('PUT', `/tenants/${tenant}/invoice/layout-assignments/invoice`, { layout_id: id }),
	exportUrl: (tenant: string, id: string) => `${BASE}${layoutBase(tenant)}/${id}/export`,
	preview: (tenant: string, id: string) => request<{ id: string; expires_at: string }>('POST', `${layoutBase(tenant)}/${id}/preview`),
	/** The finished PDF, or `null` while it is being made. */
	async previewPdf(tenant: string, previewId: string): Promise<Blob | null> {
		const response = await fetch(invoiceLayoutApi.previewUrl(tenant, previewId), { credentials: 'same-origin' });
		if (response.ok) return response.blob();
		const error = await problemFromResponse(response);
		if (error.code === 'render_pending') return null;
		throw error;
	},
	previewUrl: (tenant: string, previewId: string) => `${BASE}/tenants/${tenant}/invoice/previews/${previewId}`
};

/** `rev` for If-Match; without it the server does not check. */
const ifMatch = (rev: number | undefined): Record<string, string> => (rev === undefined ? {} : { 'If-Match': String(rev) });

/** Invoice documents (WP-R2/R3 routes, WP-F6a slice): list, read, create a draft, finalize, convert. Amounts are decimal strings; the server calculates. */
export interface InvoiceLineInput {
	kind: 'item' | 'text' | 'heading';
	description: string;
	quantity?: string;
	unit_price?: string;
	tax_rate?: string;
	item_id?: string | null;
	unit?: string | null;
	second_quantity?: string | null;
	discount_kind?: 'percent' | 'amount' | null;
	discount_value?: string | null;
}

export type InvoiceCalculation = Schemas['InvoiceCalculation'];
export type InvoiceBalance = Schemas['InvoiceBalance'];
export type InvoiceDocumentLink = Schemas['InvoiceDocumentLink'];
export type InvoiceRecordPaymentInput = Schemas['InvoiceRecordPaymentInput'];
/** State of the server-rendered PDF of a final document (WP-R6). */
export type InvoicePdfState = 'ready' | 'pending' | 'failed' | 'not_started';

export interface InvoiceDocumentInput {
	document_type_id: string;
	contact_id: string;
	issue_date: string;
	delivery_date?: string | null;
	delivery_period?: 'day' | 'month';
	header_text?: string | null;
	footer_text?: string | null;
	note?: string | null;
	lines: InvoiceLineInput[];
}

export const invoiceApi = {
	openItemsSummary: (tenant: string) => request<InvoiceOpenItemsSummary>('GET', `/tenants/${tenant}/invoice/open-items/summary`),
	openItems: (tenant: string, filter: OpenItemFilter) =>
		request<operations['listInvoiceOpenItems']['responses'][200]['content']['application/json']>('GET', withQuery(`/tenants/${tenant}/invoice/open-items`, { filter })),
	types: (tenant: string) => request<{ items: InvoiceDocumentType[] }>('GET', `/tenants/${tenant}/invoice/document-types`),
	list: (tenant: string, query: { kind?: string; status?: string } = {}) =>
		request<operations['listInvoiceDocuments']['responses'][200]['content']['application/json']>('GET', withQuery(`/tenants/${tenant}/invoice/documents`, { ...query })),
	table: (tenant: string, query: URLSearchParams) => tableRequest<TablePage<InvoiceDocument>>(`/tenants/${tenant}/invoice/documents`, query),
	customers: (tenant: string, query: URLSearchParams) => tableRequest<TablePage<InvoiceCustomer>>(`/tenants/${tenant}/invoice/customers`, query),
	get: (tenant: string, id: string) => request<InvoiceDocument>('GET', `/tenants/${tenant}/invoice/documents/${id}`),
	/** `key`: the same request under the same key creates nothing twice, see `CreateOnce`. */
	create: (tenant: string, input: InvoiceDocumentInput, key: string) => request<InvoiceDocument>('POST', `/tenants/${tenant}/invoice/documents`, input, { 'Idempotency-Key': key }),
	/** `rev`: the version on the screen goes into If-Match; if the draft changed since, the server answers 412 and it stays a draft. */
	finalize: (tenant: string, id: string, rev: number, allowWithoutEInvoice: boolean) =>
		request<InvoiceDocument>('POST', `/tenants/${tenant}/invoice/documents/${id}/finalize?allow_without_einvoice=${allowWithoutEInvoice}`, {}, ifMatch(rev)),
	/** Replaces the given fields of a draft; `rev` goes into If-Match, a concurrent change answers 412. */
	update: (tenant: string, id: string, patch: Partial<InvoiceDocumentInput>, rev?: number) =>
		request<InvoiceDocument>('PATCH', `/tenants/${tenant}/invoice/documents/${id}`, patch, ifMatch(rev)),
	/** Only a draft can be deleted; `rev` goes into If-Match, a concurrent change answers 412. */
	removeDraft: (tenant: string, id: string, rev?: number) => request<void>('DELETE', `/tenants/${tenant}/invoice/documents/${id}`, undefined, ifMatch(rev)),
	/** Totals of a draft with unsaved lines, calculated by the server like on save and finalize; writes nothing. */
	calculate: (tenant: string, id: string, lines: InvoiceLineInput[]) =>
		request<InvoiceCalculation>('POST', `/tenants/${tenant}/invoice/documents/${id}/calculate`, { lines }),
	/** Totals of a document that is not stored yet. */
	calculateNew: (tenant: string, lines: InvoiceLineInput[]) => request<InvoiceCalculation>('POST', `/tenants/${tenant}/invoice/documents/calculate`, { lines }),
	/** PDF of a draft as it would look after finalizing; fetched with `invoiceLayoutApi.previewPdf`. */
	preview: (tenant: string, id: string) => request<{ id: string; expires_at: string }>('POST', `/tenants/${tenant}/invoice/documents/${id}/preview`, {}),
	pdfUrl: (tenant: string, id: string, disposition: 'inline' | 'attachment') =>
		`${BASE}/tenants/${tenant}/invoice/documents/${id}/pdf?disposition=${disposition}`,
	async pdfState(tenant: string, id: string): Promise<InvoicePdfState> {
		const response = await fetch(invoiceApi.pdfUrl(tenant, id, 'inline'), { credentials: 'same-origin' });
		if (response.ok) {
			void response.body?.cancel();
			return 'ready';
		}
		const error = await problemFromResponse(response);
		if (error.code === 'render_pending') return 'pending';
		if (error.code === 'render_failed') return 'failed';
		if (error.code === 'render_not_started') return 'not_started';
		throw error;
	},
	render: (tenant: string, id: string) => request<{ status: 'ready' | 'pending' }>('POST', `/tenants/${tenant}/invoice/documents/${id}/render`, {}),
	/** The key makes a repeated request (weak network) one draft; the same for a credit note. */
	convert: (tenant: string, id: string, documentTypeId: string, key: string) =>
		request<InvoiceDocument>('POST', `/tenants/${tenant}/invoice/documents/${id}/convert`, { document_type_id: documentTypeId }, { 'Idempotency-Key': key }),
	creditNote: (tenant: string, id: string, documentTypeId: string, key: string) =>
		request<InvoiceDocument>('POST', `/tenants/${tenant}/invoice/documents/${id}/credit-note`, { document_type_id: documentTypeId }, { 'Idempotency-Key': key }),
	links: (tenant: string, id: string) => request<{ items: InvoiceDocumentLink[] }>('GET', `/tenants/${tenant}/invoice/documents/${id}/links`),
	balance: (tenant: string, id: string) => request<InvoiceBalance>('GET', `/tenants/${tenant}/invoice/documents/${id}/balance`),
	/** Payment and allocation in one step, on a credit note a refund to the customer; the key makes a repeated request (weak network) one payment. */
	recordPayment: (tenant: string, id: string, input: InvoiceRecordPaymentInput, key: string) =>
		request<InvoiceBalance>('POST', `/tenants/${tenant}/invoice/documents/${id}/payments`, input, { 'Idempotency-Key': key }),
	takeBackPayment: (tenant: string, id: string, payment: string) => request<InvoiceBalance>('DELETE', `/tenants/${tenant}/invoice/documents/${id}/payments/${payment}`),
	eInvoiceUrl: (tenant: string, id: string, format: 'facturx' | 'xrechnung') => `${BASE}/tenants/${tenant}/invoice/documents/${id}/e-invoice?format=${format}`,
	/** What the e-invoice of a rendered document lacks (field names of the server), or null when it is there. */
	async eInvoiceGaps(tenant: string, id: string, format: 'facturx' | 'xrechnung'): Promise<string[] | null> {
		const response = await fetch(invoiceApi.eInvoiceUrl(tenant, id, format), { credentials: 'same-origin' });
		if (response.ok) {
			void response.body?.cancel();
			return null;
		}
		const error = await problemFromResponse(response);
		if (error.code === 'xml_unavailable') return error.fieldErrors.map((f) => f.field);
		throw error;
	}
};

/** Foreign orders (WP-FA1): kanban data, history, traffic light. `rev` goes into If-Match so that a second, concurrent change gets a 412 instead of overwriting. */
const foreignBase = (tenant: string) => `/tenants/${tenant}/invoice/foreign-orders`;

export const foreignOrderApi = {
	list: (tenant: string, query: { document_id?: string; supplier_id?: string; status?: InvoiceForeignOrderStatus; overdue?: boolean } = {}) =>
		request<{ items: InvoiceForeignOrder[] }>('GET', withQuery(foreignBase(tenant), { ...query })),
	summary: (tenant: string) => request<InvoiceForeignOrderSummary>('GET', `${foreignBase(tenant)}/summary`),
	get: (tenant: string, id: string) => request<InvoiceForeignOrder>('GET', `${foreignBase(tenant)}/${id}`),
	create: (tenant: string, input: InvoiceForeignOrderInput) => request<InvoiceForeignOrder>('POST', foreignBase(tenant), input),
	update: (tenant: string, id: string, patch: InvoiceForeignOrderPatch, rev?: number) =>
		request<InvoiceForeignOrder>('PATCH', `${foreignBase(tenant)}/${id}`, patch, ifMatch(rev)),
	move: (tenant: string, id: string, status: InvoiceForeignOrderStatus, note?: string, rev?: number) =>
		request<InvoiceForeignOrder>('POST', `${foreignBase(tenant)}/${id}/move`, note ? { status, note } : { status }, ifMatch(rev))
};
