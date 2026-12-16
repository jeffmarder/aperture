// The recorder: for a map's author. A browser the author drives by hand, which notes each thing
// they click, type into or choose from, as a map would find it: by role and accessible name, or
// by exact visible text where there is no role. It never notes what was typed. The agent has
// nothing like this and cannot reach it.
//
//   node record.mjs URL      prints {start, events} as one line of JSON when the window is closed
import { chromium } from 'playwright-core';
import { realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

// Runs in every page and frame. A click is stopped, noted, and then made again as a real click,
// so that the element is still there to be read when it is noted.
const inPage = () => {
  if (window.__apertureRecording) return;
  window.__apertureRecording = true;
  let n = 0;
  const mark = (el) => {
    const id = `${++n}-${Math.random().toString(36).slice(2, 8)}`;
    el.setAttribute('data-aperture-rec', id);
    return id;
  };
  const typed = (el) =>
    el.tagName === 'TEXTAREA' ||
    (el.tagName === 'INPUT' && !['checkbox', 'radio', 'button', 'submit', 'reset', 'image', 'file'].includes(el.type));

  document.addEventListener(
    'click',
    (e) => {
      let el = (e.target.closest && e.target.closest('a,button,input,select,textarea,summary,option,[role]')) || e.target;
      // A label stands for its field.
      const label = e.target.closest && e.target.closest('label');
      if (label && label.control && !label.contains(el.closest('a,button'))) el = label.control;
      if (el.hasAttribute('data-aperture-pass')) {
        el.removeAttribute('data-aperture-pass');
        el.removeAttribute('data-aperture-rec');
        return;
      }
      // Fields and dropdowns are noted when their value changes, not when they are clicked into.
      if (typed(el) || el.tagName === 'SELECT' || el.tagName === 'OPTION') return;
      e.preventDefault();
      e.stopImmediatePropagation();
      window.__apertureRecord('click', mark(el), null);
    },
    true,
  );

  document.addEventListener(
    'change',
    (e) => {
      const el = e.target;
      if (el.tagName === 'SELECT') {
        const options = [...el.options].map((o) => o.label.trim()).filter(Boolean);
        window.__apertureRecord('select', mark(el), options);
      } else if (typed(el)) {
        window.__apertureRecord('fill', mark(el), null);
      }
    },
    true,
  );
};

// The first line of an element's own accessibility snapshot: its role and, if it has one, its name.
const roleAndName = async (loc) => {
  const snap = await loc.ariaSnapshot({ timeout: 2000 }).catch(() => '');
  const m = /^- ([a-z]+)(?: ("(?:[^"\\]|\\.)*"))?/.exec(snap.split('\n')[0] || '');
  if (!m) return {};
  let name = null;
  try {
    name = m[2] ? JSON.parse(m[2]) : null;
  } catch {
    name = null;
  }
  return { role: m[1], name };
};

// How a map can find this element: {role, name}, or {text}, each matching exactly one element on
// the page. Otherwise {problem}, with what was seen.
const describe = async (frame, loc) => {
  const { role, name } = await roleAndName(loc);
  let found = 0;
  if (role && name) {
    found = await frame.getByRole(role, { name, exact: true }).count().catch(() => 0);
    if (found === 1) return { role, name };
  }
  const text = ((await loc.innerText({ timeout: 2000 }).catch(() => '')) || '').trim();
  if (text && text.length <= 80 && !text.includes('\n')) {
    if ((await frame.getByText(text, { exact: true }).count().catch(() => 0)) === 1) return { text, seen_role: role ?? null };
  }
  const problem =
    role && name
      ? `${found} elements are a ${role} named ${JSON.stringify(name)}; a map needs exactly one`
      : 'it has no role and name, and no short text of its own that is on the page once';
  return { problem, seen_role: role ?? null, seen_name: name ?? null, seen_text: text.slice(0, 80) };
};

/** Notes what is done in this browser context. `onEvent` is called once for each thing, in order. */
export async function instrument(context, onEvent) {
  let queue = Promise.resolve();

  const handle = async (page, frame, kind, id, options) => {
    const loc = frame.locator(`[data-aperture-rec="${id}"]`);
    const url = page.url();
    const event = { kind, url, ...(await describe(frame, loc)) };
    if (frame !== page.mainFrame()) {
      const title = await (await frame.frameElement()).getAttribute('title').catch(() => null);
      event.frame = title;
      if (!title) event.problem = 'it is in a frame that has no title, so a map cannot name the frame';
    }
    if (options) event.options = options;

    if (kind === 'click') {
      // Let the click happen now, as a real one.
      await loc.evaluate((el) => el.setAttribute('data-aperture-pass', '')).catch(() => {});
      await loc.click({ timeout: 5000 }).catch((e) => (event.click_failed = String(e.message || e).split('\n')[0]));
      await page.waitForLoadState('domcontentloaded').catch(() => {});
      await page.waitForTimeout(400).catch(() => {});
      event.after = page.isClosed() ? null : page.url();
    } else {
      await loc.evaluate((el) => el.removeAttribute('data-aperture-rec')).catch(() => {});
    }
    onEvent(event);
  };

  await context.exposeBinding('__apertureRecord', ({ page, frame }, kind, id, options) => {
    queue = queue.then(() => handle(page, frame, kind, id, options)).catch((e) => onEvent({ kind: 'error', problem: String(e.message || e) }));
  });
  await context.addInitScript(inPage);
  return { settled: () => queue };
}

const say = (e) => {
  const what = e.problem ? `NOT usable (${e.problem})` : e.text ? `text ${JSON.stringify(e.text)}` : `${e.role} ${JSON.stringify(e.name)}`;
  console.error(`recorded: ${e.kind} ${what} on ${new URL(e.url).pathname}`);
};

// Run as a command, not imported. The broker's build reaches this file through a link, so the
// two paths are compared as the files they really are.
const asCommand = (() => {
  try {
    return import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href;
  } catch {
    return false;
  }
})();

if (asCommand) {
  const start = process.argv[2];
  if (!start) {
    console.error('usage: node record.mjs URL');
    process.exit(2);
  }
  const events = [];
  let browser = null;
  let recording = null;
  let done = false;
  // However the recording ends, what was noted so far is printed, once.
  const finish = async () => {
    if (done) return;
    done = true;
    await recording?.settled().catch(() => {});
    process.stdout.write(JSON.stringify({ start, events }) + '\n');
    await browser?.close().catch(() => {});
    process.exit(0);
  };
  // Stopping the command from the terminal ends the recording too.
  process.on('SIGINT', finish);
  process.on('SIGTERM', finish);

  const executablePath = process.env.APERTURE_CHROME || '/usr/bin/google-chrome-stable';
  // Headless only for trying the command where there is no screen; an author needs the window.
  browser = await chromium.launch({ executablePath, headless: process.env.APERTURE_RECORD_HEADLESS === '1' });
  const context = await browser.newContext({ viewport: null });
  recording = await instrument(context, (e) => {
    events.push(e);
    say(e);
  });
  const page = await context.newPage();
  await page.goto(start, { waitUntil: 'domcontentloaded' });
  console.error('Recording. Click through what the agent should be able to do, then close the window.');

  context.on('page', (p) => p.on('close', () => context.pages().length === 0 && finish()));
  page.on('close', () => context.pages().length === 0 && finish());
  browser.on('disconnected', finish);
}
