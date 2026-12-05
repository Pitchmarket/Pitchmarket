// Achievements on the page: the menu link (hidden until the SQL has run), the
// signed-out teaser, the four tabs (Weekly, Monthly, Season, Badges), the
// pop-up after a player's own trade (check_my_achievements) and the bell.
// The RPC replies below have the exact shape of my_achievements and
// check_my_achievements in supabase-achievements-1.sql.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const BRENTFORD = 'aaaaaaaa-0000-0000-0000-000000000001';
const TEAMS = [
  { id: BRENTFORD, name: 'Brentford', league: 'epl', league_label: 'Premier League', tier: 'EPL', price: 70, chg: 0, league_order: 1, closed: false, ucl_stage: null },
];

const item = (o) => ({ code: 'x', title: 'T', description: 'D', tier: null, reward: 10, progress: 0, target: 1, done: false, earned_at: null, decided_monday: false, ...o });
const achievements = ({ started = true, earnedNow = [] } = {}) => ({
  earned_now: earnedNow,
  weekly: { week_end: '2026-12-06', items: [
    item({ code: 'w_trades_3', title: 'Busy <b>week</b>', description: 'Make 3 trades this week', tier: 'easy', reward: 10, progress: 2, target: 3 }),
    item({ code: 'w_beat_avg', title: 'Above average', description: 'Beat the average week score of all players', tier: 'medium', reward: 20, decided_monday: true }),
    item({ code: 'w_called_it', title: 'Called it', description: 'Close an Under bet in profit', tier: 'hard', reward: 35, progress: 1, done: true, earned_at: '2026-12-03T14:00:00+00:00' }),
  ] },
  monthly: { month: '2026-12', ends: '2026-12-31', items: [
    item({ code: 'm_trades_25', title: 'Trader of the month', description: 'Make 25 trades this month', reward: 50, progress: 2, target: 3 }),
    item({ code: 'm_kick_20', title: 'Kickabout devotee', description: 'Play Kickabout on 20 days this month', reward: 50, progress: 20, target: 20, done: true, earned_at: '2026-12-04T09:00:00+00:00' }),
    item({ code: 'm_leagues_5', title: 'Globetrotter', description: 'Trade clubs from 5 different leagues this month', reward: 50, progress: 1, target: 5 }),
  ] },
  season: { started, items: [
    item({ code: 's_double_up', title: 'Double up', description: 'Reach a total value of 4,000 coins this season', reward: 250, progress: started ? 1 : 0, done: started, earned_at: started ? '2026-12-02T10:00:00+00:00' : null }),
    item({ code: 's_potw_3', title: 'Player of the season', description: 'Be Player of the week 3 times this season', reward: 150, progress: started ? 2 : 0, target: 3 }),
  ] },
  badges: [
    { code: 'b_first_trade', title: 'First trade', description: 'Make your first trade', reward: 10, earned_at: '2026-12-01T12:00:00+00:00' },
    { code: 'b_first_kickabout', title: 'First Kickabout', description: 'Finish your first Kickabout game', reward: 10, earned_at: null },
    { code: 'b_watchlist', title: 'Watching', description: 'Add a club to your watchlist', reward: 10, earned_at: null },
  ],
  milestones: [
    { ladder: 'login_streak', title: 'Login streak', value: 400, next_target: null, levels: [
      { code: 'ms_login_streak_7', target: 7, reward: 20, earned_at: '2026-12-01T12:00:00+00:00' },
      { code: 'ms_login_streak_30', target: 30, reward: 50, earned_at: '2026-12-01T12:00:00+00:00' },
      { code: 'ms_login_streak_100', target: 100, reward: 100, earned_at: '2026-12-01T12:00:00+00:00' },
      { code: 'ms_login_streak_365', target: 365, reward: 200, earned_at: '2026-12-01T12:00:00+00:00' },
    ] },
    { ladder: 'net_worth', title: 'Net worth', value: 64200, next_target: 100000, levels: [
      { code: 'ms_net_worth_10k', target: 10000, reward: 50, earned_at: '2026-12-02T12:00:00+00:00' },
      { code: 'ms_net_worth_100k', target: 100000, reward: 100, earned_at: null },
      { code: 'ms_net_worth_1m', target: 1000000, reward: 250, earned_at: null },
    ] },
  ],
  trophies: [
    { code: 't_top10', title: 'Top 10', season_start: '2026-12-25', earned_at: '2027-06-01T02:00:00+00:00' },
  ],
});

// Routes for a signed-in player; `log` collects the achievement RPC calls.
function routes(log, over = {}) {
  const rec = (name, reply) => async (req) => { log.push(name); return typeof reply === 'function' ? reply(req) : reply; };
  return {
    teams: () => TEAMS,
    profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
    'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
    holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [],
    achievements: () => [{ code: 'b_first_trade' }],
    'rpc/my_achievements': rec('my_achievements', achievements()),
    'rpc/check_my_achievements': rec('check_my_achievements', { earned: [] }),
    ...Object.fromEntries(Object.entries(over).map(([k, v]) => [k, k.startsWith('rpc/') ? rec(k.slice(4), v) : v])),
  };
}

async function run(name, opts, fn, allow = /^$/) {
  const { page, errors, browser, calls } = await openPage(URL_, opts);
  try {
    await fn(page, calls);
    assert.deepEqual(errors.filter((e) => !allow.test(e)), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const flat = (page, sel) => page.$eval(sel, (el) => el.textContent.replace(/\s+/g, ' ').trim());
const shown = (page, sel) => page.waitForFunction((s) => { const el = document.querySelector(s); return el && el.offsetParent !== null; }, sel, { timeout: 8000 });
async function tab(page, name) {
  await page.click('#achTabs [data-tab="' + name + '"]');
  assert.equal(await page.getAttribute('#achTabs [data-tab="' + name + '"]', 'aria-selected'), 'true');
}
const noSideScroll = (page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
const MISSING = withStatus(404, { code: 'PGRST202', message: 'Could not find the function public.my_achievements without parameters in the schema cache', details: null, hint: null });
async function settle(page) { await page.waitForTimeout(600); }

// 1. Signed in: link, tabs, every state, the badges, escaping, pop-ups on opening.
{
  const log = [];
  await run('signed in', { session: USER, routes: routes(log, { 'rpc/my_achievements': achievements({
    earnedNow: [{ code: 'b_first_trade', title: 'First <i>trade</i>', reward: 10 }, { code: 'w_trades_3', title: 'Busy week', reward: 10 }],
  }) }) }, async (page) => {
    await shown(page, '#navAchievements');
    await shown(page, '#achievements');
    // The link sits next to Portfolio.
    assert.equal(await page.$eval('#navAchievements', (a) => a.previousElementSibling.id), 'navPortfolio');
    assert.equal(await page.getAttribute('#navAchievements', 'href'), '#achievements');
    assert.deepEqual(await page.$$eval('#achTabs .tab-btn', (els) => els.map((e) => e.textContent.trim())), ['Weekly', 'Monthly', 'Season', 'Badges']);

    // Pop-ups for earned_now, one after another.
    await page.waitForFunction(() => document.getElementById('achPop').textContent.includes('First <i>trade</i>! +10 coins'), null, { timeout: 8000 });
    assert.equal(await flat(page, '#achPop'), '🏅 First <i>trade</i>! +10 coins');
    assert.equal(await page.locator('#achPop i').count(), 0, 'pop-up title escaped');
    await page.waitForFunction(() => document.getElementById('achPop').textContent === '🏅 Busy week! +10 coins', null, { timeout: 8000 });

    // Weekly.
    await page.waitForSelector('#achPanel .ach-item', { timeout: 8000 });
    const weekly = await flat(page, '#achPanel');
    assert.match(weekly, /Busy <b>week<\/b>/, 'title shown as text');
    assert.equal(await page.locator('#achPanel b').count(), 0, 'title escaped');
    assert.match(weekly, /Make 3 trades this week/);
    assert.match(weekly, /2 \/ 3/);
    assert.match(weekly, /\+10/);
    assert.match(weekly, /\+35/);
    assert.match(weekly, /Ends Sunday/);
    assert.match(weekly, /Decided Monday morning/);
    assert.match(weekly, /✓ 3 Dec/);
    assert.equal(await page.locator('#achPanel .ach-item.done').count(), 1);
    assert.equal(await page.getAttribute('#achPanel .ach-item[data-code="w_trades_3"] .ach-bar', 'aria-valuenow'), '2');
    assert.equal(await page.$eval('#achPanel .ach-item[data-code="w_trades_3"] .ach-bar > span', (s) => s.style.width), '66.67%');

    // Monthly.
    await tab(page, 'monthly');
    const monthly = await flat(page, '#achPanel');
    assert.match(monthly, /Trader of the month/);
    assert.match(monthly, /2 \/ 3/);
    assert.match(monthly, /\+50/);
    assert.match(monthly, /Ends 31 Dec/);
    assert.match(monthly, /✓ 4 Dec/);

    // Season.
    await tab(page, 'season');
    const season = await flat(page, '#achPanel');
    assert.match(season, /Player of the season/);
    assert.match(season, /2 \/ 3/);
    assert.match(season, /\+150/);
    assert.match(season, /✓ 2 Dec/);
    assert.doesNotMatch(season, /Starts with the new season/);

    // Badges: the grid, the milestones, the trophies.
    await tab(page, 'badges');
    assert.equal(await page.locator('#achPanel .ach-start .ach-badge').count(), 3);
    assert.equal(await page.locator('#achPanel .ach-start .ach-badge.earned').count(), 1);
    assert.match(await flat(page, '#achPanel .ach-start .ach-badge.earned'), /First trade.*1 Dec/);
    assert.match(await flat(page, '#achPanel .ach-badge[data-code="b_watchlist"]'), /Add a club to your watchlist/);
    const net = await flat(page, '#achPanel .ach-ms[data-ladder="net_worth"]');
    assert.match(net, /Net worth 64,200 \/ 100,000/);
    assert.equal(await page.locator('#achPanel .ach-ms[data-ladder="net_worth"] .ach-level').count(), 3);
    assert.equal(await page.locator('#achPanel .ach-ms[data-ladder="net_worth"] .ach-level.earned').count(), 1);
    assert.match(await flat(page, '#achPanel .ach-ms[data-ladder="login_streak"]'), /All levels done/);
    assert.equal(await page.locator('#achPanel .ach-ms[data-ladder="login_streak"] .ach-level.earned').count(), 4);
    assert.match(await flat(page, '#achPanel'), /Top 10/);

    // Clicking the link opens the section again: another my_achievements.
    const before = log.filter((n) => n === 'my_achievements').length;
    await page.click('#navAchievements');
    await page.waitForFunction(() => true);
    for (const end = Date.now() + 8000; Date.now() < end && log.filter((n) => n === 'my_achievements').length === before;) await page.waitForTimeout(50);
    assert.equal(log.filter((n) => n === 'my_achievements').length, before + 1, 'opening the section checks again');
  });
}

// 2. No season yet.
await run('before a season', { session: USER, routes: routes([], { 'rpc/my_achievements': achievements({ started: false }) }) }, async (page) => {
  await shown(page, '#achievements');
  await page.waitForSelector('#achPanel .ach-item', { timeout: 8000 });
  await tab(page, 'season');
  assert.match(await flat(page, '#achPanel'), /Starts with the new season/);
});

// 3. A confirmed trade checks once, pops the reward and refreshes the wallet.
{
  const log = [];
  await run('after a trade', { session: USER, routes: routes(log, {
    'rpc/trade': null,
    'rpc/check_my_achievements': { earned: [{ code: 'w_called_it', title: 'Called it', reward: 35 }] },
  }) }, async (page, calls) => {
    await shown(page, '#achievements');
    await page.waitForFunction(() => typeof teamFor === 'function' && teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
    assert.equal(log.filter((n) => n === 'check_my_achievements').length, 0, 'no check before the trade');
    await page.evaluate((id) => openTrade(id, 'Brentford', '70'), BRENTFORD);
    await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
    await page.waitForFunction(() => !document.getElementById('tradeSubmit').disabled, null, { timeout: 8000 });
    const profilesBefore = calls.filter((c) => c === 'profiles').length;
    await page.fill('#tradeQty', '1');
    await page.click('#tradeSubmit');
    await page.waitForFunction(() => document.getElementById('achPop').textContent === '🏅 Called it! +35 coins', null, { timeout: 8000 });
    await settle(page);
    assert.equal(log.filter((n) => n === 'check_my_achievements').length, 1, 'checked once');
    assert.ok(calls.filter((c) => c === 'profiles').length >= profilesBefore + 2, 'wallet refreshed after the reward');
  });
}

// 4. A failing check never breaks the trade.
await run('check fails', { session: USER, routes: routes([], {
  'rpc/trade': null,
  'rpc/check_my_achievements': withStatus(500, { message: 'boom' }),
}) }, async (page) => {
  await shown(page, '#achievements');
  await page.waitForFunction(() => typeof teamFor === 'function' && teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await page.evaluate((id) => openTrade(id, 'Brentford', '70'), BRENTFORD);
  await page.waitForFunction(() => !document.getElementById('tradeSubmit').disabled, null, { timeout: 8000 });
  await page.click('#tradeSubmit');
  await page.waitForFunction(() => /Trade complete/.test(document.getElementById('tradeMsg').textContent), null, { timeout: 8000 });
  await settle(page);
  assert.equal(await page.textContent('#achPop'), '');
}, /status of 500/);

// 5. The bell.
await run('bell', { session: USER, routes: routes([], { notifications: () => [
  { id: 7, team_id: null, kind: 'achievement', threshold: 35, price: 0, team_name: 'Called <b>it</b>', read: false, created_at: new Date().toISOString() },
] }) }, async (page) => {
  await page.waitForFunction(() => document.getElementById('notifWrap').style.display === '', null, { timeout: 8000 });
  await page.click('#notifBell');
  await page.waitForFunction(() => /coins/.test(document.getElementById('notifList').textContent), null, { timeout: 8000 });
  assert.match(await flat(page, '#notifList'), /🏅 Called <b>it<\/b>: \+35 coins/);
  assert.equal(await page.locator('#notifList b').count(), 0, 'bell title escaped');
});

// 6. Before the SQL has run: no link, no section, no check after a trade.
{
  const log = [];
  await run('rpc missing', { session: USER, routes: routes(log, { 'rpc/my_achievements': MISSING, 'rpc/trade': null }) }, async (page) => {
    await page.waitForFunction(() => document.getElementById('navPortfolio').style.display === '', null, { timeout: 8000 });
    for (const end = Date.now() + 8000; Date.now() < end && !log.includes('my_achievements');) await page.waitForTimeout(50);
    await settle(page);
    assert.ok(!(await page.isVisible('#navAchievements')), 'link hidden');
    assert.ok(!(await page.isVisible('#achievements')), 'section hidden');
    await page.waitForFunction(() => typeof teamFor === 'function' && teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
    await page.evaluate((id) => openTrade(id, 'Brentford', '70'), BRENTFORD);
    await page.waitForFunction(() => !document.getElementById('tradeSubmit').disabled, null, { timeout: 8000 });
    await page.click('#tradeSubmit');
    await page.waitForFunction(() => /Trade complete/.test(document.getElementById('tradeMsg').textContent), null, { timeout: 8000 });
    await settle(page);
    assert.equal(log.filter((n) => n === 'check_my_achievements').length, 0, 'no check when missing');
  }, /status of 404/);
}

// 7. Signed out: the teaser and its Sign in button; hidden when the table is missing.
await run('signed out', { routes: routes([]) }, async (page) => {
  await shown(page, '#navAchievements');
  await shown(page, '#achSignIn');
  assert.match(await flat(page, '#achievements'), /Sign in to earn coins and badges: weekly, monthly and season challenges\./);
  assert.equal(await page.locator('#achTabs').isVisible(), false, 'no tabs signed out');
  await page.click('#achSignIn');
  assert.ok(await page.locator('#authOverlay.open').count(), 'auth box opens');
});
await run('signed out, sql missing', { routes: routes([], { achievements: () => withStatus(404, { code: 'PGRST205', message: "Could not find the table 'public.achievements' in the schema cache" }) }) }, async (page) => {
  await page.waitForSelector('#tableBody tr', { timeout: 8000 });
  await settle(page);
  assert.ok(!(await page.isVisible('#navAchievements')), 'link hidden');
  assert.ok(!(await page.isVisible('#achievements')), 'section hidden');
}, /status of 404/);

// 8. Phone width: no sideways scroll on any tab.
await run('390 px', { session: USER, viewport: { width: 390, height: 844 }, routes: routes([]) }, async (page) => {
  await shown(page, '#achievements');
  await page.waitForSelector('#achPanel .ach-item', { timeout: 8000 });
  for (const t of ['weekly', 'monthly', 'season', 'badges']) {
    await tab(page, t);
    assert.ok(await noSideScroll(page), 'no sideways scroll on ' + t);
  }
  await page.evaluate(() => achPop({ title: 'A very long achievement title that keeps going and going', reward: 35 }));
  assert.ok(await noSideScroll(page), 'no sideways scroll with the pop-up');
});

console.log('ok');
