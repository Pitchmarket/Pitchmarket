// H2H leagues on the page: creating one, the H2H table (own row highlighted),
// This week's matchups, Recent results, the empty states, and phones.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const profile = () => ({ coin_balance: 2000, display_name: 'Fan' });
const plan = (tier) => () => ({ tier, source: 'stripe', has_subscription: true });

const LIST = [
  { league_id: 1, name: 'Rivals', type: 'h2h', is_owner: true, member_count: 4, colour: null, emblem: null },
  { league_id: 2, name: 'Office', type: 'classic', is_owner: false, member_count: 3, colour: null, emblem: null },
];
const MEMBERS = [
  { member_id: 11, display_name: 'Fan', tier: 'ultimate', is_owner: true, is_me: true, joined_at: '2026-11-01T10:00:00Z' },
  { member_id: 12, display_name: '<b>Bold</b>', tier: 'pro', is_owner: false, is_me: false, joined_at: '2026-11-02T10:00:00Z' },
  { member_id: 13, display_name: 'Sam', tier: 'free', is_owner: false, is_me: false, joined_at: '2026-11-03T10:00:00Z' },
  { member_id: 14, display_name: 'Ann', tier: 'free', is_owner: false, is_me: false, joined_at: '2026-11-04T10:00:00Z' },
];
const detail = (over = {}) => ({ id: 1, name: 'Rivals', type: 'h2h', is_owner: true, invite_code: 'ABC234',
  colour: null, emblem: null, season_started: true, members: MEMBERS, ...over });
const TABLE = [
  { rank: 1, member_id: 12, display_name: '<b>Bold</b>', tier: 'pro', played: 3, won: 2, drawn: 1, lost: 0, points: 7, pct_total: 8.5 },
  { rank: 2, member_id: 11, display_name: 'Fan', tier: 'ultimate', played: 3, won: 1, drawn: 1, lost: 1, points: 4, pct_total: 2.25 },
  { rank: 3, member_id: 13, display_name: 'Sam', tier: 'free', played: 2, won: 0, drawn: 0, lost: 2, points: 0, pct_total: -1.4 },
  { rank: 3, member_id: 14, display_name: 'Ann', tier: 'free', played: 2, won: 0, drawn: 0, lost: 2, points: 0, pct_total: -1.4 },
];
const fx = (home, away, home_pct, away_pct, home_points, away_points, extra = {}) =>
  ({ home, away, home_pct, away_pct, home_points, away_points, ...extra });
const MATCHUPS = {
  current: { week_end: '2027-01-17', fixtures: [fx('<b>Bold</b>', 'Sam'), fx('Fan', 'Ann'), fx('Zed', null)] },
  recent: [
    { week_end: '2027-01-10', status: 'scored', fixtures: [
      fx('<b>Bold</b>', 'Fan', 3.1, -1, 3, 0, { past_pct: null }),
      fx('Sam', null, 0.5, null, 0, null, { past_pct: 1.25 }),
      fx('Ann', 'Gone', 2, null, 3, null, { past_pct: 0 }),
      fx('Left', 'Fan', null, 4, null, 3, { past_pct: 2 }),
      fx('Old', 'Older', null, null, null, null, { past_pct: null }),
      // Playing past self, and gone by the end of the week.
      fx('X', null, null, null, null, null),
    ] },
    { week_end: '2027-01-03', status: 'void', fixtures: [fx('Fan', 'Sam', null, null, null, null, { past_pct: null })] },
    // Before supabase-leagues-2.sql sent past_pct: no number.
    { week_end: '2026-12-27', status: 'scored', fixtures: [fx('Fan', 'Sam', 1, 1, 1, 1), fx('Ann', null, 2, null, 3, null)] },
  ],
};

function routes(log, over = {}) {
  const rec = (name, reply) => async (req) => { log.push({ name, body: req.postDataJSON() }); return typeof reply === 'function' ? reply(req.postDataJSON()) : reply; };
  return {
    profiles: profile, watchlist: () => [], 'rpc/my_plan': plan('pro'),
    'rpc/my_leagues': rec('my_leagues', LIST),
    'rpc/league_detail': rec('league_detail', (b) => b.p_league === 2 ? detail({ id: 2, name: 'Office', type: 'classic', is_owner: false, invite_code: null }) : detail()),
    'rpc/league_classic_table': rec('league_classic_table', [{ rank: 1, member_id: 11, display_name: 'Fan', tier: 'pro', pct: 1 }]),
    'rpc/league_h2h_table': rec('league_h2h_table', TABLE),
    'rpc/league_h2h_matchups': rec('league_h2h_matchups', MATCHUPS),
    'rpc/league_player_of_week': rec('league_player_of_week', []),
    'rpc/create_league': rec('create_league', 3),
    ...Object.fromEntries(Object.entries(over).map(([k, v]) => [k, rec(k.replace('rpc/', ''), v)])),
  };
}

async function run(name, opts, fn, { allow500 = false } = {}) {
  const { page, errors, browser } = await openPage(URL_, opts);
  try {
    await page.waitForSelector('#lbTabLeagues', { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors.filter((e) => !(allow500 && /status of 500/.test(e))), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const texts = (page, sel) => page.$$eval(sel, (els) => els.map((e) => e.textContent.replace(/\s+/g, ' ').trim()));
const count = (log, n) => log.filter((c) => c.name === n).length;
const textIs = (page, sel, re) => page.waitForFunction(([sel, src]) => new RegExp(src).test(document.querySelector(sel)?.textContent || ''), [sel, re.source], { timeout: 8000 });
async function openLeague(page, id) {
  await page.click('#lbTabLeagues');
  await page.waitForSelector('.lg-item[data-league="' + id + '"]', { timeout: 8000 });
  await page.click('.lg-item[data-league="' + id + '"]');
  await page.waitForSelector('#lgViewName', { timeout: 8000 });
}

// 1. Creating an H2H league sends p_type 'h2h' and opens it as H2H.
{
  const log = [];
  await run('create h2h', { session: USER, routes: routes(log, { 'rpc/league_detail': detail({ id: 3 }) }) }, async (page) => {
    await page.click('#lbTabLeagues');
    await page.waitForFunction(() => !document.getElementById('lgCreateBtn').disabled, null, { timeout: 8000 });
    assert.ok(!(await page.isDisabled('input[name="lgType"][value="h2h"]')), 'H2H selectable');
    assert.ok(!(await page.isVisible('#lgCreate .soon-tag')), 'no Coming soon');
    await page.fill('#lgCreateName', 'Rivals');
    await page.check('input[name="lgType"][value="h2h"]');
    await page.click('#lgCreateBtn');
    await page.waitForSelector('#lgTable tbody tr', { timeout: 8000 });
    assert.deepEqual(log.find((c) => c.name === 'create_league').body, { p_name: 'Rivals', p_type: 'h2h' });
    // League 3 isn't in the list yet: the type comes from league_detail.
    assert.deepEqual(log.find((c) => c.name === 'league_h2h_table').body, { p_league: 3 });
    assert.equal(count(log, 'league_classic_table'), 0, 'no Classic table for an H2H league');
  });
}

// 2. The server can't make H2H leagues yet: its message, and H2H back to "Coming soon".
{
  const log = [];
  await run('h2h refused', { session: USER, routes: routes(log, {
    'rpc/create_league': () => { throw 'Only Classic leagues can be created for now.'; },
  }) }, async (page) => {
    await page.click('#lbTabLeagues');
    await page.waitForFunction(() => !document.getElementById('lgCreateBtn').disabled, null, { timeout: 8000 });
    await page.fill('#lgCreateName', 'Rivals');
    await page.check('input[name="lgType"][value="h2h"]');
    await page.click('#lgCreateBtn');
    await textIs(page, '#lgCreateMsg', /^Only Classic leagues can be created for now\.$/);
    assert.ok(await page.isDisabled('input[name="lgType"][value="h2h"]'), 'H2H disabled after the refusal');
    assert.ok(await page.isChecked('input[name="lgType"][value="classic"]'), 'Classic chosen');
    assert.ok(await page.isVisible('#lgCreate .soon-tag'), 'Coming soon shown');
  }, { allow500: true });
}

// 3. The H2H league view: table, own row, this week, recent results, escaping.
{
  const log = [];
  await run('h2h view', { session: USER, routes: routes(log) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('#lgTable tbody tr', { timeout: 8000 });
    assert.deepEqual(log.find((c) => c.name === 'league_h2h_table').body, { p_league: 1 });
    assert.deepEqual(log.find((c) => c.name === 'league_h2h_matchups').body, { p_league: 1 });
    assert.equal(count(log, 'league_classic_table'), 0, 'no Classic table');
    assert.match(await page.textContent('#lgView .lg-sub'), /^H2H league/);
    assert.deepEqual(await texts(page, '#lgTable thead th'), ['#', 'Player', 'P', 'W', 'D', 'L', 'Pts', '%']);
    const cells = (sel) => page.$$eval(sel, (trs) => trs.map((tr) => [...tr.cells].map((c) => c.textContent.trim()).join(' | ')));
    const rows = await cells('#lgTable tbody tr');
    assert.deepEqual(rows, [
      '1 | <b>Bold</b>PRO | 3 | 2 | 1 | 0 | 7 | +8.50%',
      '2 | FanULTIMATE | 3 | 1 | 1 | 1 | 4 | +2.25%',
      '3 | Sam | 2 | 0 | 0 | 2 | 0 | -1.40%',
      '3 | Ann | 2 | 0 | 0 | 2 | 0 | -1.40%',
    ]);
    assert.deepEqual(await cells('#lgTable tbody tr.lg-me'), [rows[1]], 'own row highlighted');
    const meBg = await page.$eval('#lgTable tr.lg-me td:nth-child(2)', (el) => getComputedStyle(el).backgroundColor);
    const otherBg = await page.$eval('#lgTable tbody tr:first-child td:nth-child(2)', (el) => getComputedStyle(el).backgroundColor);
    assert.notEqual(meBg, otherBg, 'own row looks different');

    // This week
    assert.match(await page.textContent('#lgThisWeek .lg-week'), /Week to Sun 17 Jan/);
    assert.deepEqual(await texts(page, '#lgThisWeek .lg-fx'), ['<b>Bold</b> v Sam', 'Fan v Ann', 'Zed v their own last week']);

    // Recent results
    const weeks = await page.$$('#lgRecent > .lg-lines > li');
    assert.equal(weeks.length, 3);
    assert.match(await weeks[0].textContent(), /Week to Sun 10 Jan/);
    assert.deepEqual(await texts(page, '#lgRecent > .lg-lines > li:nth-child(1) .lg-fx'), [
      '<b>Bold</b> +3.10% 3 pts v Fan -1.00% 0 pts',
      'Sam +0.50% 0 pts v own last week +1.25%',
      'Ann +2.00% 3 pts v own last week 0.00% (Gone left)',
      'Fan +4.00% 3 pts v own last week +2.00% (Left left)',
      'Old v Older No result (both left).',
      'X v their own last week No result (left).',
    ]);
    assert.match((await weeks[1].textContent()).replace(/\s+/g, ' '), /Week to Sun 3 Jan\s*No result this week \(the weekly save didn't run\)\./);
    assert.equal(await page.locator('#lgRecent > .lg-lines > li:nth-child(2) .lg-fx').count(), 0, 'no fixtures shown for a void week');
    assert.deepEqual(await texts(page, '#lgRecent > .lg-lines > li:nth-child(3) .lg-fx'), [
      'Fan +1.00% 1 pt v Sam +1.00% 1 pt',
      'Ann +2.00% 3 pts v their own last week',
    ]);
    assert.equal(await page.locator('#lgView b').count(), 0, 'names escaped');
    // Player of the week still shown.
    assert.match(await page.textContent('#lgPotw'), /The first result appears/);
  });
}

// 4. No fixtures this week: on Monday (UK time) they're still to come;
// from Tuesday this week has none (the Monday save didn't run, or the season's first matchweek hasn't begun). No results yet, and before the season.
// The browser is in Los Angeles, so its own weekday differs from the UK's.
const at = (iso) => ({ timezoneId: 'America/Los_Angeles', setup: (page) => page.clock.setFixedTime(new Date(iso)) });
for (const [name, iso, re] of [
  // Monday 00:30 UK (Sunday afternoon in Los Angeles).
  ['no pairings yet (Monday)', '2026-11-30T00:30:00Z', /^This week's matchups appear on Monday morning\.$/],
  // Tuesday 00:30 UK (still Monday in Los Angeles).
  ['no pairings (Tuesday)', '2026-12-01T00:30:00Z', /^No H2H matchups this week\. The next ones appear on Monday morning\.$/],
  // Sunday 23:30 UK.
  ['no pairings (Sunday)', '2026-11-29T23:30:00Z', /^No H2H matchups this week\. The next ones appear on Monday morning\.$/],
]) {
  const log = [];
  await run(name, { session: USER, ...at(iso), routes: routes(log, {
    'rpc/league_h2h_matchups': { current: null, recent: [] },
  }) }, async (page) => {
    await openLeague(page, 1);
    await textIs(page, '#lgThisWeek', re);
    assert.match(await page.textContent('#lgRecent'), /No results yet\./);
  });
}
{
  const log2 = [];
  await run('pre-season', { session: USER, routes: routes(log2, {
    'rpc/league_detail': detail({ season_started: false }),
    'rpc/league_h2h_table': [], 'rpc/league_h2h_matchups': { current: null, recent: [] },
  }) }, async (page) => {
    await openLeague(page, 1);
    await textIs(page, '#lgThisWeek', /^Scoring starts when the new season starts\.$/);
    assert.match(await page.textContent('#lgRecent'), /^Scoring starts when the new season starts\.$/);
    const tableCard = await page.textContent('#lgView .lg-grid > .lg-side:first-child > .lg-card:first-child');
    assert.match(tableCard, /H2H table\s*Scoring starts when the new season starts\./);
  });
  const log3 = [];
  await run('matchups fail', { session: USER, routes: routes(log3, {
    'rpc/league_h2h_matchups': () => { throw 'boom'; },
  }) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('#lgTable tbody tr', { timeout: 8000 });
    assert.match(await page.textContent('#lgThisWeek'), /Couldn't load this week's matchups/);
    assert.match(await page.textContent('#lgRecent'), /Couldn't load recent results/);
  }, { allow500: true });
}

// 5. A Classic league still uses the Classic table and no H2H calls.
{
  const log = [];
  await run('classic unchanged', { session: USER, routes: routes(log) }, async (page) => {
    await openLeague(page, 2);
    await page.waitForSelector('#lgTable tbody tr', { timeout: 8000 });
    assert.match(await page.textContent('#lgView'), /Table · % gained since joining/);
    assert.equal(count(log, 'league_h2h_table') + count(log, 'league_h2h_matchups'), 0, 'no H2H calls');
    assert.equal(await page.locator('#lgThisWeek, #lgRecent').count(), 0, 'no H2H sections');
  });
}

// 6. Phones: no sideways scroll; the % column is hidden.
const wide = (page) => page.evaluate(() => [...document.querySelectorAll('body *')].filter((el) => {
  if (el.tagName === 'CANVAS') return false;
  const r = el.getBoundingClientRect();
  if (!r.width || r.right <= innerWidth + 0.5 || getComputedStyle(el).position === 'fixed') return false;
  for (let a = el.parentElement; a && a !== document.body; a = a.parentElement) {
    const cs = getComputedStyle(a);
    if (cs.overflowX !== 'visible' || cs.position === 'fixed') return false;
  }
  return true;
}).map((el) => el.tagName + '#' + el.id + '.' + el.className));
for (const width of [320, 390]) {
  const log = [];
  const long = 'Maximilian_Longname_Without_Any_Spaces_99';
  await run('phone ' + width, { viewport: { width, height: 844 }, session: USER, routes: routes(log, {
    'rpc/league_h2h_table': [{ ...TABLE[0], display_name: long, tier: 'ultimate', played: 38, won: 30, drawn: 8, lost: 0, points: 98, pct_total: -12345.67 }, ...TABLE.slice(1)],
    'rpc/league_h2h_matchups': { current: { week_end: '2027-01-17', fixtures: [fx(long, long)] },
      recent: [{ week_end: '2027-01-10', status: 'scored', fixtures: [fx(long, long, -1234.56, 1234.56, 0, 3, { past_pct: null }), fx(long, 'Gone', 1, null, 3, null, { past_pct: -99.99 })] }] },
  }) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('#lgTable tbody tr', { timeout: 8000 });
    assert.ok(!(await page.isVisible('#lgTable thead th.lg-h2h-pct')), '% column hidden');
    assert.deepEqual(await wide(page), [], 'league view not wider than the screen');
    // (At 320 px the page is already 331 px wide before any league is open; the brief asks for 390.)
    if (width === 390) assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390, 'no sideways scroll at 390');
  });
}

console.log('ok');
