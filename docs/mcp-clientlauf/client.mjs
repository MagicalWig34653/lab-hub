import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js';
const BASE = process.env.BASE, SESSION = process.env.SESSION, TENANT = process.env.TENANT;
const log = (...a) => console.log(...a);
let saved = {}, verifier, code;
const provider = {
  get redirectUrl() { return 'http://127.0.0.1:8765/callback'; },
  get clientMetadata() { return { client_name: 'MCP SDK Testclient', redirect_uris: ['http://127.0.0.1:8765/callback'], grant_types: ['authorization_code', 'refresh_token'], response_types: ['code'], token_endpoint_auth_method: 'none', scope: 'dms.read dms.suggest' }; },
  clientInformation: () => saved.info,
  saveClientInformation: (i) => { saved.info = i; log('[dcr] client_id =', i.client_id); },
  tokens: () => saved.tokens,
  saveTokens: (t) => { saved.tokens = t; log('[token] erhalten: access=' + t.access_token.slice(0, 4) + '…, refresh=' + (t.refresh_token || '').slice(0, 4) + '…, expires_in=' + t.expires_in + ', scope=' + t.scope); },
  saveCodeVerifier: (v) => { verifier = v; },
  codeVerifier: () => verifier,
  async redirectToAuthorization(url) {
    log('[authorize]', url.origin + url.pathname, 'code_challenge_method=' + url.searchParams.get('code_challenge_method'), 'resource=' + url.searchParams.get('resource'), 'scope=' + url.searchParams.get('scope'));
    const r = await fetch(url, { redirect: 'manual' });
    const loc = new URL(r.headers.get('location'), BASE);
    log('[authorize] ->', r.status, loc.pathname, loc.search.slice(0,200));
    const id = loc.searchParams.get('request');
    const h = { Authorization: 'Bearer ' + SESSION, 'Content-Type': 'application/json' };
    const c = await (await fetch(`${BASE}/api/v1/auth/oauth/requests/${id}`, { headers: h })).json();
    if (!c.scopes) { log('[consent] unerwartet', JSON.stringify(c)); throw new Error('consent'); }
    log('[consent] Client:', c.client_name, '| angebotene Rechte:', c.scopes.map(s => s.name).join(', '));
    const d = await (await fetch(`${BASE}/api/v1/auth/oauth/requests/${id}/decision`, { method: 'POST', headers: h, body: JSON.stringify({ approve: true, tenant_id: TENANT, scopes: c.scopes.map(s => s.name) }) })).json();
    code = new URL(d.redirect_to).searchParams.get('code');
    log('[consent] Nutzer hat erlaubt (Mandant ' + TENANT + '), Code erhalten (' + code.length + ' Zeichen)');
  },
};
const make = () => new Client({ name: 'sdk-testclient', version: '1.0.0' }, { capabilities: {} });
const t1 = new StreamableHTTPClientTransport(new URL(BASE + '/mcp'), { authProvider: provider });
let c1 = make();
try { await c1.connect(t1); } catch (e) { log('[connect #1]', e.constructor.name, '(erwartet: Autorisierung nötig)'); }
await t1.finishAuth(code);
const t2 = new StreamableHTTPClientTransport(new URL(BASE + '/mcp'), { authProvider: provider });
const c = make(); await c.connect(t2);
log('[initialize] Server:', JSON.stringify(c.getServerVersion()));
const tools = (await c.listTools()).tools; log('[tools/list]', tools.map(t => t.name).join(', '));
const call = async (name, args) => { const r = await c.callTool({ name, arguments: args }); log(`[${name}]`, r.isError ? 'FEHLER' : 'ok', JSON.stringify(r.content[0].text).slice(0, 420)); return r; };
const s = await call('dms_search', { query: '' });
let docs = []; try { docs = JSON.parse(s.content[0].text).items || []; } catch {}
if (docs[0]) {
  const id = docs[0].id;
  await call('dms_get_document', { document_id: id });
  await call('dms_get_document_text', { document_id: id });
  await call('dms_suggest', { document_id: id, kind: 'note', value: { body: 'Per MCP vorgeschlagen' }, reason: 'Clientlauf' });
  await call('dms_suggest', { document_id: id, kind: 'amount', value: { field: 'betrag', amount: '119.00' }, reason: 'Clientlauf' });
}
await call('dms_list_inbox', {});
log('[ergebnis] Dokumente gefunden:', docs.length);
await c.close();
