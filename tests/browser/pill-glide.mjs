// Tap pill glide: on every row of tabs, the active marker is one element
// (.pm-pill) that slides and resizes to the tapped tab instead of jumping.
// It draws each theme's own marker (an underline in most themes, a filled
// block in FIFA, Retro and Matchday, the bottom menu's top bar), so the tab itself no
// longer does. Off for reduced motion; follows rebuilds and resizes.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const club = (n, league, label, order) => ({ id: 'aaaaaaaa-0000-0000-0000-00000000000' + n, name: 'Club ' + n, league, league_label: label, tier: 'X', price: 50 + n, chg: 0, league_order: order, closed: false, ucl_stage: null });
const TEAMS = [
  club(1, 'epl', 'Premier League', 1), club(2, 'laliga', 'La Liga', 2), club(3, 'seriea', 'Serie A', 3),
  club(4, 'bundesliga', 'Bundesliga', 4), club(5, 'ligue1', 'Ligue 1', 5), club(6, 'championship', 'Championship', 6),
];
const routes = {
  teams: () => TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  holdings: () => [],
  trades: () => [],
  bets: () => [],
  watchlist: () => [],
  notifications: () => [],
};

async function run(name, opts, fn) {
  const { page, errors, browser } = await openPage(BASE, { routes, ...opts });
  try {
    if (opts.reduced) await page.emulateMedia({ reducedMotion: 'reduce' });
    await page.waitForFunction(() => document.querySelectorAll('#tableBody tr:not(.sk-row)').length >= 1, null, { timeout: 8000 });
    await page.waitForTimeout(300);
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// The pill and the active item of a row, as boxes, plus what's needed to judge them.
const measure = (page, row, active) => page.evaluate(([row, active]) => {
  const r = document.querySelector(row);
  const pills = r.querySelectorAll('.pm-pill');
  const a = r.querySelector(active);
  const box = (el) => { const b = el.getBoundingClientRect(); return { x: b.left, y: b.top, w: b.width, h: b.height, r: b.right, b: b.bottom }; };
  const p = pills[0];
  return {
    count: pills.length,
    pill: p ? box(p) : null,
    item: a ? box(a) : null,
    opacity: p ? getComputedStyle(p).opacity : null,
    running: p ? p.getAnimations().length : 0,
  };
}, [row, active]);

// The pill sits on the active item: same centre, inside its box; full width unless `inset`.
function assertAligned(m, what, { inset = false } = {}) {
  assert.equal(m.count, 1, what + ': exactly one pill (' + m.count + ')');
  assert.ok(m.item, what + ': has an active item');
  const { pill: p, item: i } = m;
  assert.ok(Math.abs((p.x + p.w / 2) - (i.x + i.w / 2)) <= 1, what + ': centred on the active item ' + JSON.stringify(m));
  if (!inset) assert.ok(Math.abs(p.w - i.w) <= 1, what + ': as wide as the active item ' + JSON.stringify(m));
  assert.ok(p.y >= i.y - 1 && p.b <= i.b + 1, what + ': inside the active item vertically ' + JSON.stringify(m));
  assert.equal(m.opacity, '1', what + ': shown');
}
const rest = (page) => page.waitForTimeout(400);

// 1. Explorer: the pill sits under the active league, glides to the next one,
//    follows a rebuild of the tabs and a resize.
await run('explorer pill', {}, async (page) => {
  await rest(page);
  assertAligned(await measure(page, '#tabBar', '.tab-btn.active'), 'at load');
  const [from, to] = await page.$$eval('#tabBar .tab-btn', (els) => [els[0], els[2]].map((e) => e.getBoundingClientRect().left));
  await page.click('#tabBar .tab-btn:nth-of-type(3)');
  await page.waitForTimeout(60);
  const mid = await measure(page, '#tabBar', '.tab-btn.active');
  assert.ok(mid.pill.x > from + 0.5 && mid.pill.x < to - 0.5, 'mid-way between the tabs: ' + JSON.stringify({ from, to, x: mid.pill.x }));
  await rest(page);
  assertAligned(await measure(page, '#tabBar', '.tab-btn.active'), 'after the glide');

  // after rebuild: the bar's HTML is replaced; still one pill, under the active tab.
  await page.evaluate(() => buildTabs());
  await rest(page);
  assertAligned(await measure(page, '#tabBar', '.tab-btn.active'), 'after rebuild');
  await page.click('#tabBar .tab-btn:nth-of-type(2)');
  await rest(page);
  assertAligned(await measure(page, '#tabBar', '.tab-btn.active'), 'click after rebuild');

  // after resize: the bar wraps at 375; the pill moves at once, no animation.
  await page.click('#tabBar .tab-btn:nth-of-type(5)');
  await rest(page);
  await page.setViewportSize({ width: 375, height: 760 });
  await page.waitForTimeout(80);
  const m = await measure(page, '#tabBar', '.tab-btn.active');
  assert.equal(m.running, 0, 'resize is not animated');
  assertAligned(m, 'after resize');

  // Across lines it fades out and back in instead of flying diagonally.
  const lines = await page.$$eval('#tabBar .tab-btn', (els) => els.map((e) => Math.round(e.getBoundingClientRect().top)));
  const other = lines.findIndex((y) => y !== lines[4]);
  assert.ok(other >= 0, 'the bar wraps at 375: ' + lines);
  await page.click('#tabBar .tab-btn:nth-of-type(' + (other + 1) + ')');
  await page.waitForTimeout(40);
  const jump = await measure(page, '#tabBar', '.tab-btn.active');
  assert.ok(Number(jump.opacity) < 1, 'fades across lines (' + jump.opacity + ')');
  await rest(page);
  assertAligned(await measure(page, '#tabBar', '.tab-btn.active'), 'after a line jump');
});

// 2. Every tab row has one pill on its active item.
await run('rows covered', { session: USER }, async (page) => {
  // Achievements (shown as if its data had arrived).
  await page.evaluate(() => { document.getElementById('achievements').style.display = 'block'; document.getElementById('achBody').hidden = false; });
  await rest(page);
  assertAligned(await measure(page, '#achTabs', '.tab-btn.active'), '#achTabs');
  await page.click('#achTabs [data-tab="badges"]');
  await rest(page);
  assertAligned(await measure(page, '#achTabs', '.tab-btn.active'), '#achTabs after a tap');

  assertAligned(await measure(page, '#leaderboard .lb-tabs', '.tab-btn.active'), 'leaderboard');
  await page.click('#lbTabLeagues');
  await rest(page);
  assertAligned(await measure(page, '#leaderboard .lb-tabs', '.tab-btn.active'), 'leaderboard after a tap');
  // aria: the tapped tab is still marked selected.
  assert.equal(await page.getAttribute('#lbTabLeagues', 'aria-selected'), 'true', 'aria-selected kept');
  assert.equal(await page.getAttribute('#lbTabOverall', 'aria-selected'), 'false', 'aria-selected kept (other)');
  assert.equal(await page.getAttribute('#achTabs [data-tab="badges"]', 'aria-selected'), 'true', 'aria-selected kept (achievements)');
  assert.equal(await page.getAttribute('#achTabs .tab-btn:first-child', 'role'), 'tab', 'role kept');

  assertAligned(await measure(page, '.ka-tabs', '.ka-tab.active'), 'kickabout');
  // Moved the way the tab's click handler does (the game itself needs data this test doesn't stub).
  await page.evaluate(() => { document.querySelectorAll('.ka-tab').forEach((t) => t.classList.remove('active')); document.querySelector('.ka-tab[data-game="linkup"]').classList.add('active'); });
  await rest(page);
  assertAligned(await measure(page, '.ka-tabs', '.ka-tab.active'), 'kickabout after a tap');

  // The trade box: Buy / Sell / Trade with levels, then Under / Over. The pill takes the side's colour.
  await page.waitForFunction(() => typeof teamFor === 'function' && teamFor('aaaaaaaa-0000-0000-0000-000000000001'), null, { timeout: 8000 });
  await page.click('#tableBody .buy-btn');
  await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
  await rest(page);
  assertAligned(await measure(page, '#tradeOverlay .trade-tabs', '.trade-tab.active'), 'trade tabs');
  const tone = () => page.evaluate(() => {
    const row = document.querySelector('#tradeOverlay .trade-tabs');
    return [row.dataset.tone, getComputedStyle(row.querySelector('.pm-pill')).borderTopColor, getComputedStyle(document.getElementById('tabBuy')).borderTopColor];
  });
  const buy = await tone();
  assert.equal(buy[0], 'buy', 'buy tone');
  await page.click('#tabSell');
  await rest(page);
  assertAligned(await measure(page, '#tradeOverlay .trade-tabs', '.trade-tab.active'), 'trade tabs after a tap');
  const sell = await tone();
  assert.equal(sell[0], 'sell', 'sell tone');
  assert.notEqual(buy[1], sell[1], 'buy and sell pills differ in colour');
  await page.click('#tabBet');
  await rest(page);
  assertAligned(await measure(page, '#tradeOverlay .trade-tabs', '.trade-tab.active'), 'bet tab');
  assertAligned(await measure(page, '#betDirs', '.trade-tab.active'), 'under / over');
  await page.click('#betOver');
  await rest(page);
  assertAligned(await measure(page, '#betDirs', '.trade-tab.active'), 'over');
  assert.equal(await page.evaluate(() => document.getElementById('betDirs').dataset.tone), 'buy', 'over is green');

  // The bottom menu at 375: a bar on the current button.
  await page.keyboard.press('Escape');
  await page.evaluate(() => closeTrade());
  await page.setViewportSize({ width: 375, height: 760 });
  await page.evaluate(() => mNavMark('mNavLeagues'));
  await rest(page);
  assertAligned(await measure(page, '#mNav', '[aria-current="true"]'), '#mNav', { inset: true });
});

// 3. Each theme keeps its look: the pill is the underline / block / bar, and the tab no longer draws one.
await run('theme look', {}, async (page) => {
  const look = (t) => page.evaluate(async (t) => {
    applyTheme(t);
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));   // the pill follows the new tab sizes
    const row = document.getElementById('tabBar');
    const pill = row.querySelector('.pm-pill'), tab = row.querySelector('.tab-btn.active');
    const ps = getComputedStyle(pill), ts = getComputedStyle(tab);
    return { pillH: parseFloat(ps.height), tabH: tab.getBoundingClientRect().height, pillBg: ps.backgroundColor,
      tabBorder: ts.borderBottomColor, tabBorderW: ts.borderBottomWidth, tabShadow: ts.boxShadow, tabBg: ts.backgroundColor };
  }, t);
  const clear = (c) => c === 'rgba(0, 0, 0, 0)' || c === 'transparent';
  for (const t of await page.evaluate(() => Object.keys(THEMES))) {
    const l = await look(t);
    assert.ok(!clear(l.pillBg), t + ': the pill is drawn');
    assert.ok(clear(l.tabBorder) || l.tabBorderW === '0px', t + ': no underline on the tab itself ' + JSON.stringify(l));
    assert.ok(l.tabShadow === 'none', t + ': no shadow underline on the tab ' + JSON.stringify(l));
    assert.ok(clear(l.tabBg), t + ': no fill on the tab itself ' + JSON.stringify(l));
    if (t === 'fifa' || t === 'retro' || t === 'broadcast') assert.ok(Math.abs(l.pillH - l.tabH) <= 2, t + ': the pill fills the tab ' + JSON.stringify(l));
    else assert.ok(l.pillH < 6, t + ': the pill is an underline ' + JSON.stringify(l));
  }
  await page.setViewportSize({ width: 375, height: 760 });
  await page.evaluate(() => { applyTheme('normal'); mNavMark('mNavMarket'); });
  await rest(page);
  const bar = await page.evaluate(() => {
    const nav = document.getElementById('mNav'), btn = document.getElementById('mNavMarket');
    const p = nav.querySelector('.pm-pill').getBoundingClientRect(), b = btn.getBoundingClientRect();
    return { h: p.height, top: p.top - b.top, before: getComputedStyle(btn, '::before').content };
  });
  assert.ok(Math.abs(bar.h - 3) <= 0.5 && Math.abs(bar.top) <= 0.5, '#mNav: a 3px bar on top ' + JSON.stringify(bar));
  assert.equal(bar.before, 'none', '#mNav: the button draws no bar of its own');
});

// 4. Reduced motion: the pill jumps (no transition).
await run('reduced motion', { reduced: true }, async (page) => {
  await rest(page);
  assert.equal(await page.evaluate(() => getComputedStyle(document.querySelector('#tabBar .pm-pill')).transitionDuration), '0s', 'no transition');
  await page.click('#tabBar .tab-btn:nth-of-type(3)');
  await page.waitForTimeout(30);
  const m = await measure(page, '#tabBar', '.tab-btn.active');
  assert.equal(m.running, 0, 'nothing animates');
  assertAligned(m, 'jumps straight to the tab');
});

console.log('ok');
