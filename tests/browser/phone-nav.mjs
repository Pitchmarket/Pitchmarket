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
    const r = document.querySelector('#leaderboard .lb-tabs').getBoundingClientRect();
    return r.top >= 0 && r.top < innerHeight * 0.5;
  }, null, { timeout: 5000 });
  await page.waitForFunction(() => document.getElementById('mNavLeagues').getAttribute('aria-current') === 'true', null, { timeout: 5000 });

  await page.click('#mNavMe');
  await page.locator('#nameOverlay.open').waitFor({ timeout: 5000 });
  await page.evaluate(() => document.getElementById('nameOverlay').classList.remove('open'));

  // The trade box (a popup) sits over the bar: the bar can't cover its buttons.
  await page.evaluate(() => openTrade('aaaaaaaa-0000-0000-0000-000000000001', 'Brentford', '70'));
  await page.locator('#tradeOverlay.open').waitFor({ timeout: 5000 });
  await page.waitForTimeout(400);
  const underModal = await page.$eval('#mNavMarket', (b) => {
    const r = b.getBoundingClientRect();
    const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
    return !!hit && !hit.closest('#mNav') && !!hit.closest('#tradeOverlay');
  });
  assert.ok(underModal, 'the open trade box covers the bar');
});

// Anything wider than the screen. body has overflow-x:hidden, which hides
// small overflow from scrollWidth, so elements are checked one by one
// (skipping those inside a box that scrolls or clips sideways on purpose,
// such as the ticker and the club table).
const offScreen = (page) => page.evaluate(() => {
  const W = document.documentElement.clientWidth;
  const clips = (el) => { for (let a = el.parentElement; a && a !== document.body; a = a.parentElement) { if (getComputedStyle(a).overflowX !== 'visible') return true; } return false; };
  return {
    page: document.documentElement.scrollWidth - W,
    els: [...document.body.querySelectorAll('*')].filter((el) => {
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0 && (r.right > W + 0.5 || r.left < -0.5) && !clips(el);
    }).map((el) => el.tagName + (el.id ? '#' + el.id : '') + (typeof el.className === 'string' && el.className ? '.' + el.className.split(' ')[0] : '')).slice(0, 5),
  };
});

// 320, 375 and 414 wide, in every theme: nothing wider than the screen,
// and the bar's text colour differs from its background with labels that fit.
await run('narrow and themes', { viewport: { width: 320, height: 640 }, routes: { teams: () => TEAMS } }, async (page) => {
  await page.locator('#mNav').waitFor({ state: 'visible', timeout: 8000 });
  const themes = await page.evaluate(() => Object.keys(THEMES));
  assert.ok(themes.length >= 10, 'themes found');
  for (const width of [320, 375, 414]) {
    await page.setViewportSize({ width, height: 760 });
    for (const t of themes) {
      const r = await page.evaluate((t) => {
        applyTheme(t);
        const bar = document.getElementById('mNav');
        const bg = getComputedStyle(bar).backgroundColor;
        const colours = [...bar.querySelectorAll('button')].map((b) => getComputedStyle(b).color);
        const clipped = [...bar.querySelectorAll('button')].some((b) => b.scrollWidth > b.clientWidth + 1);
        return { bg, colours, clipped };
      }, t);
      assert.ok(r.bg !== 'rgba(0, 0, 0, 0)' && r.bg !== 'transparent', t + ': bar has a background');
      for (const c of r.colours) assert.notEqual(c, r.bg, t + ': text colour differs from background');
      assert.ok(!r.clipped, t + ' at ' + width + ': labels fit');
      const o = await offScreen(page);
      assert.ok(o.page <= 0, t + ' at ' + width + ': no sideways scroll (' + o.page + ')');
      assert.deepEqual(o.els, [], t + ' at ' + width + ': off screen');
    }
  }
});

// Signed in at 320 (the portfolio shows): nothing wider than the screen.
await run('signed in at 320', { viewport: { width: 320, height: 640 }, session: USER, routes: signedInRoutes }, async (page) => {
  await page.waitForFunction(() => document.getElementById('portfolio').style.display === 'block', null, { timeout: 8000 });
  await page.waitForTimeout(400);
  for (const t of ['normal', 'retro', 'fifa', 'newspaper', 'terrace']) {
    await page.evaluate((t) => applyTheme(t), t);
    const o = await offScreen(page);
    assert.ok(o.page <= 0, t + ' signed in: no sideways scroll (' + o.page + ')');
    assert.deepEqual(o.els, [], t + ' signed in: off screen');
  }
});

console.log('ok');
