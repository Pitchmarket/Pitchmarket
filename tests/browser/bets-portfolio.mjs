// Your bets: the portfolio lists open bets (valued at the club's live price)
// and the last closed ones, Cash out is held to confirm with what the
// database will pay shown under it, the total counts open bets, the bell explains bets that closed by
// themselves, and nothing breaks before the bets table exists.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const BRENTFORD = 'aaaaaaaa-0000-0000-0000-000000000001';
const LEEDS = 'aaaaaaaa-0000-0000-0000-000000000003';
const TEAMS = [
  { id: BRENTFORD, name: 'Brentford', league: 'epl', league_label: 'Premier League', tier: 'EPL', price: 63, chg: 0, league_order: 1, closed: false, ucl_stage: null },
  { id: LEEDS, name: 'Leeds <United>', league: 'championship', league_label: 'Championship', tier: 'ENG2', price: 50, chg: 0, league_order: 2, closed: false, ucl_stage: null },
];
// Under 100 at 70 with target 60 and stop 85; Brentford now 63 (−10%):
// value 110, P/L +10, early-exit fee 10.71, cash-out 99.29.
const OPEN = [
  { id: 7, team_id: BRENTFORD, direction: 'down', stake: 100, entry_price: 70, target: 60, stop: 85, opened_at: '2026-12-01T10:00:00Z', closed_at: null, payout: null, closed_how: null, teams: { name: 'Brentford', price: 63 } },
  // Under 50 at 50, no levels, Leeds still 50: value 50, no fee.
  { id: 8, team_id: LEEDS, direction: 'down', stake: 50, entry_price: 50, target: null, stop: null, opened_at: '2026-12-01T11:00:00Z', closed_at: null, payout: null, closed_how: null, teams: { name: 'Leeds <United>', price: 50 } },
];
const CLOSED = [
  { id: 5, team_id: BRENTFORD, direction: 'down', stake: 100, entry_price: 70, target: 60, stop: 85, opened_at: '2026-11-20T10:00:00Z', closed_at: '2026-11-29T18:00:00Z', payout: 128.57, closed_how: 'target', teams: { name: 'Brentford', price: 63 } },
  { id: 4, team_id: LEEDS, direction: 'up', stake: 100, entry_price: 50, target: 60, stop: 45, opened_at: '2026-11-18T10:00:00Z', closed_at: '2026-11-28T18:00:00Z', payout: 90, closed_how: 'stop', teams: { name: 'Leeds <United>', price: 50 } },
  { id: 3, team_id: LEEDS, direction: 'down', stake: 40, entry_price: 50, target: null, stop: null, opened_at: '2026-11-10T10:00:00Z', closed_at: '2026-11-27T18:00:00Z', payout: 44, closed_how: 'cashed_out', teams: { name: 'Leeds <United>', price: 50 } },
];
// Open bets are asked for with closed_at=is.null, closed ones with not.is.null.
const betsRoute = (open = OPEN, closed = CLOSED) => (req) => (/closed_at=is\.null/.test(req.url()) ? open : closed);
const routes = (over = {}) => ({
  teams: () => TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  holdings: () => [],
  trades: () => [],
  watchlist: () => [],
  notifications: () => [],
  bets: betsRoute(),
  ...over,
});

async function run(name, opts, fn, allow = /^$/) {
  const { page, errors, browser, calls } = await openPage(URL_, opts);
  try {
    await page.waitForFunction(() => document.querySelectorAll('#tableBody tr:not(.sk-row)').length >= 1, null, { timeout: 8000 });
    await fn(page, calls);
    assert.deepEqual(errors.filter((e) => !allow.test(e)), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
// Cash out is held to confirm (0.8 s): presses for ms, returns the note
// under the button (read mid-hold), and lets go.
async function hold(page, sel, ms) {
  const el = page.locator(sel);
  await el.scrollIntoViewIfNeeded();
  const b = await el.boundingBox();
  await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2);
  await page.mouse.down();
  await page.waitForTimeout(Math.min(ms, 300));
  const note = await page.$eval(sel, (el) => el.nextElementSibling?.textContent || '');
  await page.waitForTimeout(ms - Math.min(ms, 300));
  await page.mouse.up();
  return note;
}
const flat = (page, sel) => page.$eval(sel, (el) => el.textContent.replace(/\s+/g, ' ').trim());
const rowTexts = (page) => page.$$eval('#betsBody tr', (rows) => rows.map((r) => r.innerText.replace(/\s+/g, ' ').trim()));
const waitBets = (page) => page.waitForFunction(() => document.querySelectorAll('#betsBody tr').length >= 1 && !document.getElementById('betsWrap').hidden, null, { timeout: 8000 });

// 1. The list, the values and the portfolio total.
await run('your bets', { session: USER, routes: routes() }, async (page) => {
  await waitBets(page);
  const rows = await rowTexts(page);
  assert.equal(rows.length, 5, 'two open bets, then three closed');
  // Open Under bet with levels: value 110 and +10 at the live price 63.
  assert.match(rows[0], /^Brentford Under/);
  assert.match(rows[0], /100\.00/);           // stake
  assert.match(rows[0], /70\.00/);            // entry
  assert.match(rows[0], /60\.00 \/ 85\.00/);  // levels
  assert.match(rows[0], /110\.00/);           // value now
  assert.match(rows[0], /\+10\.00/);          // profit
  assert.match(rows[0], /Cash out/);
  // Names are escaped; no levels shows a dash.
  assert.match(rows[1], /^Leeds <United> Under/);
  assert.match(rows[1], /—/);
  assert.equal(await page.$$eval('#betsBody united', (els) => els.length), 0, 'names escaped');
  // Closed rows: how they closed and the payout.
  assert.match(rows[2], /Target hit/);
  assert.match(rows[2], /128\.57/);
  assert.match(rows[2], /\+28\.57/);
  assert.match(rows[3], /^Leeds <United> Over/);
  assert.match(rows[3], /Stop hit/);
  assert.match(rows[3], /90\.00/);
  assert.match(rows[3], /−10\.00/);
  assert.match(rows[4], /Cashed out/);
  assert.equal(await page.$$eval('#betsBody .bet-cashout', (b) => b.length), 2, 'only open bets can be cashed out');
  // Total: 2000 cash + 110 + 50 in open bets, no holdings.
  await page.waitForFunction(() => /2,160\.00/.test(document.getElementById('pfTotal').textContent), null, { timeout: 8000 });
});

// 2. Cash out: the hold's note shows what the database will pay, and the payout it returns.
{
  const sent = [];
  let cashed = false;
  await run('cash out', { session: USER, routes: routes({
    'rpc/cash_out_bet': (req) => { sent.push(JSON.parse(req.postData())); cashed = true; return 99.29; },
    bets: (req) => betsRoute(cashed ? OPEN.slice(1) : OPEN)(req),
  }) }, async (page, calls) => {
    await waitBets(page);
    // Letting go early sends nothing.
    let asked = await hold(page, '#betsBody .bet-cashout[data-bet="7"]', 400);
    assert.match(asked, /You'll get 99\.29 coins \(includes a 10\.71 early-exit fee\)/);
    await page.waitForTimeout(600);
    assert.deepEqual(sent, []);

    const before = calls.filter((c) => c === 'profiles').length;
    await hold(page, '#betsBody .bet-cashout[data-bet="7"]', 900);
    await page.waitForFunction(() => /99\.29/.test(document.getElementById('betsMsg').textContent), null, { timeout: 8000 });
    assert.deepEqual(sent, [{ p_bet_id: 7 }]);
    assert.match(await flat(page, '#betsMsg'), /Cashed out: \+99\.29 coins/);
    await page.waitForFunction(() => document.querySelectorAll('#betsBody .bet-cashout').length === 1, null, { timeout: 8000 });
    assert.ok(calls.filter((c) => c === 'profiles').length > before, 'wallet refreshed');

    // No levels: no fee in the note.
    asked = await hold(page, '#betsBody .bet-cashout[data-bet="8"]', 300);
    assert.match(asked, /You'll get 50\.00 coins/);
    assert.doesNotMatch(asked, /fee/);
  });
}

// 3. The database refuses: its message shows.
await run('cash out refused', { session: USER, routes: routes({
  'rpc/cash_out_bet': () => withStatus(400, { code: 'P0001', message: 'Please wait a few seconds between trades' }),
}) }, async (page) => {
  await waitBets(page);
  await hold(page, '#betsBody .bet-cashout[data-bet="7"]', 900);
  await page.waitForFunction(() => /Please wait a few seconds between trades/.test(document.getElementById('betsMsg').textContent), null, { timeout: 8000 });
  assert.match(await page.getAttribute('#betsMsg', 'class'), /err/);
  assert.equal(await page.isDisabled('#betsBody .bet-cashout[data-bet="7"]'), false, 'can try again');
}, /status of 400/);

// 4. Bell: bet notifications, and a new one refreshes the wallet and the bets.
{
  let notes = [];
  await run('bell', { session: USER, routes: routes({ notifications: () => notes }) }, async (page, calls) => {
    await waitBets(page);
    await page.waitForFunction(() => document.getElementById('notifWrap').style.display === '', null, { timeout: 8000 });
    const profilesBefore = calls.filter((c) => c === 'profiles').length;
    const betsBefore = calls.filter((c) => c === 'bets').length;
    notes = [
      { id: 2, team_id: BRENTFORD, kind: 'bet_target', threshold: 60, price: 128.57, team_name: 'Brentford', read: false, created_at: new Date().toISOString() },
      { id: 1, team_id: LEEDS, kind: 'bet_stop', threshold: 45, price: 90, team_name: 'Leeds <United>', read: false, created_at: new Date().toISOString() },
    ];
    await page.click('#notifBell');
    await page.waitForFunction(() => /hit your stop/.test(document.getElementById('notifList').textContent), null, { timeout: 8000 });
    const text = await flat(page, '#notifList');
    assert.match(text, /Brentford hit your target 60\.00: \+128\.57 coins back/);
    assert.match(text, /Leeds <United> hit your stop 45\.00: 90\.00 coins back/);
    // A new bet notification: the wallet and the bets list load again.
    const deadline = Date.now() + 8000;
    while (Date.now() < deadline && !(calls.filter((c) => c === 'profiles').length > profilesBefore && calls.filter((c) => c === 'bets').length > betsBefore)) await page.waitForTimeout(100);
    assert.ok(calls.filter((c) => c === 'profiles').length > profilesBefore, 'wallet refreshed');
    assert.ok(calls.filter((c) => c === 'bets').length > betsBefore, 'bets refreshed');
  });
}

// 5. Before the bets table exists: no list, no errors, total without bets.
await run('no bets table', { session: USER, routes: routes({
  bets: () => withStatus(404, { code: 'PGRST205', message: "Could not find the table 'public.bets' in the schema cache" }),
}) }, async (page) => {
  await page.waitForFunction(() => /2,000\.00/.test(document.getElementById('pfTotal').textContent), null, { timeout: 8000 });
  assert.equal(await page.isVisible('#betsWrap'), false);
}, /status of 404/);

// 5b. A bets load that fails outright (here a reply that isn't a list) never
// breaks the portfolio total.
await run('bets load throws', { session: USER, routes: routes({ bets: () => ({}) }) }, async (page) => {
  await page.waitForFunction(() => /2,000\.00/.test(document.getElementById('pfTotal').textContent), null, { timeout: 8000 });
});

// 6. Phones: the bets are cards, nothing scrolls sideways.
await run('phone 390', { session: USER, viewport: { width: 390, height: 844 }, routes: routes() }, async (page) => {
  await waitBets(page);
  const over = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  assert.equal(over, 0, 'no sideways scroll');
  assert.equal(await page.$eval('#betsBody tr', (r) => getComputedStyle(r).display), 'grid', 'card layout');
  const fits = await page.$$eval('#betsBody td, #betsBody button', (els) => els.every((e) => e.getBoundingClientRect().right <= innerWidth));
  assert.ok(fits, 'everything fits the screen');
});

console.log('ok');
