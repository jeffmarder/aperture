// The driver: a Playwright browser that does what it is told, one JSON line in, one JSON line out.
// It holds no policy. STDOUT carries only protocol lines; anything else goes to STDERR.
import { chromium } from 'playwright-core';
import readline from 'node:readline';
import { signIn } from './login.mjs';
import { makeScreencast } from './screencast.mjs';

const executablePath = process.env.APERTURE_CHROME || '/usr/bin/google-chrome-stable';
const browser = await chromium.launch({ executablePath, headless: true });
let context = await browser.newContext();
let page = await context.newPage();
// The broker says where frames go; without that there is no screencast.
const screencast = process.env.APERTURE_FRAMES_DIR ? makeScreencast(process.env.APERTURE_FRAMES_DIR) : null;
await screencast?.follow(page).catch((e) => console.error('screencast: ' + e.message));

// Where to look: the page, or the one iframe with this title. null when there is no such frame.
const root = async (frame) => {
  if (!frame) return page;
  const frames = page.getByTitle(frame, { exact: true }).and(page.locator('iframe'));
  const n = await frames.count();
  if (n > 1) throw new Error(`expected exactly one frame titled ${JSON.stringify(frame)}, found ${n}`);
  return n === 1 ? frames.contentFrame() : null;
};
// With `enabled`, an element that is disabled is not there.
const by = (base, { role, name, name_re, text, enabled }) => {
  if (text) return base.getByText(text, { exact: true });
  if (!role || !(name || name_re)) throw new Error('an element needs a role and a name, or a text');
  return base.getByRole(role, { ...(name_re ? { name: new RegExp(name_re) } : { name, exact: true }), ...(enabled ? { disabled: false } : {}) });
};
// With `within`, the element is looked for only inside that container. null when its frame is missing.
const find = async (cmd) => {
  const base = await root((cmd.within ?? cmd).frame);
  if (!base) return null;
  return cmd.within ? by(by(base, cmd.within), cmd) : by(base, cmd);
};
// Exactly one element, or an error. Waits a little for it to appear; more than one fails at once.
const one = async (cmd) => {
  const deadline = Date.now() + (cmd.wait_ms ?? 3000);
  for (;;) {
    const loc = await find(cmd);
    const n = loc ? await loc.count() : 0;
    if (n === 1) return loc;
    if (n > 1 || Date.now() > deadline) throw new Error(`expected exactly one ${cmd.text ? 'element with the text' : cmd.role + ' named'} ${JSON.stringify(cmd.text ?? cmd.name ?? cmd.name_re)}, found ${n}`);
    await page.waitForTimeout(100);
  }
};
const snapshot = (base) => base.locator('body').ariaSnapshot({ timeout: 3000 });
// The page, and under it each named frame that is there.
const observe = async (frames = []) => {
  let aria = await snapshot(page);
  for (const title of frames) {
    const frame = await root(title).catch(() => null);
    if (!frame) continue;
    const inner = await snapshot(frame).catch(() => null);
    if (inner !== null) aria += `\n- frame ${JSON.stringify(title)}:\n` + inner.split('\n').map((l) => '  ' + l).join('\n');
  }
  return { url: page.url(), aria };
};

const ops = {
  async goto({ url }) { await page.goto(url, { waitUntil: 'domcontentloaded' }); },
  async observe() {},
  // For a map's author: the titles of the page's frames.
  async frames() {
    return { titles: (await page.locator('iframe').evaluateAll((els) => els.map((e) => e.title))).filter(Boolean) };
  },
  // Signs in, in a context of its own, and starts the session's context again with the storage
  // that results. The page the agent works on never shows the login form.
  async login({ url, username, password }) {
    const scratch = await browser.newContext();
    let result;
    try {
      result = await signIn(scratch, { url, username, password });
    } finally {
      await scratch.close().catch(() => {});
    }
    if (!result.ok) throw new Error(result.error);
    await context.close().catch(() => {});
    context = await browser.newContext({ storageState: result.session });
    page = await context.newPage();
    await screencast?.follow(page).catch((e) => console.error('screencast: ' + e.message));
  },
  async count(cmd) {
    const loc = await find(cmd);
    return { count: loc ? await loc.count() : 0 };
  },
  // The visible text of exactly one element. For the broker, which reads the month a calendar shows.
  async text(cmd) {
    return { text: (await (await one(cmd)).innerText({ timeout: 5000 })).replace(/\s+/g, ' ').trim() };
  },
  async click(cmd) {
    await (await one(cmd)).click({ timeout: 5000 });
    await page.waitForLoadState('domcontentloaded');
  },
  async fill(cmd) {
    if (typeof cmd.value !== 'string') throw new Error('fill needs a string value');
    const loc = await one(cmd);
    if (!cmd.date) return void (await loc.fill(cmd.value, { timeout: 5000 }));
    // A date goes only into a native date field, and the field's own limits must accept it.
    if (!(await loc.evaluate((e) => e.tagName === 'INPUT' && e.type === 'date'))) throw new Error('the field is not a native date field');
    await loc.fill(cmd.value, { timeout: 5000 });
    if (!(await loc.evaluate((e) => e.validity.valid))) {
      await loc.fill('', { timeout: 5000 });
      throw new Error('the page does not accept this date');
    }
  },
  // A native dropdown, by the option's label. Exactly one option must have it.
  async select(cmd) {
    if (typeof cmd.option !== 'string') throw new Error('select needs a string option');
    const loc = await one(cmd);
    const labels = (await loc.locator('option').allTextContents()).map((t) => t.trim());
    const n = labels.filter((t) => t === cmd.option).length;
    if (n !== 1) throw new Error(`expected exactly one option ${JSON.stringify(cmd.option)}, found ${n}`);
    await loc.selectOption({ index: labels.indexOf(cmd.option) }, { timeout: 5000 });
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
    process.stdout.write(JSON.stringify({ id, ok: true, ...(await observe(cmd.frames)), ...extra }) + '\n');
  } catch (e) {
    process.stdout.write(JSON.stringify({ id, ok: false, error: String(e?.message || e) }) + '\n');
  }
}
const shutdown = async () => { await browser.close().catch(() => {}); process.exit(0); };
rl.on('close', async () => { await queue; await shutdown(); });
// The broker has gone: there is nobody to answer.
process.stdout.on('error', shutdown);
