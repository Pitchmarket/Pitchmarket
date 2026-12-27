// The live / test database switch (docs/test-database.md): on this computer
// pages use the test copy, ?backend=live / ?backend=test pick one for the
// tab, and the test copy always shows its yellow bar and never reaches the
// live database.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/';
const LIVE = /ljpwxujlyqhlznasnhfk\.supabase\.co/;

async function run(name, path, fn) {
  const { page, errors, browser } = await openPage(BASE + path, { backend: null, setup: (p) => { p.liveCalls = 0; p.on('request', (r) => { if (LIVE.test(r.url())) p.liveCalls++; }); } });
  try {
    await page.waitForTimeout(1500);
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
    console.log('ok - ' + name);
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const bar = (page) => page.isVisible('#pmTestBar');

// 1. On localhost with no choice made: the test copy. It isn't set up yet,
// so the page says so and never calls the live database.
await run('localhost picks test', 'index.html', async (page) => {
  assert.ok(await bar(page), 'yellow test bar');
  assert.match(await page.textContent('#pmTestBar'), /TEST DATABASE/);
  assert.match(await page.title(), /^TEST · /);
  assert.match(await page.textContent('#configBanner'), /test database isn't set up yet/);
  assert.equal(page.liveCalls, 0, 'no calls to the live database');
});

// 2. ?backend=live: the live database, no bar, and it sticks for the tab.
await run('?backend=live sticks', 'index.html?backend=live', async (page) => {
  assert.ok(!(await bar(page)), 'no test bar');
  assert.ok(page.liveCalls > 0, 'live database used');
  assert.doesNotMatch(await page.title(), /TEST/);
  await page.goto(BASE + 'index.html');
  await page.waitForTimeout(800);
  assert.ok(!(await bar(page)), 'still live after a plain reload');
  // ...until the tab switches back.
  await page.goto(BASE + 'index.html?backend=test');
  await page.waitForTimeout(800);
  assert.ok(await bar(page), 'test again');
  // The bar's link goes back to live.
  await page.click('#pmTestBar a');
  await page.waitForLoadState('load');
  await page.waitForTimeout(800);
  assert.ok(!(await bar(page)), 'link goes back to live');
});

// 3. Admin works the same way.
await run('admin on localhost', 'admin.html', async (page) => {
  assert.ok(await bar(page), 'yellow test bar');
  assert.match(await page.textContent('#configWarning'), /test database isn't set up yet/);
  assert.equal(page.liveCalls, 0, 'no calls to the live database');
});
await run('admin ?backend=live', 'admin.html?backend=live', async (page) => {
  assert.ok(!(await bar(page)), 'no test bar');
  assert.ok(!(await page.isVisible('#configWarning')), 'no config warning');
});
console.log('PASS backend-switch');
