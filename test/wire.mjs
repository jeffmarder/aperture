// Wire check with a plain HTTP client: every action in the map is always listed, one that the current
// page does not expose is refused and audited, and an action outside the map does not exist.
import { readFileSync } from 'node:fs';
const BASE = process.env.APERTURE_URL || 'http://127.0.0.1:4747';
const SHOP = process.env.FIXTURE_URL || 'http://127.0.0.1:4748';
const VERSION = '2025-06-18';
let session = null, nextId = 1, failures = 0;
const check = (name, ok, detail = '') => { console.log((ok ? 'PASS ' : 'FAIL ') + name + (detail ? '  ' + detail : '')); if (!ok) failures++; };
async function rpc(method, params, notify = false) {
  const headers = { 'content-type': 'application/json', accept: 'application/json, text/event-stream', 'mcp-protocol-version': VERSION };
  if (session) headers['mcp-session-id'] = session;
  const r = await fetch(BASE + '/mcp', { method: 'POST', headers, body: JSON.stringify({ jsonrpc: '2.0', method, ...(params ? { params } : {}), ...(notify ? {} : { id: nextId++ }) }) });
  session = r.headers.get('mcp-session-id') || session;
  const text = await r.text();
  if (notify || !text) return {};
  return (r.headers.get('content-type') || '').includes('event-stream') ? JSON.parse(text.split('\n').filter((l) => l.startsWith('data:')).pop().slice(5)) : JSON.parse(text);
}
const names = async () => (await rpc('tools/list')).result.tools.map((t) => t.name).sort().join(',');
const call = (name, args = {}) => rpc('tools/call', { name, arguments: args });
const failed = (r) => Boolean(r.error || r.result?.isError);
const ALL = 'add_to_cart,back_to_catalog,look,open_cart,open_item';

await fetch(SHOP + '/shop/_reset', { method: 'POST' });
await rpc('initialize', { protocolVersion: VERSION, capabilities: {}, clientInfo: { name: 'wire-check', version: '0' } });
await rpc('notifications/initialized', undefined, true);
check('every mapped action is listed in the catalog', (await names()) === ALL, await names());
const early = await call('add_to_cart');
check('add_to_cart is refused in the catalog', failed(early), JSON.stringify(early.result?.content?.[0]?.text || early.error).slice(0, 90));
const last = readFileSync('.local/audit.jsonl', 'utf8').trim().split('\n').pop();
check('the refusal is in the audit log', last.includes('"refused"') && last.includes('add_to_cart'), last.slice(0, 120));
const long = await call('open_item', { name: 'x'.repeat(81) });
check('an argument the map does not allow is refused', failed(long), JSON.stringify(long.result?.content?.[0]?.text || long.error).slice(0, 90));
check('open_item works', !failed(await call('open_item', { name: 'Oat Milk, 12-pack' })));
check('the list is the same on the item page', (await names()) === ALL);
check('add_to_cart works on the item page', !failed(await call('add_to_cart')));
for (const bad of ['place_order', 'click', 'goto']) check(`${bad} does not exist`, failed(await call(bad)));
const dbg = await (await fetch(SHOP + '/shop/_debug')).json();
check('one item in the cart, no order placed', dbg.cart.length === 1 && dbg.ordered === false, JSON.stringify(dbg));
console.log(failures ? `${failures} FAILED` : 'ALL PASSED');
process.exit(failures ? 1 : 0);
