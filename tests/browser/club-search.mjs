// Club search: a magnifier at the right of the Market header widens into a
// "Search clubs" box. Typing lists up to 8 loaded clubs (accents ignored,
// matching the start of any word), each once under its domestic league.
// Choosing one switches to its league tab, scrolls its row into view,
// flashes it and, signed in, opens the trade box. Disabled until the clubs
// load; on phones the open box takes its own line and the list overlays.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const ARSENAL = 'aaaaaaaa-0000-0000-0000-000000000001';
let n = 1;
const club = (name, league, league_label, league_order, price, id) => ({
  id: id || 'bbbbbbbb-0000-0000-0000-' + String(++n).padStart(12, '0'),
  name, league, league_label, league_order, tier: league.toUpperCase(), price, chg: 1.2, closed: false, ucl_stage: null,
});
const EPL = ['Manchester City', 'Liverpool', 'Manchester United', 'Chelsea', 'Tottenham Hotspur', 'Newcastle United', 'Aston Villa',
  'Brentford', 'Fulham', 'Everton', 'Wolves', 'Leeds United', 'Burnley', 'Brighton', 'Crystal Palace', 'West Ham United', 'Bournemouth', 'Nottingham Forest'];
const TEAMS = [
  ...EPL.slice(0, 12).map((name, i) => club(name, 'epl', 'Premier League', 1, 300 - i * 10)),
  club('Arsenal', 'epl', 'Premier League', 1, 385.4, ARSENAL),
  ...EPL.slice(12).map((name, i) => club(name, 'epl', 'Premier League', 1, 150 - i * 5)),
  club('Real Madrid', 'laliga', 'La Liga', 2, 455.8),
  club('Atlético Madrid', 'laliga', 'La Liga', 2, 240.15),
  club('Athletic Bilbao', 'laliga', 'La Liga', 2, 130.9),
  club('Almería', 'laliga', 'La Liga', 2, 40),
  club('Alavés', 'laliga', 'La Liga', 2, 45),
  club('Atalanta', 'seriea', 'Serie A', 3, 140),
  club('AC Milan', 'seriea', 'Serie A', 3, 220),
  club('Augsburg', 'bundesliga', 'Bundesliga', 4, 60),
  club('Ajax', 'eredivisie', 'Eredivisie', 9, 110),
  club('Arsenal', 'championsleague', 'Champions League', 6, 390, ARSENAL),
  club('Arsenal Women', 'cups', 'Cups', 8, 20),
  club('Atlético Madrid UCL', 'europa', 'Europa League', 7, 10),
  club('England', 'national', 'National teams', 13, null),
];
const signedIn = {
  teams: () => TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [],
};

async function run(name, opts, fn) {
  const { page, errors, browser } = await openPage(URL_, { routes: { teams: () => TEAMS }, ...opts });
  try {
    if (!opts.noWait) await page.waitForFunction(() => !document.getElementById('clubSearchBtn').disabled, null, { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

const width = (page) => page.$eval('#clubSearch', (el) => el.getBoundingClientRect().width);
const expanded = (page) => page.$eval('#clubSearchBtn', (b) => b.getAttribute('aria-expanded'));
const focused = (page) => page.evaluate(() => document.activeElement && document.activeElement.id);
const options = (page) => page.$$eval('#clubSearchList li[role="option"]', (els) => els.map((li) => ({
  id: li.dataset.id, key: li.dataset.key, text: li.textContent.replace(/\s+/g, ' ').trim(),
})));
async function open(page) {
  await page.click('#clubSearchBtn');
  await page.waitForFunction(() => document.activeElement && document.activeElement.id === 'clubSearchInput', null, { timeout: 2000 });
}
async function search(page, q) {
  if ((await expanded(page)) !== 'true') await open(page);
  await page.fill('#clubSearchInput', q);
}

// ----- Disabled before the clubs load -----
await run('disabled before load', { noWait: true, routes: { teams: async () => { await sleep(1000); return TEAMS; } } }, async (page) => {
  await page.waitForSelector('#clubSearchBtn', { timeout: 8000 });
  await page.waitForSelector('#tableBody .sk-row', { timeout: 8000 });
  assert.equal(await page.$eval('#clubSearchBtn', (b) => b.disabled), true, 'disabled while the skeleton shows');
  await page.waitForFunction(() => !document.getElementById('clubSearchBtn').disabled, null, { timeout: 8000 });
  assert.equal(await page.evaluate(() => teamsLoaded), true, 'enabled once the clubs are in');
  await page.waitForSelector('#tableBody tr:not(.sk-row)', { timeout: 2000 });
});

// ----- Expand and collapse -----
await run('expand', {}, async (page) => {
  const w0 = await width(page);
  assert.ok(w0 >= 38 && w0 <= 42, 'collapsed to the 40px icon: ' + w0);
  assert.equal(await expanded(page), 'false');
  assert.equal(await page.$eval('#clubSearchInput', (i) => getComputedStyle(i).visibility), 'hidden', 'input hidden when collapsed');
  const mid = await page.evaluate(() => new Promise((r) => {
    document.getElementById('clubSearchBtn').click();
    setTimeout(() => r(document.getElementById('clubSearch').getBoundingClientRect().width), 60);
  }));
  await page.waitForTimeout(400);
  const w1 = await width(page);
  assert.equal(await expanded(page), 'true');
  assert.equal(await focused(page), 'clubSearchInput', 'focus in the box');
  assert.ok(w0 < mid && mid < w1, 'animates: ' + [w0, mid, w1]);
  assert.ok(w1 <= 320.5 && w1 > 250, 'up to 320px: ' + w1);
  assert.equal(await page.$eval('#clubSearchInput', (i) => i.getAttribute('placeholder')), 'Search clubs');

  await page.keyboard.press('Escape');
  assert.equal(await expanded(page), 'false', 'Escape collapses');
  assert.equal(await focused(page), 'clubSearchBtn', 'focus back on the button');
  await page.waitForTimeout(350);
  assert.ok(Math.abs((await width(page)) - w0) < 0.5, 'back to the icon');

  await open(page);
  await page.focus('#tabBar .tab-btn');
  assert.equal(await expanded(page), 'false', 'blur while empty collapses');

  await search(page, 'ars');
  await page.focus('#tabBar .tab-btn');
  assert.equal(await expanded(page), 'true', 'blur with text stays open');
  assert.equal(await page.$eval('#clubSearchList', (l) => l.hidden), true, 'but the list hides');
  await page.focus('#clubSearchInput');
  assert.equal(await page.$eval('#clubSearchList', (l) => l.hidden), false, 'and comes back on focus');

  await page.click('#clubSearchClose');
  assert.equal(await expanded(page), 'false', 'the close button collapses');
  assert.equal(await page.$eval('#clubSearchInput', (i) => i.value), '', 'and clears the box');
  assert.equal(await focused(page), 'clubSearchBtn', 'focus back on the button after close');
});

// ----- Matching -----
await run('matches', {}, async (page) => {
  await search(page, 'ars');
  let o = await options(page);
  assert.ok(o.length >= 1 && /^Arsenal/.test(o[0].text), 'ars: ' + JSON.stringify(o));
  assert.ok(o[0].text.includes('Premier League') && o[0].text.includes('385.40'), 'name, league, price: ' + o[0].text);

  await search(page, 'united');
  o = (await options(page)).map((x) => x.text);
  assert.ok(o.some((t) => t.startsWith('Manchester United')) && o.some((t) => t.startsWith('Newcastle United')), 'united: ' + o);

  await search(page, 'ATL');
  o = (await options(page)).map((x) => x.text);
  assert.ok(o.some((t) => t.startsWith('Atlético Madrid')), 'ATL: ' + o);
  await search(page, 'atletico');
  o = (await options(page)).map((x) => x.text);
  assert.equal(o.length, 1, 'atletico: ' + o);
  assert.ok(o[0].startsWith('Atlético Madrid'), 'accents ignored: ' + o);

  await search(page, 'zzz');
  assert.equal((await options(page)).length, 0);
  assert.equal(await page.$eval('#clubSearchList', (l) => l.textContent.trim()), "No clubs match 'zzz'");

  await search(page, 'a');
  o = await options(page);
  assert.equal(o.length, 8, 'at most 8');
  assert.equal(new Set(o.map((x) => x.id)).size, 8, 'no repeats');

  await search(page, 'eng');
  o = await options(page);
  assert.ok(o.length === 1 && o[0].key === 'national' && o[0].text.includes('—'), 'national teams, no price: ' + JSON.stringify(o));

  const fn = await page.evaluate(() => ({
    norm: normalizeName('  Atlético   MADRID '),
    order: searchClubs('a').map((c) => c.name),
    empty: searchClubs('').length,
  }));
  assert.equal(fn.norm, 'atletico madrid');
  assert.equal(fn.empty, 0);
  // Whole-name prefix matches first, then alphabetical.
  assert.deepEqual(fn.order, ['AC Milan', 'Ajax', 'Alavés', 'Almería', 'Arsenal', 'Aston Villa', 'Atalanta', 'Athletic Bilbao']);
});

await run('no duplicates', {}, async (page) => {
  await search(page, 'arsenal');
  const o = await options(page);
  assert.equal(o.length, 1, 'once, no Champions League or cups entry: ' + JSON.stringify(o));
  assert.equal(o[0].id, ARSENAL);
  assert.equal(o[0].key, 'epl');
  assert.ok(o[0].text.includes('Premier League'), o[0].text);
  const r = await page.evaluate(() => searchClubs('atl').map((c) => c.key));
  assert.ok(!r.includes('europa') && !r.includes('cups') && !r.includes('championsleague'), 'excluded keys: ' + r);
});

// ----- Keyboard and mouse -----
await run('keyboard', {}, async (page) => {
  await search(page, 'united');
  const ids = await page.$$eval('#clubSearchList li[role="option"]', (els) => els.map((li) => li.id));
  assert.ok(ids.length >= 3, 'several: ' + ids);
  const sel = () => page.$$eval('#clubSearchList li[role="option"]', (els) => els.findIndex((li) => li.getAttribute('aria-selected') === 'true'));
  assert.equal(await sel(), -1, 'nothing chosen yet');
  await page.keyboard.press('ArrowDown');
  assert.equal(await sel(), 0);
  assert.equal(await page.$eval('#clubSearchInput', (i) => i.getAttribute('aria-activedescendant')), ids[0]);
  await page.keyboard.press('ArrowUp');
  assert.equal(await sel(), ids.length - 1, 'wraps round');
  await page.keyboard.press('ArrowDown');
  assert.equal(await sel(), 0);
  assert.equal(await page.$eval('#clubSearchInput', (i) => i.getAttribute('aria-expanded')), 'true', 'combobox expanded');
});

// ----- Choosing a club -----
const inView = (page, id) => page.evaluate((id) => {
  const row = document.querySelector('#tableBody [data-id="' + id + '"]')?.closest('tr');
  if (!row) return false;
  const r = row.getBoundingClientRect();
  return r.top >= 0 && r.bottom <= innerHeight;
}, id);
async function chooseArsenal(page) {
  await page.click('#tabBar .tab-btn[data-key="laliga"]');
  await page.evaluate(() => scrollTo(0, 0));
  await search(page, 'ars');
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('Enter');
  assert.equal(await page.$eval('#tabBar .tab-btn.active', (b) => b.dataset.key), 'epl', 'Premier League tab');
  assert.equal(await expanded(page), 'false', 'search closes');
  const row = '#tableBody tr:has([data-id="' + ARSENAL + '"])';
  assert.ok(await page.$eval(row, (tr) => tr.classList.contains('pm-flash')), 'row flashes');
  await page.waitForFunction((id) => {
    const r = document.querySelector('#tableBody [data-id="' + id + '"]').closest('tr').getBoundingClientRect();
    return r.top >= 0 && r.bottom <= innerHeight;
  }, ARSENAL, { timeout: 1500 });
  await page.waitForFunction((sel) => !document.querySelector(sel).classList.contains('pm-flash'), row, { timeout: 1500 });
  // The pill sits under the Premier League tab.
  await page.waitForTimeout(300);
  const pill = await page.evaluate(() => {
    const p = document.querySelector('#tabBar > .pm-pill').getBoundingClientRect();
    const t = document.querySelector('#tabBar .tab-btn.active').getBoundingClientRect();
    return Math.abs(p.left - t.left) < 2 && Math.abs(p.right - t.right) < 2;
  });
  assert.ok(pill, 'pill on the chosen tab');
}
await run('choose signed out', { viewport: { width: 1280, height: 700 } }, async (page) => {
  await chooseArsenal(page);
  assert.ok(await inView(page, ARSENAL));
  assert.equal(await page.$('#tradeOverlay.open'), null, 'no trade box');
  assert.equal(await page.$('#authOverlay.open'), null, 'no sign-in box either');
});
await run('choose signed in', { session: USER, routes: signedIn, viewport: { width: 1280, height: 700 } }, async (page) => {
  await chooseArsenal(page);
  await page.waitForSelector('#tradeOverlay.open', { timeout: 3000 });
  assert.equal(await page.$eval('#tradeTeamName', (e) => e.textContent), 'Arsenal');
});
await run('choose by mouse', {}, async (page) => {
  await search(page, 'atletico');
  await page.click('#clubSearchList li[role="option"]');
  assert.equal(await page.$eval('#tabBar .tab-btn.active', (b) => b.dataset.key), 'laliga');
});

// ----- Phones -----
const offScreen = (page) => page.evaluate(() => {
  const W = document.documentElement.clientWidth;
  const clips = (el) => { for (let a = el.parentElement; a && a !== document.body; a = a.parentElement) { if (getComputedStyle(a).overflowX !== 'visible') return true; } return false; };
  return {
    page: document.documentElement.scrollWidth - W,
    els: [...document.body.querySelectorAll('*')].filter((el) => {
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0 && (r.right > W + 0.5 || r.left < -0.5) && !clips(el);
    }).map((el) => el.tagName + (el.id ? '#' + el.id : '')).slice(0, 5),
  };
});
await run('phones', { viewport: { width: 320, height: 700 } }, async (page) => {
  const themes = await page.evaluate(() => Object.keys(THEMES));
  assert.ok(themes.length >= 15, 'themes: ' + themes.length);
  await page.$eval('#explorer', (el) => el.scrollIntoView({ behavior: 'instant' }));
  await open(page);
  await page.waitForTimeout(400);
  for (const w of [320, 375, 414]) {
    await page.setViewportSize({ width: w, height: 760 });
    for (const t of themes) {
      await page.evaluate((t) => applyTheme(t), t);
      await page.waitForTimeout(w === 414 ? 0 : 30);
      const r = await page.evaluate(() => {
        const title = document.querySelector('#explorer .sec-head > div:first-child').getBoundingClientRect();
        const box = document.getElementById('clubSearch').getBoundingClientRect();
        return { input: document.getElementById('clubSearchInput').getBoundingClientRect().width, below: box.top >= title.bottom - 0.5 };
      });
      if (w < 414) {
        assert.ok(r.input >= 200, t + ' at ' + w + ': input ' + r.input);
        assert.ok(r.below, t + ' at ' + w + ': own line under the title');
      }
      const o = await offScreen(page);
      assert.ok(o.page <= 0, t + ' at ' + w + ': no sideways scroll (' + o.page + ')');
      assert.deepEqual(o.els, [], t + ' at ' + w + ': off screen');
    }
  }
  await page.setViewportSize({ width: 375, height: 760 });
  const top = () => page.$eval('#tabBar', (el) => el.getBoundingClientRect().top + scrollY);
  const before = await top();
  await page.fill('#clubSearchInput', 'a');
  assert.equal(await page.$eval('#clubSearchList', (l) => getComputedStyle(l).position), 'absolute');
  assert.equal((await options(page)).length, 8);
  assert.equal(await top(), before, 'the list overlays the table');
  const o = await offScreen(page);
  assert.deepEqual(o.els, [], 'list open: off screen');
});

// ----- Reduced motion -----
await run('reduced motion', { contextOptions: { reducedMotion: 'reduce' } }, async (page) => {
  assert.equal(await page.$eval('#clubSearch', (el) => getComputedStyle(el).transitionDuration.split(',').every((d) => d.trim() === '0s')), true);
  await open(page);
  assert.equal(await expanded(page), 'true');
});

console.log('ok');
