// The driver: a Playwright browser that does what it is told, one JSON line in, one JSON line out.
// It holds no policy. STDOUT carries only protocol lines; anything else goes to STDERR.
import { chromium } from 'playwright-core';
import readline from 'node:readline';

const executablePath = process.env.APERTURE_CHROME || '/usr/bin/google-chrome-stable';
const browser = await chromium.launch({ executablePath, headless: true });
const page = await (await browser.newContext()).newPage();

const observe = async () => ({ url: page.url(), aria: await page.locator('body').ariaSnapshot() });

const ops = {
  async goto({ url }) { await page.goto(url, { waitUntil: 'domcontentloaded' }); },
  async observe() {},
  async click({ role, name, name_re }) {
    if (!role || !(name || name_re)) throw new Error('click needs a role and a name');
    const loc = page.getByRole(role, name_re ? { name: new RegExp(name_re) } : { name, exact: true });
    const n = await loc.count();
    if (n !== 1) throw new Error(`expected exactly one ${role} named ${JSON.stringify(name ?? name_re)}, found ${n}`);
    await loc.click({ timeout: 5000 });
    await page.waitForLoadState('domcontentloaded');
  },
};

const rl = readline.createInterface({ input: process.stdin });
rl.on('line', async (line) => {
  let id = null;
  try {
    const cmd = JSON.parse(line);
    id = cmd.id;
    if (!Object.hasOwn(ops, cmd.op)) throw new Error('unknown op: ' + cmd.op);
    await ops[cmd.op](cmd);
    process.stdout.write(JSON.stringify({ id, ok: true, ...(await observe()) }) + '\n');
  } catch (e) {
    process.stdout.write(JSON.stringify({ id, ok: false, error: String(e?.message || e) }) + '\n');
  }
});
rl.on('close', async () => { await browser.close().catch(() => {}); process.exit(0); });
