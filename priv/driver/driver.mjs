// The driver: a Playwright browser that does what it is told, one JSON line in, one JSON line out.
// It holds no policy. STDOUT carries only protocol lines; anything else goes to STDERR.
import { chromium } from 'playwright-core';
import readline from 'node:readline';

const executablePath = process.env.APERTURE_CHROME || '/usr/bin/google-chrome-stable';
const browser = await chromium.launch({ executablePath, headless: true });
const page = await (await browser.newContext()).newPage();

const observe = async () => ({ url: page.url(), aria: await page.locator('body').ariaSnapshot() });
const by = (base, { role, name, name_re }) => {
  if (!role || !(name || name_re)) throw new Error('an element needs a role and a name');
  return base.getByRole(role, name_re ? { name: new RegExp(name_re) } : { name, exact: true });
};
// With `within`, the element is looked for only inside that container.
const find = (cmd) => by(cmd.within ? by(page, cmd.within) : page, cmd);
// Exactly one element, or an error. Waits a little for it to appear; more than one fails at once.
const one = async (cmd) => {
  const loc = find(cmd);
  const deadline = Date.now() + (cmd.wait_ms ?? 3000);
  for (;;) {
    const n = await loc.count();
    if (n === 1) return loc;
    if (n > 1 || Date.now() > deadline) throw new Error(`expected exactly one ${cmd.role} named ${JSON.stringify(cmd.name ?? cmd.name_re)}, found ${n}`);
    await page.waitForTimeout(100);
  }
};

const ops = {
  async goto({ url }) { await page.goto(url, { waitUntil: 'domcontentloaded' }); },
  async observe() {},
  async count(cmd) { return { count: await find(cmd).count() }; },
  async click(cmd) {
    await (await one(cmd)).click({ timeout: 5000 });
    await page.waitForLoadState('domcontentloaded');
  },
  async fill(cmd) {
    if (typeof cmd.value !== 'string') throw new Error('fill needs a string value');
    await (await one(cmd)).fill(cmd.value, { timeout: 5000 });
  },
};

const rl = readline.createInterface({ input: process.stdin });
let queue = Promise.resolve();
rl.on('line', (line) => { queue = queue.then(() => handle(line)); });
async function handle(line) {
  let id = null;
  try {
    const cmd = JSON.parse(line);
    id = cmd.id;
    if (!Object.hasOwn(ops, cmd.op)) throw new Error('unknown op: ' + cmd.op);
    const extra = (await ops[cmd.op](cmd)) ?? {};
    process.stdout.write(JSON.stringify({ id, ok: true, ...(await observe()), ...extra }) + '\n');
  } catch (e) {
    process.stdout.write(JSON.stringify({ id, ok: false, error: String(e?.message || e) }) + '\n');
  }
}
rl.on('close', async () => { await queue; await browser.close().catch(() => {}); process.exit(0); });
