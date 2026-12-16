// Tests for the recorder's note-taking, on pages served from memory. Run: node priv/driver/record.test.mjs
import assert from 'node:assert/strict';
import { chromium } from 'playwright-core';
import { instrument } from './record.mjs';

const pages = {
  '/shop': `<title>Shop</title><h1>Catalog</h1>
    <a href="/shop/item/teapot">Teapot</a> <a href="/shop/item/mug">Mug</a>
    <a href="/shop/cart"><span>Cart (0)</span></a>
    <p onclick="document.title='added'" id="add">Add to Cart</p>
    <button>Remove</button> <button>Remove</button>
    <div id="bare" style="width:30px;height:30px;background:#ccc"></div>
    <label>Search <input type="search" name="q"></label>
    <label>Notes <textarea></textarea></label>
    <label>Size <select><option>Small</option><option>Large</option></select></label>
    <label><input type="checkbox" id="gift"> Gift wrap</label>
    <iframe title="Offers" srcdoc="<button onclick=&quot;this.textContent='Declined'&quot;>Decline</button>"></iframe>
    <iframe srcdoc="<button>Nameless frame</button>"></iframe>`,
  '/shop/item/teapot': `<title>Teapot</title><h1>Teapot</h1><a href="/shop">Back to catalog</a>`,
  '/shop/cart': `<title>Cart</title><h1>Cart</h1><a href="/shop">Back to catalog</a>`,
};

const browser = await chromium.launch({ executablePath: process.env.APERTURE_CHROME || '/usr/bin/google-chrome-stable', headless: true });
const context = await browser.newContext();
await context.route('http://rec.test/**', (route) => {
  const body = pages[new URL(route.request().url()).pathname];
  return body ? route.fulfill({ contentType: 'text/html', body }) : route.fulfill({ status: 404, body: 'no' });
});
const events = [];
const recording = await instrument(context, (e) => events.push(e));
const page = await context.newPage();
await page.goto('http://rec.test/shop');

// Does one thing as a person would, and returns what was noted for it.
const noted = async (act) => {
  const before = events.length;
  await act();
  for (let i = 0; i < 100 && events.length === before; i++) await page.waitForTimeout(50);
  await recording.settled();
  assert.equal(events.length, before + 1, 'exactly one thing is noted for one thing done');
  return events.at(-1);
};

let passed = 0;
const test = async (name, fn) => {
  await fn();
  passed++;
  console.log('ok ' + name);
};

await test('a link is noted by role and name, and the click still happens', async () => {
  const e = await noted(() => page.getByRole('link', { name: 'Teapot' }).click());
  assert.deepEqual({ kind: e.kind, role: e.role, name: e.name }, { kind: 'click', role: 'link', name: 'Teapot' });
  assert.equal(e.url, 'http://rec.test/shop');
  assert.equal(e.after, 'http://rec.test/shop/item/teapot');
  assert.equal(page.url(), 'http://rec.test/shop/item/teapot');
});

await test('recording goes on after the page changes', async () => {
  const e = await noted(() => page.getByRole('link', { name: 'Back to catalog' }).click());
  assert.equal(e.name, 'Back to catalog');
  assert.equal(e.after, 'http://rec.test/shop');
});

await test('a click inside a link is noted as the link', async () => {
  const e = await noted(() => page.getByText('Cart (0)').click());
  assert.deepEqual({ role: e.role, name: e.name }, { role: 'link', name: 'Cart (0)' });
  await page.goto('http://rec.test/shop');
});

await test('a thing with no role is noted by its text, and its own handler still runs', async () => {
  const e = await noted(() => page.locator('#add').click());
  assert.equal(e.text, 'Add to Cart');
  assert.equal(e.role, undefined);
  assert.equal(await page.title(), 'added');
});

await test('two elements with one name are not usable, and the note says why', async () => {
  const e = await noted(() => page.getByRole('button', { name: 'Remove' }).first().click());
  assert.match(e.problem, /2 elements are a button named "Remove"/);
  assert.equal(e.role, undefined);
});

await test('a thing with neither a name nor text of its own is not usable', async () => {
  const e = await noted(() => page.locator('#bare').click());
  assert.match(e.problem, /no role and name/);
});

await test('typing is noted as the field, never as what was typed', async () => {
  const e = await noted(async () => {
    await page.getByRole('searchbox', { name: 'Search' }).fill('a secret');
    await page.getByRole('searchbox', { name: 'Search' }).blur();
  });
  assert.deepEqual({ kind: e.kind, role: e.role, name: e.name }, { kind: 'fill', role: 'searchbox', name: 'Search' });
  assert.ok(!JSON.stringify(events).includes('a secret'));
  const t = await noted(async () => {
    await page.getByRole('textbox', { name: 'Notes' }).fill('more');
    await page.getByRole('textbox', { name: 'Notes' }).blur();
  });
  assert.deepEqual({ kind: t.kind, role: t.role, name: t.name }, { kind: 'fill', role: 'textbox', name: 'Notes' });
});

await test('a dropdown is noted with its options', async () => {
  const e = await noted(() => page.getByRole('combobox', { name: 'Size' }).selectOption('Large'));
  assert.deepEqual({ kind: e.kind, role: e.role, name: e.name }, { kind: 'select', role: 'combobox', name: 'Size' });
  assert.deepEqual(e.options, ['Small', 'Large']);
});

await test('a checkbox is noted once, and ends up ticked', async () => {
  const e = await noted(() => page.getByText('Gift wrap').click());
  assert.deepEqual({ kind: e.kind, role: e.role, name: e.name }, { kind: 'click', role: 'checkbox', name: 'Gift wrap' });
  assert.equal(await page.locator('#gift').isChecked(), true);
});

await test('a thing in a titled frame is noted with the frame', async () => {
  const e = await noted(() => page.frameLocator('iframe[title="Offers"]').getByRole('button', { name: 'Decline' }).click());
  assert.deepEqual({ role: e.role, name: e.name, frame: e.frame }, { role: 'button', name: 'Decline', frame: 'Offers' });
  assert.equal(await page.frameLocator('iframe[title="Offers"]').getByRole('button').textContent(), 'Declined');
});

await test('a thing in a frame with no title is not usable', async () => {
  const e = await noted(() => page.frameLocator('iframe:not([title])').getByRole('button').click());
  assert.match(e.problem, /frame that has no title/);
});

await browser.close();
console.log(`ALL ${passed} PASS`);
