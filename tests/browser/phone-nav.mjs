// Phones get a bottom menu bar: Market, My clubs, Leagues, Me. Signed out,
// My clubs and Me open sign-in. The bar never covers the footer or the
// trade box, never makes the page scroll sideways, and reads in every theme.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const PHONE = { width: 390, height: 844 };
const USER = { id: 'u1', email: 'fan@example.com' };
const TEAMS = [
  { id: 'aaaaaaaa-0000-0000-0000-000000000001', name: 'Brentford', league: 'epl', league_label: 'Premier League', tier: 'EPL', price: 70, chg: 0, league_order: 1, closed: false, ucl_stage: null },
];
const signedInRoutes = {
  teams: () => TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  'rpc/my_leagues': () => [],
};

async function run(name, opts, fn) {
  const { page, errors, browser } = await openPage(URL_, opts);
  try {
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// Is the element at the centre of `sel` the element itself (or inside it)?
const uncovered = (page, sel) => page.$eval(sel, (el) => {
  const r = el.getBoundingClientRect();
  const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
  return { ok: !!hit && (hit === el || el.contains(hit)), hit: hit ? (hit.id || hit.className || hit.tagName) : null };
});

// The bar: four buttons with labels, and hidden on a computer.
await run('desktop', { routes: { teams: () => TEAMS } }, async (page) => {
  await page.waitForTimeout(500);
  assert.ok(!(await page.locator('#mNav').isVisible()), 'hidden at 1280 wide');
});

await run('signed out', { viewport: PHONE, routes: { teams: () => TEAMS } }, async (page) => {
  const bar = page.locator('#mNav');
  await bar.waitFor({ state: 'visible', timeout: 8000 });
  const labels = await page.$$eval('#mNav button', (bs) => bs.map((b) => [b.id, b.textContent.trim(), !!b.querySelector('svg')]));
  assert.deepEqual(labels, [
    ['mNavMarket', 'Market', true], ['mNavClubs', 'My clubs', true],
    ['mNavLeagues', 'Leagues', true], ['mNavMe', 'Me', true],
  ]);

  // Below open modals.
  const z = await page.evaluate(() => [
    Number(getComputedStyle(document.getElementById('mNav')).zIndex),
    Number(getComputedStyle(document.getElementById('authOverlay')).zIndex),
  ]);
  assert.ok(z[0] < z[1], 'bar sits under modals: ' + z);

  await page.click('#mNavClubs');
  await page.locator('#authOverlay.open').waitFor({ timeout: 5000 });
  await page.evaluate(() => document.getElementById('authOverlay').classList.remove('open'));
  await page.click('#mNavMe');
  await page.locator('#authOverlay.open').waitFor({ timeout: 5000 });
  await page.evaluate(() => document.getElementById('authOverlay').classList.remove('open'));

  // Market goes to the club list and lights up.
  await page.click('#mNavMarket');
  await page.waitForFunction(() => {
    const r = document.getElementById('explorer').getBoundingClientRect();
    return r.top < innerHeight * 0.5 && r.bottom > 0;
  }, null, { timeout: 5000 });
  await page.waitForFunction(() => document.getElementById('mNavMarket').getAttribute('aria-current') === 'true', null, { timeout: 5000 });
  assert.equal(await page.$$eval('#mNav [aria-current]', (b) => b.length), 1, 'one current button');

  // The footer's last link is not under the bar.
  await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
  await page.waitForTimeout(400);
  const lastLink = await page.$$eval('footer a', (as) => {
    const vis = as.filter((a) => a.offsetParent !== null);
    vis[vis.length - 1].id = vis[vis.length - 1].id || 'pnLastFootLink';
    return vis[vis.length - 1].id;
  });
  const foot = await uncovered(page, '#' + lastLink);
  assert.ok(foot.ok, 'footer link covered by ' + foot.hit);
});

await run('signed in', { viewport: PHONE, session: USER, routes: signedInRoutes }, async (page) => {
  await page.waitForFunction(() => /2,000/.test(document.getElementById('mAccountBtn').textContent), null, { timeout: 8000 });

  await page.click('#mNavClubs');
  await page.waitForFunction(() => {
    const r = document.getElementById('portfolio').getBoundingClientRect();
    return r.height > 0 && Math.abs(r.top) < 120;
  }, null, { timeout: 5000 });
  assert.ok(!(await page.locator('#authOverlay.open').count()), 'no sign-in box');
  await page.waitForFunction(() => document.getElementById('mNavClubs').getAttribute('aria-current') === 'true', null, { timeout: 5000 });

  await page.click('#mNavLeagues');
  await page.waitForFunction(() => !document.getElementById('lgPanel').hidden
    && document.getElementById('lbTabLeagues').getAttribute('aria-selected') === 'true', null, { timeout: 5000 });
  await page.waitForFunction(() => {
    const r = document.querySelector('.lb-tabs').getBoundingClientRect();
    return r.top >= 0 && r.top < innerHeight * 0.5;
  }, null, { timeout: 5000 });
  await page.waitForFunction(() => document.getElementById('mNavLeagues').getAttribute('aria-current') === 'true', null, { timeout: 5000 });

  await page.click('#mNavMe');
  await page.locator('#nameOverlay.open').waitFor({ timeout: 5000 });
  await page.evaluate(() => document.getElementById('nameOverlay').classList.remove('open'));

  // The trade box's confirm button is not under the bar.
  await page.evaluate(() => openTrade('aaaaaaaa-0000-0000-0000-000000000001', 'Brentford', '70'));
  await page.locator('#tradeOverlay.open').waitFor({ timeout: 5000 });
  await page.waitForTimeout(400);
  await page.$eval('#tradeSubmit', (b) => b.scrollIntoView({ block: 'end' }));
  await page.waitForTimeout(200);
  const submit = await uncovered(page, '#tradeSubmit');
  assert.ok(submit.ok, 'trade submit covered by ' + submit.hit);
});

// 320 wide, in every theme: no sideways scroll, every top-bar control and
// the bottom bar are on screen, and the bar's text colour differs from its
// background. (body has overflow-x:hidden, which can hide a few pixels of
// overflow from scrollWidth, so the top bar is also checked control by control.)
await run('narrow and themes', { viewport: { width: 320, height: 640 }, routes: { teams: () => TEAMS } }, async (page) => {
  await page.locator('#mNav').waitFor({ state: 'visible', timeout: 8000 });
  const themes = await page.evaluate(() => Object.keys(THEMES));
  assert.ok(themes.length >= 10, 'themes found');
  for (const t of themes) {
    const r = await page.evaluate((t) => {
      applyTheme(t);
      const bar = document.getElementById('mNav');
      const bg = getComputedStyle(bar).backgroundColor;
      const colours = [...bar.querySelectorAll('button')].map((b) => getComputedStyle(b).color);
      const over = bar.getBoundingClientRect().right - document.documentElement.clientWidth
        + Math.max(0, ...[...bar.querySelectorAll('button')].map((b) => b.getBoundingClientRect().right - document.documentElement.clientWidth));
      const clipped = [...bar.querySelectorAll('button')].some((b) => b.scrollWidth > b.clientWidth + 1);
      const W = document.documentElement.clientWidth;
      const page = document.documentElement.scrollWidth - W;
      const offTop = [...document.querySelectorAll('nav:not(#mNav) > *')]
        .filter((el) => el.getBoundingClientRect().width > 0)
        .filter((el) => { const r = el.getBoundingClientRect(); return r.left < -0.5 || r.right > W + 0.5; })
        .map((el) => el.id || el.className);
      return { bg, colours, over, clipped, page, offTop };
    }, t);
    assert.ok(r.bg !== 'rgba(0, 0, 0, 0)' && r.bg !== 'transparent', t + ': bar has a background');
    for (const c of r.colours) assert.notEqual(c, r.bg, t + ': text colour differs from background');
    assert.ok(r.over <= 0, t + ': bar fits 320 (' + r.over + ')');
    assert.ok(!r.clipped, t + ': labels fit');
    assert.ok(r.page <= 0, t + ': no sideways scroll at 320 (' + r.page + ')');
    assert.deepEqual(r.offTop, [], t + ': top bar controls on screen');
  }
});

console.log('ok');
