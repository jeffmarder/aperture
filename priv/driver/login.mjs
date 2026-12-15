// Signing in: drives a login form, in one step or several, and returns the browser storage that
// results (cookies and local storage). Adapted from Prism's login broker (see docs/lineage.md).
//
// The credential is used only in the two fill calls below. It is never returned, logged or put in
// an error: every failure here is one of a fixed set of messages, because Playwright's own errors
// can quote the value that was being typed.
import { pickFields } from './fields.mjs';

const MAX_STEPS = 6;

// Tags each visible input and button with a selector and describes it. Never reads an input's value.
export function scrape(page) {
  return page.evaluate(() => {
    const out = [];
    let i = 0;
    for (const el of document.querySelectorAll('input, button, [role="button"], [type="submit"]')) {
      const r = el.getBoundingClientRect();
      if (r.width === 0 || r.height === 0) continue;
      el.setAttribute('data-aperture-login', String(i));
      const tag = el.tagName.toLowerCase() === 'input' ? 'input' : 'button';
      const label = el.id ? document.querySelector('label[for="' + CSS.escape(el.id) + '"]')?.innerText ?? '' : '';
      out.push({
        tag, type: (el.getAttribute('type') || '').toLowerCase(), name: el.name || '', id: el.id || '',
        autocomplete: (el.getAttribute('autocomplete') || '').toLowerCase(),
        placeholder: el.getAttribute('placeholder') || '', ariaLabel: el.getAttribute('aria-label') || '',
        label, text: (tag === 'button' ? el.innerText || '' : '').trim().slice(0, 60),
        selector: '[data-aperture-login="' + i + '"]',
      });
      i += 1;
    }
    return out;
  });
}

const onLoginForm = async (page) => (await scrape(page)).some((e) => e.tag === 'input' && e.type === 'password');
const fail = (error) => ({ ok: false, error });

// Signs in on a page of a context made for this and nothing else. Returns {ok, session} or {ok: false, error}.
export async function signIn(context, { url, username, password }) {
  const page = await context.newPage();
  try {
    await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 30000 });
  } catch {
    return fail('the login page did not load');
  }
  let filledUser = false;
  let filledPass = false;
  for (let step = 0; step < MAX_STEPS; step++) {
    await page.waitForTimeout(600);
    const fields = pickFields(await scrape(page).catch(() => []));
    let acted = false;
    try {
      if (fields.username && !filledUser) { await page.fill(fields.username.selector, username, { timeout: 5000 }); filledUser = true; acted = true; }
      if (fields.password && !filledPass) { await page.fill(fields.password.selector, password, { timeout: 5000 }); filledPass = true; acted = true; }
    } catch {
      return fail('a login field could not be filled');
    }
    if (!acted) break;
    if (!fields.submit) return fail('no button to submit the login form was found');
    try {
      await Promise.all([
        page.waitForLoadState('networkidle', { timeout: 15000 }).catch(() => {}),
        page.click(fields.submit.selector, { timeout: 5000 }),
      ]);
    } catch {
      return fail('the login form could not be submitted');
    }
    if (filledUser && filledPass && !(await onLoginForm(page).catch(() => true))) break;
  }
  if (!filledPass) return fail('no password field was found: the login form was not recognised');
  if (await onLoginForm(page).catch(() => true)) return fail('still on a login form: wrong credentials, or a step this cannot do');
  return { ok: true, session: await context.storageState() };
}
