// The market when club prices fail to load: a message and Try again, not
// placeholders for ever. Try again then loads them.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const mk = (i, name, price, chg) => ({ id: 'bbbbbbbb-0000-0000-0000-00000000000' + i, name, league: 'epl', league_label: 'Premier League', league_order: 1, tier: 'ENG · TIER 1', price, chg, closed: false, ucl_stage: null });
let fail = true;
const { page, errors, browser } = await openPage(URL_, { routes: { teams: () => {
  if (fail) throw new Error('down');
  return [mk(1, 'Arsenal', 100, 2.4), mk(2, 'Chelsea', 90, -1.8)];
} } });
try {
  await page.waitForSelector('#tableBody .mk-error', { timeout: 8000 });
  assert.match(await page.textContent('#tableBody'), /Couldn't load club prices right now\./);
  assert.ok(await page.isVisible('#indexGrid .mk-retry'), 'the league cards say so too');
  assert.equal(await page.locator('#tableBody .pm-skel').count(), 0, 'no placeholders left');
  // Try again that fails again: the message comes back with focus on its button.
  await page.focus('#tableBody .mk-retry');
  await page.click('#tableBody .mk-retry');
  await page.waitForFunction(() => document.activeElement?.matches('#tableBody .mk-retry'), null, { timeout: 8000 });
  fail = false;
  await page.click('#tableBody .mk-retry');
  await page.waitForFunction(() => teamsLoaded, null, { timeout: 8000 });
  await page.waitForFunction(() => /Arsenal/.test(document.getElementById('tableBody').textContent), null, { timeout: 8000 });
  assert.equal(await page.locator('.mk-error').count(), 0);
  // The browser logs the failed request; nothing else may go wrong.
  assert.deepEqual(errors.filter((e) => !/status of 500/.test(e)), []);
  console.log('PASS market-error');
} finally { await browser.close(); }

// The database library itself fails to load: the same message, not
// placeholders for ever, and no crash.
{
  const { page, errors, browser } = await openPage(URL_, { setup: (p) => p.route(/cdn\.jsdelivr\.net/, (r) => r.abort()) });
  try {
    await page.waitForSelector('#tableBody .mk-error', { timeout: 8000 });
    assert.match(await page.textContent('#tableBody'), /Couldn't connect to PitchMarket right now\./);
    assert.ok(await page.isVisible('#indexGrid .mk-retry'));
    await page.waitForTimeout(500);
    assert.deepEqual(errors.filter((e) => !/ERR_FAILED|Failed to load resource/.test(e)), [], 'page errors');
    console.log('PASS market-error: library blocked');
  } finally { await browser.close(); }
}
