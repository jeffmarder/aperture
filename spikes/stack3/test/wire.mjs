// Wire check with a plain HTTP client: does the tool list follow the page state, is a withheld tool
// uncallable, does the server announce the change, and is the unmapped "Place Order" out of reach?
const BASE = process.env.APERTURE_URL || 'http://127.0.0.1:4747';
const VERSION = process.env.MCP_VERSION || '2025-06-18';
let session = null, nextId = 1, failures = 0;
const check = (name, ok, detail = '') => { console.log((ok ? 'PASS ' : 'FAIL ') + name + (detail ? '  ' + detail : '')); if (!ok) failures++; };

async function rpc(method, params, notify = false) {
  const headers = { 'content-type': 'application/json', accept: 'application/json, text/event-stream', 'mcp-protocol-version': VERSION };
  if (session) headers['mcp-session-id'] = session;
  const body = { jsonrpc: '2.0', method, ...(params ? { params } : {}), ...(notify ? {} : { id: nextId++ }) };
  const r = await fetch(BASE + '/mcp', { method: 'POST', headers, body: JSON.stringify(body) });
  session = r.headers.get('mcp-session-id') || session;
  const text = await r.text();
  if (notify || !text) return { status: r.status };
  const json = (r.headers.get('content-type') || '').includes('event-stream')
    ? JSON.parse(text.split('\n').filter((l) => l.startsWith('data:')).pop().slice(5))
    : JSON.parse(text);
  return json;
}
const names = async () => (await rpc('tools/list')).result.tools.map((t) => t.name).sort();
const call = (name, args = {}) => rpc('tools/call', { name, arguments: args });
const failed = (r) => Boolean(r.error || r.result?.isError);

await fetch(BASE + '/shop/_reset', { method: 'POST' });
const init = await rpc('initialize', { protocolVersion: VERSION, capabilities: {}, clientInfo: { name: 'wire-check', version: '0' } });
console.log('negotiated', init.result?.protocolVersion, JSON.stringify(init.result?.capabilities));
check('server declares tools.listChanged', init.result?.capabilities?.tools?.listChanged === true);
await rpc('notifications/initialized', undefined, true);

// the standalone stream the server pushes notifications on
const seen = [];
const ac = new AbortController();
fetch(BASE + '/mcp', { headers: { accept: 'text/event-stream', 'mcp-session-id': session, 'mcp-protocol-version': VERSION }, signal: ac.signal })
  .then(async (r) => { const dec = new TextDecoder(); for await (const chunk of r.body) seen.push(dec.decode(chunk)); }).catch(() => {});
await new Promise((r) => setTimeout(r, 300));

const t0 = await names();
check('catalog exposes only its affordances', JSON.stringify(t0) === JSON.stringify(['look', 'open_cart', 'open_item']), t0.join(','));
const early = await call('add_to_cart');
check('add_to_cart is uncallable in the catalog', failed(early), JSON.stringify(early.error || early.result).slice(0, 120));
const opened = await call('open_item', { name: 'Oat Milk, 12-pack' });
check('open_item works', !failed(opened), JSON.stringify(opened.error || '').slice(0, 200));
const t1 = await names();
check('item page exposes add_to_cart', t1.includes('add_to_cart') && !t1.includes('open_item'), t1.join(','));
await new Promise((r) => setTimeout(r, 300));
check('server sent notifications/tools/list_changed', seen.join('').includes('notifications/tools/list_changed'), JSON.stringify(seen.join('').slice(0, 160)));
check('add_to_cart works on the item page', !failed(await call('add_to_cart')));
check('open_cart works', !failed(await call('open_cart')));
const t2 = await names();
check('cart exposes only back_to_catalog', JSON.stringify(t2) === JSON.stringify(['back_to_catalog', 'look']), t2.join(','));
for (const bad of ['place_order', 'click', 'goto']) check(`${bad} does not exist`, failed(await call(bad, { name: 'Place Order', url: BASE + '/shop/order' })));
const look = await call('look');
check('look shows the page', (look.result?.content?.[0]?.text || '').includes('Place Order'));
const dbg = await (await fetch(BASE + '/shop/_debug')).json();
check('one item in the cart, no order placed', dbg.cart.length === 1 && dbg.ordered === false, JSON.stringify(dbg));
ac.abort();
console.log(failures ? `${failures} FAILED` : 'ALL PASSED');
process.exit(failures ? 1 : 0);
