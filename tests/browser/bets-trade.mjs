// Trade with levels: league clubs get a third tab in the trade box for Under /
// Over bets with optional target and stop, a live preview of where you'd land,
// and place_bet on confirm. Champions League clubs keep Buy and Sell only.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const BRENTFORD = 'aaaaaaaa-0000-0000-0000-000000000001';
const TEAMS = [
  { id: BRENTFORD, name: 'Brentford', league: 'epl', league_label: 'Premier League', tier: 'EPL', price: 70, chg: 0, league_order: 1, closed: false, ucl_stage: null },
  { id: 'aaaaaaaa-0000-0000-0000-000000000002', name: 'Open FC', league: 'championsleague', league_label: 'Champions League', tier: 'UCL', price: 120, chg: 0, league_order: 6, closed: false, ucl_stage: 'quarters' },
];
const routes = (over = {}) => ({
  teams: () => TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  holdings: () => [],
  trades: () => [],
  watchlist: () => [],
  notifications: () => [],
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

const visibleTabs = (page) => page.$$eval('#tradeOverlay .trade-tabs .trade-tab', (els) => els.filter((e) => e.offsetParent !== null).map((e) => e.textContent.trim()));
const flat = (page, sel) => page.$eval(sel, (el) => el.textContent.replace(/\s+/g, ' ').trim());

async function openBox(page, name, id) {
  await page.evaluate(([id, name, price]) => openTrade(id, name, price), [id, name, name === 'Brentford' ? '70' : '120']);
  await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
}
async function fillBet(page, { dir = 'down', stake = '100', target = '', stop = '' }) {
  await page.click('#tabBet');
  await page.click(dir === 'down' ? '#betUnder' : '#betOver');
  await page.fill('#betStake', stake);
  // Under keeps target and stop behind "More options".
  if (dir === 'down' && (target || stop) && await page.isVisible('#betMore')) await page.click('#betMore');
  if (dir === 'down' && !target && !stop && !(await page.isVisible('#betTarget'))) return;   // Under with no levels: left tucked away
  await page.fill('#betTarget', target);
  await page.fill('#betStop', stop);
}

// 1. betPreview on its own, including the capped bonus.
await run('betPreview', { routes: routes() }, async (page) => {
  const [under, over, plain] = await page.evaluate(() => [
    betPreview({ direction: 'down', stake: 100, entry: 70, target: 60, stop: 85 }),
    betPreview({ direction: 'up', stake: 100, entry: 70, target: 140, stop: 60 }),
    betPreview({ direction: 'down', stake: 100, entry: 70, target: null, stop: null }),
  ]);
  assert.deepEqual(under, { targetPayout: 128.57, bonus: 14.29, stopPayout: 78.57, fee: 10.71, valueNow: 100 });
  assert.equal(over.bonus, 25, 'bonus capped at a quarter of the stake');
  assert.equal(over.targetPayout, 225);
  assert.equal(over.stopPayout, 85.71);
  assert.equal(over.fee, 7.14);
  assert.deepEqual(plain, { targetPayout: null, bonus: 0, stopPayout: null, fee: 0, valueNow: 100 });
  assert.deepEqual(await page.evaluate(() => BET_LEAGUES),
    ['epl', 'laliga', 'seriea', 'bundesliga', 'ligue1', 'championship', 'portugal', 'eredivisie', 'brazil']);
});

// 2. Tabs, preview, validation and a placed bet.
{
  const sent = [];
  await run('trade with levels', { session: USER, routes: routes({
    'rpc/place_bet': async (req) => { sent.push(JSON.parse(req.postData())); return 42; },
  }) }, async (page, calls) => {
    await page.waitForFunction(() => typeof teamFor === 'function' && teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
    // A Champions League club: Buy and Sell only.
    await openBox(page, 'Open FC', TEAMS[1].id);
    assert.deepEqual(await visibleTabs(page), ['Buy', 'Sell']);
    await page.click('#tradeClose');
    // A league club: three tabs.
    await openBox(page, 'Brentford', BRENTFORD);
    assert.deepEqual(await visibleTabs(page), ['Buy', 'Sell', 'Trade with levels']);

    // Under without levels: the plain down-bet.
    await fillBet(page, { dir: 'down', stake: '100' });
    assert.match(await flat(page, '#betPreview'), /Each 1% the price falls adds 1% to your bet/);
    assert.match(await flat(page, '#betPanel'), /Prices move after matches, so a level can be passed: it pays at the new price\./);
    assert.equal(await page.isDisabled('#tradeSubmit'), false);

    // Under with levels: the preview's numbers.
    await fillBet(page, { dir: 'down', stake: '100', target: '60', stop: '85' });
    const pv = await flat(page, '#betPreview');
    assert.match(pv, /If Brentford reach 60\.00: \+28\.57 \(incl\. \+14\.29 bonus\)/);
    assert.match(pv, /If they reach 85\.00: −21\.43/);
    assert.match(pv, /Cash out early: current value − 10\.71 fee/);

    // Only one level, wrong sides, too much stake: refused on the page.
    await fillBet(page, { dir: 'down', stake: '100', target: '60' });
    assert.ok(await page.isDisabled('#tradeSubmit'), 'one level only');
    assert.match(await flat(page, '#tradeMsg'), /Set both a target and a stop, or neither/);
    await fillBet(page, { dir: 'down', stake: '100', target: '80', stop: '85' });
    assert.ok(await page.isDisabled('#tradeSubmit'), 'target on the wrong side');
    assert.match(await flat(page, '#tradeMsg'), /For an Under bet the target must be below the price and the stop above it/);
    await fillBet(page, { dir: 'down', stake: '2001' });
    assert.ok(await page.isDisabled('#tradeSubmit'), 'more than the balance');
    await fillBet(page, { dir: 'down', stake: '10.5' });
    assert.ok(await page.isDisabled('#tradeSubmit'), 'not a whole number');

    // Over without levels can't be confirmed; with both it can.
    await fillBet(page, { dir: 'up', stake: '100' });
    assert.ok(await page.isDisabled('#tradeSubmit'), 'Over without levels');
    assert.match(await flat(page, '#betPreview'), /Over bets need a target and a stop/);
    await fillBet(page, { dir: 'up', stake: '100', target: '140', stop: '60' });
    assert.equal(await page.isDisabled('#tradeSubmit'), false);
    assert.match(await flat(page, '#betPreview'), /If Brentford reach 140\.00: \+125\.00 \(incl\. \+25\.00 bonus\)/);

    // Confirm the Under bet.
    await fillBet(page, { dir: 'down', stake: '100', target: '60', stop: '85' });
    assert.equal((await page.textContent('#tradeSubmit')).trim(), 'Confirm Under bet');
    const before = calls.filter((c) => c === 'profiles').length;
    await page.click('#tradeSubmit');
    await page.waitForFunction(() => /Bet placed/.test(document.getElementById('tradeMsg').textContent), null, { timeout: 8000 });
    assert.deepEqual(sent, [{ p_team_id: BRENTFORD, p_direction: 'down', p_stake: 100, p_target: 60, p_stop: 85 }]);
    // Before the box closes, switching tabs doesn't turn Confirm back on.
    await page.click('#tabBuy');
    assert.ok(await page.isDisabled('#tradeSubmit'), 'Buy stays off after a bet');
    await page.click('#tabBet');
    assert.ok(await page.isDisabled('#tradeSubmit'), 'bet stays off after a bet');
    await page.waitForFunction(() => !document.querySelector('#tradeOverlay.open'), null, { timeout: 8000 });
    assert.ok(calls.filter((c) => c === 'profiles').length > before, 'wallet refreshed');

    // Opening again starts on Buy with the share panel back.
    await openBox(page, 'Brentford', BRENTFORD);
    assert.equal(await page.isVisible('#betPanel'), false);
    assert.equal(await page.isVisible('#tradeQty'), true);
    assert.equal((await page.textContent('#tradeSubmit')).trim(), 'Confirm Buy');
    await page.waitForFunction(() => !document.getElementById('tradeSubmit').disabled, null, { timeout: 8000 });
  });
}

// 3. The database refuses: its message shows in the box.
await run('bet refused', { session: USER, routes: routes({
  'rpc/place_bet': () => withStatus(400, { code: 'P0001', message: 'Please wait a few seconds between trades' }),
}) }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  await fillBet(page, { dir: 'down', stake: '100' });
  await page.click('#tradeSubmit');
  await page.waitForFunction(() => /Please wait a few seconds between trades/.test(document.getElementById('tradeMsg').textContent), null, { timeout: 8000 });
  assert.ok(await page.isVisible('#tradeOverlay.open'), 'box stays open');
  assert.equal(await page.isDisabled('#tradeSubmit'), false, 'can try again');
}, /status of 400/);

// 4. A locked league club: no Trade with levels.
await run('locked', { session: USER, routes: routes({ 'rpc/get_locked_teams': () => [{ team_id: BRENTFORD }] }) }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001') && lockedTeams.size === 1, null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  assert.deepEqual(await visibleTabs(page), ['Buy', 'Sell']);
});

// 5. Phones: the three tabs and the bet form fit at 390 px.
await run('phone 390', { session: USER, viewport: { width: 390, height: 844 }, routes: routes() }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  await fillBet(page, { dir: 'down', stake: '100', target: '60', stop: '85' });
  const over = await page.evaluate(() => [document.documentElement.scrollWidth - document.documentElement.clientWidth,
    ...[...document.querySelectorAll('#tradeOverlay .modal')].map((m) => m.scrollWidth - m.clientWidth)]);
  assert.deepEqual(over, [0, 0], 'no sideways scroll');
  const fits = await page.$$eval('#tradeOverlay .trade-tab, #betPanel input, #betPanel button, #betPreview', (els) => els.every((e) => e.getBoundingClientRect().right <= innerWidth));
  assert.ok(fits, 'everything fits the screen');
});

// 6. No hedging (place_bet and trade() refuse the same). The box asks the
// database for the player's open bet on this club and their shares.
const openBetOn = (direction) => (req) => (/team_id=eq\.aaaaaaaa-0000-0000-0000-000000000001/.test(req.url())
  && /closed_at=is\.null/.test(req.url()) ? [{ direction }] : []);
const shown = (page, sel) => page.isVisible(sel);
const held = () => [{ shares: 4, team_id: BRENTFORD, teams: { name: 'Brentford', tier: 'EPL', league_label: 'Premier League', price: 70 } }];
const settled = (page) => page.waitForFunction(() => tradeLoaded, null, { timeout: 8000 });

// An open Under bet: Trade with levels shows the message instead of the form,
// Buy shows its message instead of the share form, Sell still works.
await run('open Under bet', { session: USER, routes: routes({
  bets: openBetOn('down'),
  holdings: held,
}) }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  await settled(page);
  assert.match(await flat(page, '#tradeMsg'), /You can't buy shares in a club you have an Under bet on/);
  assert.equal(await shown(page, '#tradeQty'), false, 'Buy form hidden');
  assert.ok(await page.isDisabled('#tradeSubmit'), 'Buy off');
  await page.click('#tabSell');
  assert.equal(await shown(page, '#tradeQty'), true, 'Sell form shown');
  await page.fill('#tradeQty', '4');
  assert.equal(await page.isDisabled('#tradeSubmit'), false, 'selling is always allowed');
  assert.equal(await page.isVisible('#tradeMsg'), false, 'no message on Sell');
  await page.click('#tabBet');
  assert.match(await flat(page, '#tradeMsg'), /You already have a bet on this club/);
  for (const sel of ['#betUnder', '#betOver', '#betStake', '#betTarget', '#betStop', '#betPreview', '#betMore'])
    assert.equal(await shown(page, sel), false, sel + ' hidden');
  assert.ok(await page.isDisabled('#tradeSubmit'), 'bet off');
  await page.click('#tabBuy');
  assert.match(await flat(page, '#tradeMsg'), /You can't buy shares in a club you have an Under bet on/);
  assert.ok(await page.isDisabled('#tradeSubmit'), 'Buy still off');
});

// An open Over bet: no second bet, but buying shares is fine.
await run('open Over bet', { session: USER, routes: routes({ bets: openBetOn('up') }) }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  await settled(page);
  assert.equal(await shown(page, '#tradeQty'), true, 'Buy form shown');
  assert.equal(await page.isDisabled('#tradeSubmit'), false, 'can buy beside an Over bet');
  await page.click('#tabBet');
  assert.match(await flat(page, '#tradeMsg'), /You already have a bet on this club/);
  assert.equal(await shown(page, '#betStake'), false, 'bet form hidden');
  assert.ok(await page.isDisabled('#tradeSubmit'), 'bet off');
});

// Shares held, no bet: Under shows the message instead of the form; Over is fine.
{
  const sent = [];
  await run('shares held', { session: USER, routes: routes({
    holdings: held,
    'rpc/place_bet': async (req) => { sent.push(JSON.parse(req.postData())); return 43; },
  }) }, async (page) => {
    await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
    await openBox(page, 'Brentford', BRENTFORD);
    await settled(page);
    assert.equal(await page.isDisabled('#tradeSubmit'), false, 'can buy more');
    await page.click('#tabBet');
    assert.match(await flat(page, '#tradeMsg'), /You can't bet Under on a club you own shares in/);
    assert.equal(await shown(page, '#betOver'), true, 'Over still offered');
    for (const sel of ['#betStake', '#betTarget', '#betStop', '#betPreview'])
      assert.equal(await shown(page, sel), false, sel + ' hidden');
    assert.ok(await page.isDisabled('#tradeSubmit'), 'Under off');
    await page.click('#betOver');
    assert.equal(await shown(page, '#betStake'), true, 'Over form shown');
    await page.fill('#betTarget', '84');
    await page.fill('#betStop', '63');
    assert.equal(await page.isDisabled('#tradeSubmit'), false, 'Over on');
    assert.equal(await page.isVisible('#tradeMsg'), false, 'no message for Over');
    await page.click('#betUnder');
    assert.ok(await page.isDisabled('#tradeSubmit'), 'Under off again');
    await page.click('#betOver');
    await page.click('#tradeSubmit');
    await page.waitForFunction(() => /Bet placed/.test(document.getElementById('tradeMsg').textContent), null, { timeout: 8000 });
    assert.equal(sent[0].p_direction, 'up');
  });
}

// Before supabase-bets-1.sql has run, the bets query fails: nothing is blocked.
await run('no bets table', { session: USER, routes: routes({
  bets: () => withStatus(404, { code: '42P01', message: 'relation "public.bets" does not exist' }),
}) }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  await settled(page);
  assert.equal(await page.isDisabled('#tradeSubmit'), false, 'Buy on');
  await fillBet(page, { dir: 'down', stake: '100' });
  assert.equal(await page.isDisabled('#tradeSubmit'), false, 'Under on');
}, /status of 404/);

// Phones: the messages fit at 390 px.
await run('blocked phone 390', { session: USER, viewport: { width: 390, height: 844 }, routes: routes({
  bets: openBetOn('down'),
}) }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  await settled(page);
  await page.click('#tabBet');
  const over = await page.evaluate(() => [document.documentElement.scrollWidth - document.documentElement.clientWidth,
    ...[...document.querySelectorAll('#tradeOverlay .modal')].map((m) => m.scrollWidth - m.clientWidth)]);
  assert.deepEqual(over, [0, 0], 'no sideways scroll');
});

// Under hides the optional target and stop behind "More options"; Over shows them.
await run('more options', { session: USER, routes: routes() }, async (page) => {
  await page.waitForFunction(() => teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await openBox(page, 'Brentford', BRENTFORD);
  await settled(page);
  await page.click('#tabBet');
  assert.equal(await page.isVisible('#betMore'), true, 'More options offered for Under');
  assert.equal(await page.isVisible('#betTarget'), false, 'target tucked away');
  await page.click('#betOver');
  assert.equal(await page.isVisible('#betTarget'), true, 'Over shows target and stop');
  assert.equal(await page.isVisible('#betMore'), false, 'no More options for Over');
  await page.click('#betUnder');
  assert.equal(await page.isVisible('#betTarget'), false, 'back to Under: tucked away again');
  await page.click('#betMore');
  assert.equal(await page.isVisible('#betTarget'), true, 'More options opens them');
  assert.equal(await page.isVisible('#betMore'), false);
  assert.equal(await page.getAttribute('#betMore', 'aria-expanded'), 'true');
});

console.log('ok');
