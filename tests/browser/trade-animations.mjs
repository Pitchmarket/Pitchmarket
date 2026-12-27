// Trade tickets and the other moments: a buy prints a ticket that flies to
// Portfolio, a sale tears and pays coins, a bet prints a bet slip; a bet that
// closed since the last visit flips to WON or LOST; the balance rolls; a price
// that moved since the last visit glows; leaderboard rows slide. Under
// "reduce motion" the ticket still shows, without moving.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const BRENT = 'aaaaaaaa-0000-0000-0000-000000000001';
const TEAMS = (price = 70) => [{ id: BRENT, name: 'Brentford', league: 'epl', league_label: 'Premier League', tier: 'EPL', price, chg: 0, league_order: 1, closed: false, ucl_stage: null },
  { id: 'aaaaaaaa-0000-0000-0000-000000000002', name: 'Fulham', league: 'epl', league_label: 'Premier League', tier: 'EPL', price: 50, chg: 0, league_order: 1, closed: false, ucl_stage: null }];
let balance = 2000;
const base = (over = {}) => ({
  teams: () => TEAMS(), profiles: () => ({ coin_balance: balance, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [], bets: () => [],
  'rpc/trade': () => { balance -= 700; return null; },
  'rpc/place_bet': () => 42,
  ...over,
});
async function run(name, opts, fn) {
  balance = 2000;
  const { page, errors, browser } = await openPage(URL_, { session: USER, ...opts });
  try {
    await page.waitForFunction(() => document.querySelectorAll('#tableBody tr:not(.sk-row)').length >= 1, null, { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
    console.log('ok - ' + name);
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const openBox = (page) => page.evaluate((id) => openTrade(id, 'Brentford', '70'), BRENT).then(() => page.waitForFunction(() => tradeLoaded && document.querySelector('#tradeOverlay.open')));
const live = (page) => page.evaluate(() => [...document.querySelectorAll('[role=status].sr-only')].map((e) => e.textContent).join('|'));

// 1. A buy: the ticket prints the trade, is stamped and flies away; the
// balance rolls to its new value and ends as plain text.
await run('buy ticket', { routes: base() }, async (page) => {
  await page.waitForFunction(() => /2,000/.test(document.getElementById('walletAmt').textContent));
  await openBox(page);
  await page.fill('#tradeQty', '10');
  await page.click('#tradeSubmit');
  await page.waitForSelector('.tk.tk-buy', { timeout: 4000 });
  await page.waitForFunction(() => /Total\s*700\.00/.test(document.querySelector('.tk')?.textContent || ''), null, { timeout: 4000 });
  const text = await page.textContent('.tk');
  assert.match(text, /TRADE/); assert.match(text, /Total\s*700\.00/); assert.match(text, /CONFIRMED/);
  assert.match(await live(page), /Bought 10 Brentford for 700\.00 coins\./);
  await page.waitForSelector('.tk', { state: 'detached', timeout: 5000 });
  await page.waitForFunction(() => document.getElementById('walletAmt').textContent === '1,300', null, { timeout: 4000 });
  assert.equal(await page.locator('#walletAmt .pm-roll').count(), 0, 'plain text after the roll');
});

// 2. A sale tears and pays out; a bet prints a bet slip.
await run('sell and bet tickets', { routes: base({ holdings: () => [{ shares: 10, team_id: BRENT, teams: { name: 'Brentford', tier: 'EPL', league_label: 'Premier League', price: 70 } }] }) }, async (page) => {
  await openBox(page);
  await page.click('#tabSell');
  await page.fill('#tradeQty', '5');
  await page.click('#tradeSubmit');
  await page.waitForFunction(() => /SELL 5 × Brentford[\s\S]*You get\s*350\.00/.test(document.querySelector('.tk.tk-sell')?.textContent || ''), null, { timeout: 4000 });
  assert.match(await page.textContent('.tk.tk-sell'), /SOLD/);
  await page.waitForFunction(() => !document.querySelector('.tk, .tk-coin'), null, { timeout: 6000 });
  // A bet: Over with a target and stop.
  await openBox(page);
  await page.click('#tabBet');
  await page.click('#betOver');
  await page.fill('#betStake', '100');
  await page.fill('#betTarget', '80');
  await page.fill('#betStop', '65');
  await page.click('#tradeSubmit');
  await page.waitForFunction(() => /BET SLIP[\s\S]*OVER · Brentford[\s\S]*Stop\s*65\.00/.test(document.querySelector('.tk.tk-bet')?.textContent || ''), null, { timeout: 4000 });
  assert.match(await page.textContent('.tk.tk-bet'), /BET PLACED/);
});

// 3. Reduce motion: the ticket appears complete straight away, then goes.
await run('reduced motion', { routes: base(), contextOptions: { reducedMotion: 'reduce' } }, async (page) => {
  await openBox(page);
  await page.fill('#tradeQty', '10');
  await page.click('#tradeSubmit');
  await page.waitForSelector('.tk', { timeout: 4000 });
  assert.match(await page.textContent('.tk'), /BUY 10 × Brentford[\s\S]*Total\s*700\.00/, 'complete at once');
  assert.equal(await page.$eval('.tk-stamp', (e) => e.style.opacity), '1');
  await page.waitForSelector('.tk', { state: 'detached', timeout: 4000 });
});

// 4. A bet that closed since the last visit flips to WON; the first visit on
// a device only remembers bets, so nothing old replays.
const BET = { id: 7, team_id: BRENT, direction: 'up', stake: 100, entry_price: 60, target: 70, stop: 55, opened_at: '2026-12-20T10:00:00Z',
  closed_at: '2026-12-22T10:00:00Z', payout: 184, closed_how: 'target', teams: { name: 'Brentford', price: 70 } };
await run('bet settled, first visit', { routes: base({ bets: (req) => (/closed_at=not/.test(req.url()) ? [BET] : []) }) }, async (page) => {
  await page.waitForTimeout(1500);
  assert.equal(await page.locator('.tk-slip').count(), 0, 'first visit replays nothing');
  assert.equal(await page.evaluate(() => localStorage.getItem('pm-bets-seen-u1')), '["7"]');
});
await run('bet settled since last visit', { storage: { 'pm-bets-seen-u1': '[]' }, routes: base({ bets: (req) => (/closed_at=not/.test(req.url()) ? [BET] : []) }) }, async (page) => {
  await page.waitForSelector('.tk-slip', { timeout: 6000 });
  assert.match(await page.textContent('.tk-slip'), /BET SLIP · Over Brentford[\s\S]*WON[\s\S]*Paid 184\.00 coins/);
  assert.match(await live(page), /Your Over bet on Brentford hit its target: paid 184\.00 coins\./);
  await page.click('.tk-slip');
  assert.equal(await page.locator('.tk-slip').count(), 0, 'a tap dismisses it');
});

// 4b. A LOST slip shows; a bet the player cashed out themselves doesn't
// replay; at phone width the slip fits; a tap ends it at once.
const LOST = { ...BET, id: 8, payout: 61.5, closed_how: 'stop' };
const CASHED = { ...BET, id: 9, payout: 150, closed_how: 'cashed_out' };
await run('lost slip, cashed out skipped', { viewport: { width: 390, height: 844 }, storage: { 'pm-bets-seen-u1': '[]' },
  routes: base({ bets: (req) => (/closed_at=not/.test(req.url()) ? [CASHED, LOST] : []) }) }, async (page) => {
  await page.waitForSelector('.tk-slip.lost', { timeout: 6000 });
  assert.match(await page.textContent('.tk-slip'), /LOST[\s\S]*Paid 61\.50 coins/);
  const r = await page.$eval('.tk-slip', (e) => { const b = e.getBoundingClientRect(); return [b.left, b.right]; });
  assert.ok(r[0] >= 0 && r[1] <= 390, 'fits at 390: ' + r);
  await page.click('.tk-slip');
  await page.waitForTimeout(800);
  assert.equal(await page.locator('.tk-slip').count(), 0, 'the cashed-out bet never shows');
  assert.deepEqual(JSON.parse(await page.evaluate(() => localStorage.getItem('pm-bets-seen-u1'))).sort(), ['8', '9']);
});

// 4c. A tap on a ticket ends it straight away.
await run('tap skips a ticket', { routes: base() }, async (page) => {
  await openBox(page);
  await page.fill('#tradeQty', '10');
  await page.click('#tradeSubmit');
  await page.waitForSelector('.tk', { timeout: 4000 });
  await page.waitForTimeout(350);
  const t0 = Date.now();
  await page.click('.tk', { force: true });
  await page.waitForSelector('.tk', { state: 'detached', timeout: 2000 });
  assert.ok(Date.now() - t0 < 600, 'gone within moments');
});

// 5. A price that moved since the saved copy glows once; leaderboard rows
// that changed place get data-key for sliding.
await run('price glow and leaderboard keys', {
  storage: { 'pm-cache-v1:teams': JSON.stringify({ at: Date.now(), data: TEAMS(60) }) },
  routes: base({ 'rpc/get_leaderboard': () => [{ display_name: 'Sam', portfolio_value: 2500 }, { display_name: 'Fan', portfolio_value: 2100 }] }),
}, async (page) => {
  await page.waitForFunction(() => document.querySelector('#tableBody tr.pm-moved-up'), null, { timeout: 6000 }).catch(() => {});
  const glow = await page.$$eval('#tableBody tr', (rows) => rows.map((r) => r.className));
  assert.ok(glow.some((c) => c === 'pm-moved-up'), 'Brentford went 60 → 70: ' + JSON.stringify(glow));
  assert.deepEqual(await page.$$eval('#leaderboardBody tr', (rows) => rows.map((r) => r.dataset.key)), ['Sam', 'Fan']);
});
console.log('PASS trade-animations');
