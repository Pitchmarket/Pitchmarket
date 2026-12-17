// Magnetic buttons and skeleton handoffs. With a mouse, the main buttons
// (hero Play free, the Go Pro plan buttons, the trade box submit) drift up to
// 6px towards a nearby pointer and spring back when it leaves; never on touch
// screens or with reduced motion. While data loads, grey .pm-skel shapes the
// size of the content stand in for "Loading…" text, then crossfade into it
// without the layout jumping. Error states keep their text.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const NAMES = ['Brentford', 'Arsenal', 'Chelsea', 'Everton', 'Fulham', 'Burnley', 'Wolves', 'Leeds United'];
const TEAMS = NAMES.map((name, i) => ({
  id: 'aaaaaaaa-0000-0000-0000-00000000000' + (i + 1), name, league: 'epl', league_label: 'Premier League',
  tier: 'EPL', price: 70 + i, chg: i % 2 ? 1.5 : -0.5, league_order: 1, closed: false, ucl_stage: null,
}));
// A full Premier League (20 clubs): the table skeleton has 20 rows, so it doesn't jump.
const TEAMS20 = Array.from({ length: 20 }, (_, i) => ({
  id: 'bbbbbbbb-0000-0000-0000-' + String(i + 1).padStart(12, '0'), name: NAMES[i] || 'Club ' + (i + 1), league: 'epl', league_label: 'Premier League',
  tier: 'EPL', price: 70 + i, chg: i % 2 ? 1.5 : -0.5, league_order: 1, closed: false, ucl_stage: null,
}));
const LIST = [
  { league_id: 1, name: 'Sunday League', type: 'classic', is_owner: true, member_count: 3, colour: null, emblem: null },
  { league_id: 2, name: 'Office', type: 'classic', is_owner: false, member_count: 12, colour: null, emblem: null },
];
const ACH = {
  earned_now: [],
  weekly: { week_end: '2026-12-20', items: [
    { code: 'w_trades_3', title: 'Busy week', description: 'Make 3 trades this week', tier: 'easy', reward: 10, progress: 2, target: 3, done: false, earned_at: null, decided_monday: false },
  ] },
  monthly: { month: '2026-12', ends: '2026-12-31', items: [] },
  season: { started: false, items: [] },
  badges: [], milestones: [], trophies: [],
};
const delayed = (ms, reply) => async () => { await sleep(ms); return typeof reply === 'function' ? reply() : reply; };
const never = () => new Promise(() => {});
const signedIn = (over = {}) => ({
  teams: () => TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [],
  achievements: () => [{ code: 'b_first_trade' }],
  'rpc/my_leagues': () => LIST,
  'rpc/my_achievements': () => ACH,
  'rpc/check_my_achievements': () => ({ earned: [] }),
  ...over,
});

// allow: console errors expected in that case (e.g. the 500 replies).
async function run(name, opts, fn, allow = /^$/) {
  const { page, errors, browser } = await openPage(URL_, opts);
  try {
    await fn(page);
    assert.deepEqual(errors.filter((e) => !allow.test(e)), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// The x offset of an element's computed transform, or 'none'.
const shift = (page, sel) => page.$eval(sel, (el) => {
  const t = getComputedStyle(el).transform;
  if (t === 'none') return 'none';
  const m = new DOMMatrixReadOnly(t);
  return { x: m.m41, y: m.m42 };
});
// Moves the mouse 20px left of the element's left edge, at its vertical centre.
async function nearLeft(page, sel) {
  await page.$eval(sel, (el) => el.scrollIntoView({ block: 'center', behavior: 'instant' }));
  const b = await page.locator(sel).boundingBox();
  await page.mouse.move(b.x - 20, b.y + b.height / 2, { steps: 4 });
  await page.waitForTimeout(350);
  return b;
}

// ----- Magnet -----
await run('magnet desktop', { routes: { teams: () => TEAMS } }, async (page) => {
  await page.waitForSelector('#heroBtn1[data-magnet]', { timeout: 8000 });
  const b = await nearLeft(page, '#heroBtn1');
  const s = await shift(page, '#heroBtn1');
  assert.notEqual(s, 'none', 'a transform is set');
  assert.ok(s.x < -0.5, 'pulled left, towards the pointer: ' + s.x);
  assert.ok(Math.hypot(s.x, s.y) <= 6.01, 'at most 6px: ' + JSON.stringify(s));
  await page.mouse.move(b.x - 220, b.y + b.height / 2, { steps: 2 });
  await page.waitForFunction(() => {
    const t = getComputedStyle(document.getElementById('heroBtn1')).transform;
    if (t === 'none') return true;
    const m = new DOMMatrixReadOnly(t);
    return Math.abs(m.m41) < 0.01 && Math.abs(m.m42) < 0.01;
  }, null, { timeout: 400, polling: 20 });
});

await run('magnet touch', { routes: { teams: () => TEAMS }, contextOptions: { hasTouch: true, isMobile: true } }, async (page) => {
  await page.waitForSelector('#tableBody tr:not(.sk-row)', { timeout: 8000 });
  await nearLeft(page, '#heroBtn1');
  assert.equal(await shift(page, '#heroBtn1'), 'none');
  assert.equal(await page.$eval('#heroBtn1', (el) => el.hasAttribute('data-magnet')), false, 'not magnetized');
});

await run('magnet reduced', { routes: { teams: () => TEAMS }, contextOptions: { reducedMotion: 'reduce' } }, async (page) => {
  await page.waitForSelector('#tableBody tr:not(.sk-row)', { timeout: 8000 });
  await nearLeft(page, '#heroBtn1');
  assert.equal(await shift(page, '#heroBtn1'), 'none');
});

await run('magnet buttons', { routes: { teams: () => TEAMS } }, async (page) => {
  await page.waitForSelector('#tableBody tr:not(.sk-row)', { timeout: 8000 });
  assert.ok(await page.$eval('#heroBtn1', (el) => el.hasAttribute('data-magnet')), 'Play free');
  assert.ok(await page.$eval('#tradeSubmit', (el) => el.hasAttribute('data-magnet')), 'trade submit');
  const pro = await page.$$eval('#proGrid .pro-btn', (bs) => bs.map((b) => b.hasAttribute('data-magnet')));
  assert.ok(pro.length >= 2, 'plan buttons found: ' + pro.length);
  assert.ok(pro.every(Boolean), 'every plan button: ' + pro);
  // The plans redraw (sign-in state, plan checks): still magnetized.
  await page.evaluate(() => renderPlans());
  assert.ok(await page.$$eval('#proGrid .pro-btn', (bs) => bs.every((b) => b.hasAttribute('data-magnet'))), 'after a redraw');
});

// ----- Skeletons -----
await run('skeletons while loading', { routes: { teams: delayed(1500, TEAMS20) } }, async (page) => {
  await page.waitForSelector('#tableBody tr', { timeout: 8000 });
  await page.waitForTimeout(200);
  const r = await page.evaluate(() => ({
    rows: [...document.querySelectorAll('#tableBody tr')].filter((tr) => tr.querySelector('.pm-skel')).length,
    hero: !!document.querySelector('.hero-chart .pm-skel'),
    cw: !!document.querySelector('#spotlight .cupwatch .pm-skel'),
    text: /Loading (the )?market/.test(document.body.innerText),
    height: document.querySelector('.mx-table').getBoundingClientRect().height,
    loaded: teamsLoaded,
  }));
  assert.equal(r.loaded, false, 'still waiting for the clubs');
  assert.equal(r.rows, 20, 'table skeleton rows');
  assert.ok(r.hero, 'hero chart skeleton');
  assert.ok(r.cw, 'club of the week skeleton');
  assert.ok(!r.text, 'no "Loading market…" text');

  await page.waitForFunction(() => document.querySelectorAll('#tableBody tr:not(.sk-row)').length === 20, null, { timeout: 8000 });
  await page.waitForTimeout(400);
  const after = await page.evaluate(() => ({
    skel: document.querySelectorAll('.pm-skel').length,
    height: document.querySelector('.mx-table').getBoundingClientRect().height,
    title: document.getElementById('heroChartTitle').textContent,
    cw: document.getElementById('cwName').textContent,
  }));
  assert.equal(after.skel, 0, 'no skeletons left');
  assert.ok(Math.abs(after.height - r.height) < 40, 'table height ' + r.height + ' -> ' + after.height);
  assert.match(after.title, /PREMIER LEAGUE/);
  assert.ok(after.cw.length > 0 && !/Loading/.test(after.cw), 'club of the week filled: ' + after.cw);
});

await run('skeletons leagues', {
  session: USER,
  routes: signedIn({ 'rpc/my_leagues': delayed(1000, LIST) }),
}, async (page) => {
  await page.waitForSelector('#lbTabLeagues', { timeout: 8000 });
  await page.click('#lbTabLeagues');
  await page.waitForSelector('#lgList .pm-skel', { timeout: 3000 });
  assert.doesNotMatch(await page.textContent('#lgList'), /Loading/, 'no loading text');
  const lgBefore = await page.$eval('#lgList', (el) => el.getBoundingClientRect().height);
  await page.waitForSelector('#lgList .lg-item', { timeout: 8000 });
  await page.waitForTimeout(300);
  assert.equal(await page.$$eval('#lgList .pm-skel', (s) => s.length), 0, 'leagues skeleton gone');
  const lgAfter = await page.$eval('#lgList', (el) => el.getBoundingClientRect().height);
  assert.ok(Math.abs(lgAfter - lgBefore) < 40, 'leagues list height ' + lgBefore + ' -> ' + lgAfter);
});

await run('skeletons achievements', {
  session: USER,
  routes: signedIn({ 'rpc/my_achievements': delayed(1500, ACH) }),
}, async (page) => {
  // The panel shows its skeleton as soon as the section appears (before or
  // while my_achievements is asked for).
  await page.waitForSelector('#achPanel .pm-skel', { state: 'attached', timeout: 8000 });
  await page.waitForFunction(() => { const el = document.getElementById('navAchievements'); return el && el.offsetParent !== null; }, null, { timeout: 8000 });
  await page.click('#navAchievements');
  assert.ok(await page.$$eval('#achPanel .pm-skel', (s) => s.length) > 0, 'skeleton while loading');
  assert.doesNotMatch(await page.textContent('#achPanel'), /Loading/, 'no loading text');
  const before = await page.$eval('#achPanel', (el) => el.getBoundingClientRect().height);
  await page.waitForSelector('#achPanel .ach-item', { timeout: 8000 });
  await page.waitForTimeout(300);
  assert.equal(await page.$$eval('#achPanel .pm-skel', (s) => s.length), 0, 'achievements skeleton gone');
  const after = await page.$eval('#achPanel', (el) => el.getBoundingClientRect().height);
  assert.ok(Math.abs(after - before) < 40, 'achievements panel height ' + before + ' -> ' + after);
});

await run('error keeps text', {
  session: USER,
  routes: signedIn({ 'rpc/my_achievements': () => withStatus(500, { message: 'boom' }), 'rpc/my_leagues': () => withStatus(500, { message: 'boom' }) }),
}, async (page) => {
  await page.waitForFunction(() => { const el = document.getElementById('navAchievements'); return el && el.offsetParent !== null; }, null, { timeout: 8000 });
  await page.click('#navAchievements');
  await page.waitForFunction(() => /Couldn't load achievements right now/.test(document.getElementById('achPanel').textContent), null, { timeout: 8000 });
  assert.equal(await page.$$eval('#achPanel .pm-skel', (s) => s.length), 0, 'no skeleton with the error');
  await page.click('#lbTabLeagues');
  await page.waitForFunction(() => /Couldn't load your leagues/.test(document.getElementById('lgList')?.textContent || ''), null, { timeout: 8000 });
  assert.equal(await page.$$eval('#lgList .pm-skel', (s) => s.length), 0, 'no skeleton with the leagues error');
}, /status of 500/);

// Skeleton parts wider than the screen (the check in tests/browser/phone-nav.mjs,
// limited to the skeletons and the boxes holding them: at 320 the newspaper
// theme's "Achievements" heading already overflows, with or without them).
const SKEL_AREAS = '#tableBody, .hero-chart, #spotlight .cupwatch, #lgList, #achPanel, .pm-skel';
const offScreen = (page) => page.evaluate((areas) => {
  const W = document.documentElement.clientWidth;
  const clips = (el) => { for (let a = el.parentElement; a && a !== document.body; a = a.parentElement) { if (getComputedStyle(a).overflowX !== 'visible') return true; } return false; };
  const inArea = (el) => !!el.closest(areas);
  return [...document.body.querySelectorAll('*')].filter((el) => {
    const r = el.getBoundingClientRect();
    return inArea(el) && r.width > 0 && r.height > 0 && (r.right > W + 0.5 || r.left < -0.5) && !clips(el);
  }).map((el) => el.tagName + (el.id ? '#' + el.id : '') + (typeof el.className === 'string' && el.className ? '.' + el.className.split(' ')[0] : '')).slice(0, 5);
}, SKEL_AREAS);

await run('no overflow', {
  viewport: { width: 320, height: 640 }, session: USER,
  routes: signedIn({ teams: never, 'rpc/my_leagues': never, 'rpc/my_achievements': never }),
}, async (page) => {
  await page.waitForSelector('#tableBody .pm-skel', { timeout: 8000 });
  await page.click('#mNavLeagues');
  await page.waitForSelector('#lgList .pm-skel', { timeout: 8000 });
  await page.evaluate(() => { achLoad(); document.getElementById('achievements').scrollIntoView(); });
  await page.waitForSelector('#achPanel .pm-skel', { timeout: 8000 });
  const themes = await page.evaluate(() => Object.keys(THEMES));
  assert.ok(themes.length >= 10, 'themes found');
  for (const t of themes) {
    await page.evaluate((t) => applyTheme(t), t);
    assert.deepEqual(await offScreen(page), [], t + ': off screen');
  }
});

console.log('ok');
