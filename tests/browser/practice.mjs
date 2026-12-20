// Practice games: the welcome box's Start playing / Practise first, the
// signed-out taster, the signed-in start (start_practice once), Under with
// levels settling after a matchday, Continue practice after a reload, the
// none-left and not-available messages, and the phone layout. Practice never
// calls a real-money RPC and never changes the wallet in the top bar.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';
// Amounts as the site writes them: 2 decimals and thousands separators.
const gb = (n) => Number(n).toLocaleString('en-GB', { minimumFractionDigits: 2, maximumFractionDigits: 2 });

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const PHONE = { width: 390, height: 844 };
const REAL_MONEY = ['rpc/trade', 'rpc/place_bet', 'rpc/cash_out_bet'];

// A fixed season: Math.random becomes a seeded generator (mulberry32).
const SEEDED_RANDOM = `(() => { let a = 20261203 >>> 0; Math.random = function () {
  a = (a + 0x6D2B79F5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1);
  t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; })();`;

const base = (over = {}) => ({
  teams: () => [],
  profiles: () => ({ coin_balance: 2310.4, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  ...over,
});

// ONLY=<text> runs just the cases whose name contains it.
async function run(name, opts, fn, allow = /^$/) {
  if (process.env.ONLY && !name.includes(process.env.ONLY)) return;
  const { page, errors, browser, calls } = await openPage(URL_, opts);
  try {
    await fn(page, calls);
    assert.deepEqual(errors.filter((e) => !allow.test(e)), [], 'page errors');
    const real = calls.filter((c) => REAL_MONEY.includes(c));
    assert.deepEqual(real, [], 'no real-money RPC');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

const text = (page, sel) => page.$eval(sel, (el) => el.textContent.replace(/\s+/g, ' ').trim());
const saved = (page) => page.evaluate(() => JSON.parse(localStorage.getItem('pm-practice') || 'null'));
const count = (calls, p) => calls.filter((c) => c === p).length;
const round2 = (x) => Math.round(x * 100 + 1e-7) / 100;
const waitOpen = (page) => page.waitForSelector('#practiceView.open #pvPlay', { timeout: 8000 });

async function playAll(page) {
  for (let n = 1; n <= 5; n++) {
    assert.equal(await text(page, '#pvPlay'), 'Play matchday ' + n);
    await page.click('#pvPlay');
    await page.waitForFunction((n) => (JSON.parse(localStorage.getItem('pm-practice') || 'null') || {}).state?.day === n, n);
  }
  await page.waitForSelector('#pvSummary', { timeout: 5000 });
}

// 1. The welcome box has both buttons; signed out, the taster plays a whole
//    game to the summary, then Play again says to sign up.
await run('taster', { routes: base(), storage: { 'pm-help': 'on' } }, async (page) => {
  await page.waitForSelector('#helpOverlay.open', { timeout: 8000 });
  assert.equal(await text(page, '#helpDone'), 'Start playing');
  assert.equal(await text(page, '#helpPractise'), 'Practise first');
  await page.click('#helpPractise');
  await waitOpen(page);
  assert.ok(!(await page.isVisible('#helpOverlay')), 'welcome box closed');
  assert.match(await text(page, '#practiceView .pv-tag'), /PRACTICE · pretend coins/);
  assert.equal(await page.evaluate(() => localStorage.getItem('pm-practice-taster')), 'used');
  assert.match(await text(page, '#pvCoins'), /2,000\.00/);
  assert.equal(await page.$$eval('.pv-club', (els) => els.length), 8);
  assert.equal(await page.$$eval('.pv-fixture', (els) => els.length), 4, 'next matchday fixtures');

  // Buy 2 shares of the first club.
  const g = await saved(page);
  const club = g.scenario.clubs[0];
  await page.click(`.pv-club[data-club="${club.key}"] .pv-club-head`);
  await page.fill('#pvQty', '2');
  await page.click('#pvDo');
  await page.waitForFunction((k) => JSON.parse(localStorage.getItem('pm-practice')).state.shares[k] === 2, club.key);
  assert.match(await text(page, '#pvCoins'), new RegExp(gb(round2(2000 - 2 * club.price)).replace('.', '\\.')));
  assert.match(await text(page, '#pvPositions'), /2 shares/);
  // An engine error shows inline: selling more than held.
  await page.click('.pv-tab[data-tab="sell"]');
  await page.fill('#pvQty', '5');
  await page.click('#pvDo');
  assert.equal(await text(page, '#pvMsg'), 'You do not own that many shares');

  await playAll(page);
  const sum = await text(page, '#pvSummary');
  assert.match(sum, /Final value/);
  assert.match(sum, /Best call/);
  assert.match(sum, /Targets hit/);
  assert.match(await text(page, '#pvResults'), /\d+–\d+/);
  // Signed out, there's no second game: the button says so and opens sign-up.
  assert.equal(await text(page, '#pvAgain'), 'Sign up to practise more');
  assert.equal(await text(page, '#pvStart'), 'Start playing');

  await page.click('#pvAgain');
  await page.waitForSelector('#authOverlay.open', { timeout: 5000 });
  assert.equal(await text(page, '#authTitle'), 'Create account');
  assert.equal(await saved(page), null, 'finished game cleared');
  assert.ok(!(await page.isVisible('#practiceView')));
  await page.click('#authClose');
  // The entry points now go straight to the sign-up message.
  await page.click('#proPractise');
  await page.waitForSelector('#pvNotice', { timeout: 5000 });
  assert.match(await text(page, '#pvNotice'), /Sign up to practise more/);
});

// 2. Signed in: start_practice once, Under with levels settles after a
//    matchday with the expected payout; a reload offers Continue practice,
//    which resumes the same day and coins without another start_practice.
{
  let starts = 0;
  const routes = base({
    'rpc/my_practice': () => ({ limit: 1, used: starts, left: 1 - starts, resets: '2026-12-07' }),
    'rpc/start_practice': () => { starts++; return { ok: true, left: 0 }; },
  });
  await run('signed in', { routes, session: USER }, async (page, calls) => {
    await page.addInitScript(SEEDED_RANDOM);
    await page.reload();
    await page.waitForFunction(() => /2,310/.test(document.getElementById('walletAmt').textContent), null, { timeout: 8000 });
    const wallet = await text(page, '#walletAmt');
    assert.equal(await text(page, '#proPractise'), 'Practise');
    assert.ok(await page.$('#namePractise'), 'Practise in the account box');
    assert.match(await text(page, '[data-plan="free"] .pro-feats'), /1 practice game a week/);
    assert.match(await text(page, '[data-plan="pro_monthly"] .pro-feats'), /5 practice games a week/);
    assert.match(await text(page, '[data-plan="ultimate_monthly"] .pro-feats'), /10 practice games a week/);

    const before = calls.length;
    await page.click('#proPractise');
    await waitOpen(page);
    assert.equal(count(calls, 'rpc/start_practice'), 1, 'start_practice once');
    assert.equal(await page.evaluate(() => localStorage.getItem('pm-practice-taster')), null, 'no taster used');

    // Under with levels on the club that falls most on matchday 1.
    const { scenario } = await saved(page);
    const moves = scenario.matchdays[0].fixtures.flatMap((f) => Object.entries(f.moves));
    const [key, pct] = moves.sort((a, b) => a[1] - b[1])[0];
    assert.ok(pct < 0, 'some club falls on matchday 1');
    const p0 = scenario.clubs.find((c) => c.key === key).price;
    const p1 = Math.max(0.01, round2(p0 * (1 + pct / 100)));
    const target = round2(p1 + 0.01 < p0 ? p1 + 0.01 : p1);
    const stop = round2(p0 * 1.5);
    await page.click(`.pv-club[data-club="${key}"] .pv-club-head`);
    await page.click('.pv-tab[data-tab="bet"]');
    await page.click('#pvUnder');
    await page.fill('#pvStake', '200');
    await page.fill('#pvTarget', String(target));
    await page.fill('#pvStop', String(stop));
    const preview = await text(page, '#pvPreview');
    assert.match(preview, /If .+ reach .*: \+.* \(incl\. \+.* bonus\)/);
    assert.match(preview, /Cash out early: current value − .* fee/);
    await page.click('#pvDo');
    await page.waitForFunction(() => JSON.parse(localStorage.getItem('pm-practice')).state.bets.length === 1);
    assert.match(await text(page, '#pvCoins'), /1,800\.00/);
    assert.match(await text(page, '#pvPositions'), /Under/);
    assert.ok(await page.$('.pv-cashout'), 'Cash out offered');

    await page.click('#pvPlay');
    await page.waitForFunction(() => JSON.parse(localStorage.getItem('pm-practice')).state.day === 1);
    const expected = round2(200 * (2 - p1 / p0) + Math.min(200 * Math.abs(target / p0 - 1), 50));
    const g1 = await saved(page);
    assert.deepEqual([g1.state.bets[0].closedHow, g1.state.bets[0].payout], ['target', expected]);
    assert.equal(g1.state.coins, round2(1800 + expected));
    assert.match(await text(page, '#pvResults'), new RegExp('hit its target: paid .*' + gb(expected).replace('.', '\\.')));
    assert.equal(await text(page, '#pvPlay'), 'Play matchday 2');

    const during = calls.slice(before).filter((c) => c.startsWith('rpc/') || /^(holdings|trades|bets|profiles)/.test(c));
    // Exit keeps the game; a reload offers Continue practice.
    await page.click('#pvExit');
    assert.equal(await text(page, '#proPractise'), 'Continue practice');
    await page.reload();
    await page.waitForFunction(() => /2,310/.test(document.getElementById('walletAmt').textContent), null, { timeout: 8000 });
    await page.waitForFunction(() => document.getElementById('proPractise').textContent === 'Continue practice');
    assert.equal(await text(page, '#namePractise'), 'Continue practice');
    await page.click('#proPractise');
    await waitOpen(page);
    assert.equal(await text(page, '#pvPlay'), 'Play matchday 2');
    assert.match(await text(page, '#pvCoins'), new RegExp(gb(round2(1800 + expected)).replace('.', '\\.')));
    assert.equal(count(calls, 'rpc/start_practice'), 1, 'no second start_practice');
    assert.equal(await text(page, '#walletAmt'), wallet, 'wallet unchanged');
    // While practising (before the reload): only start_practice and my_practice.
    assert.deepEqual([...new Set(during)].filter((c) => !['rpc/start_practice', 'rpc/my_practice'].includes(c)), [], 'calls while practising');
  });
}

// 3. None left this week: the message depends on the plan.
const NONE_LEFT = {
  free: ["You've used your practice game this week (resets Monday 7 December). Pro gets 5 a week, Ultimate 10.", true],
  pro: ["You've used your practice games this week (resets Monday 7 December). Ultimate gets 10 a week.", true],
  ultimate: ["You've used your practice games this week (resets Monday 7 December).", false],
};
for (const [tier, [message, goPro]] of Object.entries(NONE_LEFT)) {
  await run('none left ' + tier, {
    session: USER,
    routes: base({
      'rpc/my_plan': () => ({ tier, source: tier === 'free' ? null : 'stripe', has_subscription: tier !== 'free' }),
      'rpc/start_practice': () => ({ ok: false, left: 0, resets: '2026-12-07' }),
    }),
  }, async (page) => {
    await page.waitForFunction(() => planStatus === 'ok', null, { timeout: 8000 });
    await page.click('#proPractise');
    await page.waitForSelector('#pvNotice', { timeout: 8000 });
    assert.equal(await text(page, '#pvNotice p'), message);
    const link = await page.$('#pvNotice a[href="#pro"]');
    assert.equal(!!link, goPro, 'Go Pro link');
    if (link) assert.equal((await link.textContent()).trim(), 'Go Pro');
    assert.equal(await saved(page), null);
  });
}

// 4. start_practice not in the database yet.
await run('rpc missing', {
  session: USER,
  routes: base({ 'rpc/start_practice': () => withStatus(404, { code: 'PGRST202', message: 'Could not find the function public.start_practice without parameters in the schema cache', details: null, hint: null }) }),
}, async (page) => {
  await page.waitForFunction(() => /2,310/.test(document.getElementById('walletAmt').textContent), null, { timeout: 8000 });
  await page.click('#proPractise');
  await page.waitForSelector('#pvNotice', { timeout: 8000 });
  assert.equal(await text(page, '#pvNotice p'), "Practice isn't available yet.");
}, /status of 404/);

// 5. clubs.json fails to load: no game used up.
{
  let starts = 0;
  await run('clubs fail', {
    session: USER,
    routes: base({ 'rpc/start_practice': () => { starts++; return { ok: true, left: 0 }; } }),
  }, async (page) => {
    await page.route('**/practice/clubs.json', (r) => r.fulfill({ status: 500, body: 'no' }));
    await page.waitForFunction(() => /2,310/.test(document.getElementById('walletAmt').textContent), null, { timeout: 8000 });
    await page.click('#proPractise');
    await page.waitForSelector('#pvNotice', { timeout: 8000 });
    assert.equal(await text(page, '#pvNotice p'), "Practice couldn't load. Check your connection and try again.");
    assert.equal(starts, 0, 'start_practice not called');
  }, /status of 500/);
}

// 6. Phones: long club names, a panel open and a bet placed, no sideways scroll.
await run('phone', { viewport: PHONE, routes: base() }, async (page) => {
  const long = Array.from({ length: 8 }, (_, i) => 'Supercalifragilisticexpialidocious Wanderers Athletic Football Club Number ' + (i + 1));
  await page.route('**/practice/clubs.json', (r) => r.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(long) }));
  await page.waitForSelector('#proPractise', { state: 'attached', timeout: 8000 });
  await page.evaluate(() => document.getElementById('proPractise').click());
  await waitOpen(page);
  const { scenario } = await saved(page);
  const key = scenario.clubs[0].key;
  await page.click(`.pv-club[data-club="${key}"] .pv-club-head`);
  await page.click('.pv-tab[data-tab="bet"]');
  await page.fill('#pvStake', '100');
  await page.click('#pvDo');
  await page.waitForSelector('.pv-cashout');
  await page.click(`.pv-club[data-club="${key}"] .pv-club-head`);
  await page.click('#pvPlay');
  await page.waitForFunction(() => JSON.parse(localStorage.getItem('pm-practice')).state.day === 1);
  const over = await page.evaluate(() => {
    const v = document.getElementById('practiceView');
    return [document.documentElement.scrollWidth - document.documentElement.clientWidth, v.scrollWidth - v.clientWidth];
  });
  assert.deepEqual(over.map((o) => o <= 0), [true, true], 'no sideways scroll: ' + over);
  const name = await page.$eval('.pv-club .pv-name', (el) => [el.scrollWidth > el.clientWidth, getComputedStyle(el).textOverflow]);
  assert.deepEqual(name, [true, 'ellipsis'], 'long names truncated');
  // Cash out works and the panel's preview isn't needed for it.
  await page.click('.pv-cashout');
  await page.waitForFunction(() => JSON.parse(localStorage.getItem('pm-practice')).state.bets[0].open === false);
});

// 7. A saved game that can't be resumed (partial, an old save without a
//    version, not JSON): cleared, a message, and Practise starts a new game.
{
  const good = await (async () => {
    globalThis.PitchPractice || await import('../../practice.js');
    const pool = Array.from({ length: 8 }, (_, i) => 'Club ' + i);
    const scenario = PitchPractice.generateSeason(pool, PitchPractice.seededRandom(7));
    return { scenario, state: PitchPractice.newGame(scenario) };
  })();
  const bad = {
    partial: JSON.stringify({ scenario: { clubs: [{ key: 'a', name: 'A', price: 5 }], matchdays: [{ fixtures: [] }] }, state: { prices: { a: 5 } } }),
    'no version': JSON.stringify(good),
    'not JSON': '{oops',
  };
  for (const [label, value] of Object.entries(bad)) {
    await run('saved game ' + label, { routes: base(), storage: { 'pm-practice': value } }, async (page) => {
      await page.waitForSelector('#proPractise', { state: 'attached', timeout: 8000 });
      assert.equal(await text(page, '#proPractise'), 'Practise', 'not offered as Continue practice');
      await page.evaluate(() => document.getElementById('proPractise').click());
      await page.waitForSelector('#pvNotice', { timeout: 5000 });
      assert.equal(await text(page, '#pvNotice p'), "Your saved practice game couldn't be opened.");
      assert.equal(await page.evaluate(() => localStorage.getItem('pm-practice')), null, 'cleared');
      await page.click('#pvNew');
      await waitOpen(page);
      const g = await page.evaluate(() => JSON.parse(localStorage.getItem('pm-practice')));
      assert.equal(g.v, 1);
      assert.equal(g.state.day, 0);
    });
  }
}

// 8. Signed in, Play again says how many games are left this week.
{
  let left = 3;
  const routes = base({
    'rpc/my_practice': () => ({ limit: 5, used: 5 - left, left, resets: '2026-12-07' }),
    'rpc/start_practice': () => { left--; return { ok: true, left }; },
  });
  await run('play again left', { routes, session: USER }, async (page) => {
    await page.waitForFunction(() => /left this week/.test(document.getElementById('proPractiseNote').textContent), null, { timeout: 8000 });
    assert.equal(await text(page, '#proPractiseNote'), '3 practice games left this week.');
    await page.click('#proPractise');
    await waitOpen(page);
    await playAll(page);
    assert.equal(await text(page, '#pvAgain'), 'Play again · 2 left');
    await page.click('#pvAgain');
    await waitOpen(page);
    assert.equal(left, 1, 'Play again used a game');
    assert.equal((await saved(page)).state.day, 0, 'a new game');
  });
}

// 9. The saved game belongs to whoever played it: another player (or a
//    signed-out visitor) gets Practise, and the save isn't deleted.
{
  const { scenario, state } = await (async () => {
    globalThis.PitchPractice || await import('../../practice.js');
    const sc = PitchPractice.generateSeason(Array.from({ length: 8 }, (_, i) => 'Club ' + i), PitchPractice.seededRandom(9));
    return { scenario: sc, state: PitchPractice.newGame(sc) };
  })();
  const save = (uid) => JSON.stringify({ v: 1, uid, scenario, state });
  const cases = [
    ['other player', USER, save('someone-else'), 'Practise'],
    ['same player', USER, save(USER.id), 'Continue practice'],
    ['signed-out save, signed in', USER, save(null), 'Practise'],
    ['signed-out save, signed out', null, save(null), 'Continue practice'],
    ['player save, signed out', null, save(USER.id), 'Practise'],
  ];
  for (const [label, session, value, button] of cases) {
    await run('saved game for ' + label, { routes: base(), session, storage: { 'pm-practice': value } }, async (page) => {
      if (session) await page.waitForFunction(() => /2,310/.test(document.getElementById('walletAmt').textContent), null, { timeout: 8000 });
      else await page.waitForSelector('#proPractise', { state: 'attached', timeout: 8000 });
      await page.waitForFunction((b) => document.getElementById('proPractise').textContent === b, button, { timeout: 5000 });
      assert.equal(await text(page, '#helpPractise'), button === 'Practise' ? 'Practise first' : button);
      assert.equal(await page.evaluate(() => localStorage.getItem('pm-practice')), value, 'save kept');
    });
  }
}

// 10. practice.js doesn't load: the market and the real trade box still
//     work (same bet maths), and every Practise entry is hidden.
{
  const BRENTFORD = 'aaaaaaaa-0000-0000-0000-000000000001';
  const routes = base({
    teams: () => [{ id: BRENTFORD, name: 'Brentford', league: 'epl', league_label: 'Premier League', tier: 'EPL', price: 70, chg: 0, league_order: 1, closed: false, ucl_stage: null }],
    holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [],
  });
  await run('practice.js missing', {
    routes, session: USER, storage: { 'pm-help': 'on' },
    setup: (page) => page.route('**/practice.js', (r) => r.abort()),
  }, async (page) => {
    await page.waitForFunction(() => document.querySelectorAll('#tableBody tr:not(.sk-row)').length >= 1, null, { timeout: 8000 });
    assert.equal(await page.evaluate(() => typeof globalThis.PitchPractice), 'undefined');
    await page.waitForSelector('#helpOverlay.open', { timeout: 8000 });
    assert.equal(await page.isVisible('#helpPractise'), false, 'no Practise first');
    assert.equal(await page.isVisible('#helpDone'), true);
    await page.click('#helpDone');
    assert.equal(await page.isVisible('#proPractise'), false, 'no Practise in Go Pro');
    assert.equal(await page.isVisible('#namePractise'), false, 'no Practise in the account box');
    assert.deepEqual(await page.evaluate(() => betPreview({ direction: 'down', stake: 100, entry: 70, target: 60, stop: 85 })),
      { targetPayout: 128.57, bonus: 14.29, stopPayout: 78.57, fee: 10.71, valueNow: 100 });
    await page.evaluate((id) => openTrade(id, 'Brentford', '70'), BRENTFORD);
    await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
    await page.click('#tabBet');
    await page.fill('#betStake', '100');
    await page.click('#betMore');
    await page.fill('#betTarget', '60');
    await page.fill('#betStop', '85');
    const preview = await text(page, '#betPreview');
    for (const n of ['+28.57', '+14.29', '−21.43', '10.71']) assert.ok(preview.replace(/\s/g, '').includes(n), n + ' in ' + preview);
  }, /practice\.js|ERR_FAILED/);
}

console.log('ok');
