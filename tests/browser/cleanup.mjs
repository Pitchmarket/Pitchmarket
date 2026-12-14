// Site clean-up: real figures instead of typed-in ones, knocked-out clubs
// off the ticker, the expired reset-link message, and no sideways scroll at
// 320 px before the charts have drawn.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const t = (id, name, league, price, chg, over = {}) => ({ id, name, league, league_label: league.toUpperCase(), tier: 'T',
  price, chg, league_order: 1, closed: false, ucl_stage: null, ...over });
const TEAMS = [
  t(1, 'Alpha Town', 'epl', 100, 2),
  t(2, 'Beta City', 'epl', 80, -4),
  t(3, 'Gamma FC', 'laliga', 50, 3),
  t(4, 'Open Europa', 'championsleague', 120, 10, { ucl_stage: 'quarters' }),
  t(5, 'Knocked Outers', 'championsleague', 0, -100, { closed: true, ucl_stage: 'out' }),
];
const text = (page, sel) => page.$eval(sel, (el) => el.textContent.replace(/\s+/g, ' ').trim());

async function run(name, opts, fn) {
  const { page, errors, browser } = await openPage(opts.url || URL_, opts);
  try {
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
    console.log('ok -', name);
  } catch (e) {
    console.log('not ok -', name); throw e;
  } finally { await browser.close(); }
}

await run('live figures replace typed-in numbers', { routes: { teams: () => TEAMS,
  site_settings: () => [{ key: 'hero', value: { eyebrow: 'E', line1: 'a', line2: 'b', line3: 'c', subhead: 's',
    stat1_n: '82', stat1_l: 'Listed clubs & teams', stat2_n: '9', stat2_l: 'Markets covered', stat3_n: '2,000', stat3_l: 'Starting coins' } }] } }, async (page) => {
  await page.waitForFunction(() => document.getElementById('heroStat2N').textContent === '4', null, { timeout: 8000 });
  assert.equal(await text(page, '#heroStat1N'), '82');           // typed-in stat 1 stays as saved
  assert.equal(await text(page, '[data-live="EQ2"]'), '3');
  assert.equal(await text(page, '[data-live="EQ1"]'), '±3.0%');  // (2+4+3)/3
  assert.equal(await text(page, '[data-live="CL2"]'), '1');      // the knocked-out club doesn't count
  assert.equal(await text(page, '[data-live="CL1"]'), '±10.0%');
  assert.equal(await text(page, '[data-live-l="CL2"]'), 'Clubs still in');
  const body = await page.textContent('body');
  for (const fake of ['2,140', 'Federations listed', '±18%', '47,208']) assert.ok(!body.includes(fake), fake);
  const ticker = await text(page, '#tickerTrack');
  assert.ok(ticker.includes('ALPH') && ticker.includes('OPEN'), ticker);
  assert.ok(!ticker.includes('KNOC'), 'knocked-out club on the ticker');
});

await run('expired reset link explains and offers a new one', { url: URL_ + '#error=access_denied&error_code=otp_expired&error_description=Email+link+is+invalid+or+has+expired' }, async (page) => {
  await page.waitForSelector('#authOverlay.open', { timeout: 8000 });
  const msg = await text(page, '#authMsg');
  assert.match(msg, /expired or was already used/);
  assert.match(msg, /Forgot password\?/);
  assert.equal(await page.evaluate(() => location.hash), '');
  assert.ok(await page.isVisible('#authForgot'));
});

await run('no sideways scroll at 320 px', { viewport: { width: 320, height: 700 }, routes: { teams: () => TEAMS } }, async (page) => {
  await page.waitForTimeout(800);
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 320);
});
