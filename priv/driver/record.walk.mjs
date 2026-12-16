// For the tests: records a walk through a site with nobody at the keyboard. The steps are done
// as real clicks in a headless browser, and what the recorder noted is printed as it would be
// when an author closes the window.
//
//   node record.walk.mjs URL '[{"role":"link","name":"Teapot"},{"text":"Add to Cart"}]'
import { chromium } from 'playwright-core';
import { instrument } from './record.mjs';

const [start, stepsJson] = process.argv.slice(2);
const steps = JSON.parse(stepsJson);
const browser = await chromium.launch({ executablePath: process.env.APERTURE_CHROME || '/usr/bin/google-chrome-stable', headless: true });
const context = await browser.newContext();
const events = [];
const recording = await instrument(context, (e) => events.push(e));
const page = await context.newPage();
await page.goto(start, { waitUntil: 'domcontentloaded' });

for (const step of steps) {
  const before = events.length;
  const loc = step.text ? page.getByText(step.text, { exact: true }) : page.getByRole(step.role, { name: step.name, exact: true });
  await loc.click({ timeout: 5000 });
  for (let i = 0; i < 100 && events.length === before; i++) await page.waitForTimeout(50);
  await recording.settled();
}

process.stdout.write(JSON.stringify({ start, events }) + '\n');
await browser.close();
