// With the service worker in control, every page on the site still opens:
// the home page and admin.html, by link and by reload.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/';
const { page, errors, browser } = await openPage(BASE + 'index.html', { routes: { teams: () => [] } });
try {
  await page.waitForFunction(() => navigator.serviceWorker && navigator.serviceWorker.controller, null, { timeout: 15000 });
  for (const path of ['admin.html', 'index.html', 'admin.html']) {
    const res = await page.goto(BASE + path);
    assert.ok(res && res.ok(), path + ' opens with the service worker in control');
    assert.ok(await page.evaluate(() => !!navigator.serviceWorker.controller), path + ' is served through the worker');
  }
  await page.reload();
  assert.match(await page.title(), /admin/i);
  assert.deepEqual(errors.filter(e => !/Failed to load resource/.test(e)), []);
  console.log('ok');
} finally { await browser.close(); }
