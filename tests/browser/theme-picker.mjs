// Theme picker (core set): colour dots and named groups, Auto that follows the
// device, renamed themes, Dark folded into Normal, the new Analyst theme, and
// the phone sheet.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const mk = (i, name, price, chg) => ({ id: 'bbbbbbbb-0000-0000-0000-00000000000' + i, name, league: 'epl', league_label: 'Premier League',
  league_order: 1, tier: 'ENG · TIER 1', price, chg, closed: false, ucl_stage: null });
const TEAMS = () => [mk(1, 'Arsenal', 100, 2.4), mk(2, 'Chelsea', 90, -1.8)];
const theme = (page) => page.evaluate(() => document.documentElement.getAttribute('data-theme'));
const saved = (page) => page.evaluate(() => localStorage.getItem('pm-theme'));

async function run(name, opts, fn) {
  const { page, errors, browser } = await openPage(URL_, { routes: { teams: TEAMS }, ...opts });
  try {
    await page.waitForFunction(() => typeof teamsLoaded !== 'undefined' && teamsLoaded, null, { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
    console.log('ok -', name);
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// 1. Nothing saved: Auto follows the device, and keeps following it.
await run('auto follows a light device, then a dark one', { contextOptions: { colorScheme: 'light' } }, async (page) => {
  assert.equal(await theme(page), 'light');
  await page.click('#themeBtn');
  assert.equal(await page.getAttribute('#themeMenu .tm-auto', 'aria-pressed'), 'true');
  assert.equal(await page.locator('#themeMenu .theme-opt[aria-pressed="true"]').count(), 0, 'no single theme marked while on Auto');
  assert.equal(await page.getAttribute('#themeBtn', 'aria-label'), 'Theme: Normal Light (Auto)');
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.waitForFunction(() => document.documentElement.getAttribute('data-theme') === 'normal', null, { timeout: 3000 });
});
await run('auto on a dark device is Normal', {}, async (page) => {
  assert.equal(await theme(page), 'normal');
  assert.equal(await saved(page), null, 'nothing saved until the player chooses');
});

// 2. Old saved choices keep working: Dark is now Normal.
await run('a saved Dark theme opens as Normal', { storage: { 'pm-theme': 'dark' }, contextOptions: { colorScheme: 'light' } }, async (page) => {
  assert.equal(await theme(page), 'normal');
  await page.click('#themeBtn');
  assert.equal(await page.getAttribute('.theme-opt[data-theme-key="normal"]', 'aria-pressed'), 'true');
  assert.equal(await page.locator('.theme-opt[data-theme-key="dark"]').count(), 0, 'Dark is gone from the list');
});

// 3. The list: groups, three dots each, new names, Analyst marked new.
await run('groups, dots and names', {}, async (page) => {
  await page.click('#themeBtn');
  const groups = await page.$$eval('#themeMenu .tm-group', (gs) => gs.map((g) => [g.querySelector('.theme-group').textContent,
    [...g.querySelectorAll('.theme-opt .tm-name')].map((n) => n.textContent)]));
  assert.deepEqual(groups, [
    ['Classic', ['Normal', 'Normal Light', 'High Contrast', 'Gold']],
    ['Matchday', ['Pitch', 'Matchday', 'Programme', 'Back page', 'Broadcast']],
    ['Data', ['Terminal', 'Analyst', 'Grid', 'Manager']],
    ['Fun', ['Sticker album', 'Chalk tactics', 'Retro']],
    ['Pro skins', ['Floodlights', 'Trophy Cabinet', 'Terrace']],
  ]);
  for (const n of await page.$$eval('#themeMenu .theme-opt', (os) => os.map((o) => o.querySelectorAll('.tm-dots i').length))) assert.equal(n, 3);
  assert.match(await page.getAttribute('.theme-opt[data-theme-key="analyst"]', 'aria-label'), /Analyst, new/);
  const text = await page.evaluate(() => document.body.innerText);
  assert.doesNotMatch(text, /FIFA|Football Manager/, 'no trademarked names on the page');
});

// 3b. Once earned themes are on (supabase-earned-themes-1.sql), Gold moves to its own group before Pro skins.
await run('earned group', { routes: { teams: TEAMS, 'rpc/my_earned_themes': () => ({ themes: [], last: null }) } }, async (page) => {
  await page.waitForFunction(() => earnedLive, null, { timeout: 8000 });
  await page.click('#themeBtn');
  const groups = await page.$$eval('#themeMenu .tm-group', (gs) => gs.map((g) => [g.querySelector('.theme-group').textContent,
    [...g.querySelectorAll('.theme-opt .tm-name')].map((n) => n.textContent)]));
  assert.deepEqual(groups.map((g) => g[0]), ['Classic', 'Matchday', 'Data', 'Fun', 'Earned', 'Pro skins']);
  assert.deepEqual(groups[0][1], ['Normal', 'Normal Light', 'High Contrast']);
  assert.deepEqual(groups[4][1], ['Gold']);
});

// 4. Choosing: applies now, saves, keeps the panel open; Auto goes back to the device.
await run('choose Analyst, then Auto', {}, async (page) => {
  await page.click('#themeBtn');
  await page.click('.theme-opt[data-theme-key="analyst"]');
  await page.waitForFunction(() => document.documentElement.getAttribute('data-theme') === 'analyst');
  assert.equal(await saved(page), 'analyst');
  assert.equal(await page.getAttribute('#themeBtn', 'aria-label'), 'Theme: Analyst');
  assert.ok(await page.evaluate(() => document.getElementById('themeMenu').classList.contains('open')), 'stays open to compare');
  assert.equal(await page.getAttribute('.theme-opt[data-theme-key="analyst"]', 'aria-pressed'), 'true');
  await page.click('#themeMenu .tm-auto');
  await page.waitForFunction(() => document.documentElement.getAttribute('data-theme') === 'normal');
  assert.equal(await saved(page), 'auto');
});

// 5. Keyboard: focus goes to the current theme; Escape closes and returns to the button.
await run('keyboard', { storage: { 'pm-theme': 'retro' } }, async (page) => {
  await page.focus('#themeBtn');
  await page.keyboard.press('Enter');
  assert.equal(await page.getAttribute('#themeBtn', 'aria-expanded'), 'true');
  assert.equal(await page.evaluate(() => document.activeElement.dataset.themeKey), 'retro');
  await page.keyboard.press('Shift+Tab');
  await page.keyboard.press('Enter');   // the theme before Retro (Chalk tactics); after it come the locked Pro skins
  await page.waitForFunction(() => document.documentElement.getAttribute('data-theme') === 'chalk', null, { timeout: 3000 });
  const now = await theme(page);
  assert.equal(await page.evaluate(() => document.activeElement.dataset.themeKey), now, 'focus stays on the chosen theme after the redraw');
  await page.keyboard.press('Escape');
  assert.equal(await page.getAttribute('#themeBtn', 'aria-expanded'), 'false');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'themeBtn');
});

// 6. Phone: a sheet along the bottom with preview cards and a Done button.
await run('phone sheet', { viewport: { width: 390, height: 844 } }, async (page) => {
  await page.click('#themeBtn');
  await page.waitForTimeout(300);
  const box = await page.evaluate(() => { const r = document.getElementById('themeMenu').getBoundingClientRect(); return { left: r.left, right: r.right, bottom: r.bottom }; });
  assert.deepEqual(box, { left: 0, right: 390, bottom: 844 });
  assert.ok(await page.isVisible('#themeMenu .theme-opt[data-theme-key="normal"] .tm-pv'), 'preview card shows');
  const hit = await page.evaluate(() => { const b = document.querySelector('#themeMenu .tm-done').getBoundingClientRect();
    return document.getElementById('themeMenu').contains(document.elementFromPoint(b.left + b.width / 2, b.top + b.height / 2)); });
  assert.ok(hit, 'Done is on top, not covered');
  await page.click('#themeMenu .tm-done');
  assert.equal(await page.getAttribute('#themeBtn', 'aria-expanded'), 'false');
  // A tap above the sheet closes it and doesn't press what's underneath.
  await page.click('#themeBtn');
  await page.waitForTimeout(300);
  const under = await page.evaluate(() => { const el = document.elementFromPoint(200, 40); return el && el.id; });
  assert.equal(under, 'themeScrim', 'backdrop catches taps');
  await page.mouse.click(200, 40);
  assert.equal(await page.getAttribute('#themeBtn', 'aria-expanded'), 'false');
});

// 7. Storage blocked (some private windows): a pick still sticks.
await run('blocked storage', { setup: (p) => p.addInitScript(() => {
  Storage.prototype.setItem = function(){ throw new Error('QuotaExceededError'); };
}) }, async (page) => {
  await page.click('#themeBtn');
  await page.click('.theme-opt[data-theme-key="analyst"]');
  await page.waitForFunction(() => document.documentElement.getAttribute('data-theme') === 'analyst');
  assert.equal(await page.getAttribute('.theme-opt[data-theme-key="analyst"]', 'aria-pressed'), 'true');
  assert.equal(await page.getAttribute('#themeMenu .tm-auto', 'aria-pressed'), 'false');
  await page.emulateMedia({ colorScheme: 'light' });
  await page.waitForTimeout(400);
  assert.equal(await theme(page), 'analyst', 'a device switch does not replace the pick');
});

// 8. Escape works after clicking a blank part of the panel.
await run('escape after a blank click', {}, async (page) => {
  await page.click('#themeBtn');
  await page.click('#themeMenu .tm-foot');
  await page.keyboard.press('Escape');
  assert.equal(await page.getAttribute('#themeBtn', 'aria-expanded'), 'false');
});

// 9. High Contrast says the direction in words too (not for no change), without a second read-out.
await run('high contrast words', { storage: { 'pm-theme': 'contrast' }, routes: { teams: () => [mk(1, 'Arsenal', 100, 2.4), mk(2, 'Chelsea', 90, -1.8), mk(3, 'Everton', 41.5, 0)] } }, async (page) => {
  await page.waitForSelector('#tableBody .chip.flat', { state: 'attached', timeout: 8000 });
  const words = await page.$$eval('#tableBody .chip', (cs) => [...new Set(cs.map((c) => c.className + '|' + getComputedStyle(c, '::before').content))]);
  const of = (cls) => words.filter((w) => w.startsWith(cls + '|')).map((w) => w.split('|')[1]);
  assert.ok(of('chip up').length && of('chip down').length && of('chip up flat').length, 'chips found: ' + words.join(', '));
  assert.ok(of('chip up').every((c) => /"up "/.test(c)), 'up chips say up: ' + of('chip up'));
  assert.ok(of('chip down').every((c) => /"down "/.test(c)), 'down chips say down');
  assert.ok(of('chip up flat').every((c) => c === 'none' || c === 'normal'), 'no word for no change');
});

console.log('PASS theme-picker');
