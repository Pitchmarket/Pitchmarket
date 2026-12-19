// Earned themes: Gold is won with a top 10% week (supabase-earned-themes-1.sql).
// Before that file runs, Gold stays a free Classic theme.
import assert from 'node:assert/strict';
import { openPage, makeSession } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const mk = (id, name, price, chg) => ({ id, name, league: 'epl', league_label: 'Premier League', tier: 'ENG · TIER 1', price, chg, league_order: 1 });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const routes = (earned, { delay = 0 } = {}) => ({
  teams: () => [mk(1, 'Arsenal', 100, 2.4), mk(2, 'Chelsea', 90, -1.8)],
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  watchlist: () => [],
  'rpc/my_plan': () => ({ tier: 'free', source: 'free', has_subscription: false }),
  ...(earned === undefined ? {} : { 'rpc/my_earned_themes': async () => { if (delay) await sleep(delay); return earned; } }),
});
const theme = (page) => page.getAttribute('html', 'data-theme');
const groupOf = (page, key) => page.$eval(`.theme-opt[data-theme-key="${key}"]`, (o) => o.closest('.tm-group').querySelector('.theme-group').textContent);
const called = (page) => page.waitForFunction(() => typeof earnedFor !== 'undefined', null, { timeout: 8000 });

async function run(name, opts, fn, { allow500 = false } = {}) {
  const { page, errors, browser } = await openPage(URL_, opts);
  try {
    await page.waitForFunction(() => typeof teamsLoaded !== 'undefined' && teamsLoaded, null, { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors.filter((e) => !(allow500 && /status of 500/.test(e))), [], 'page errors');
    console.log('ok -', name);
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// 1. Not switched on yet (the server has no my_earned_themes): Gold is free, under Classic.
await run('not on yet', { routes: routes(undefined), storage: { 'pm-theme': 'gold' } }, async (page) => {
  await sleep(500);
  assert.equal(await theme(page), 'gold');
  await page.click('#themeBtn');
  assert.equal(await groupOf(page, 'gold'), 'Classic');
  assert.equal(await page.locator('#themeGroupEarned').count(), 0, 'no Earned group');
  assert.doesNotMatch(await page.getAttribute('.theme-opt[data-theme-key="gold"]', 'aria-label'), /locked/);
});

// 2. On, signed out: Gold locked under Earned, with how to get it; a saved Gold goes back to Auto.
await run('signed out', { routes: routes({ themes: [], last: null }), storage: { 'pm-theme': 'gold' } }, async (page) => {
  await page.waitForFunction(() => document.documentElement.dataset.theme === 'normal', null, { timeout: 8000 });
  await page.click('#themeBtn');
  assert.equal(await groupOf(page, 'gold'), 'Earned');
  assert.match(await page.getAttribute('.theme-opt[data-theme-key="gold"]', 'aria-label'), /locked: earned with a top 10% week/);
  assert.match(await page.textContent('#earnedNote'), /Sign in, then finish a week in the top 10%/);
  await page.click('.theme-opt[data-theme-key="gold"]');
  await sleep(300);
  assert.equal(await theme(page), 'normal', 'locked Gold does not apply');
  assert.ok(await page.evaluate(() => document.getElementById('earnedNote').classList.contains('pulse')), 'note points out how');
  assert.equal(await page.getAttribute('#themeBtn', 'aria-expanded'), 'true', 'panel stays open');
});

// 3. Signed in, not earned yet: progress from last week.
await run('not earned yet', { session: USER, routes: routes({ themes: [], last: { week_end: '2026-12-13', top_pct: 34, pct: 1.2 } }) }, async (page) => {
  await called(page);
  await page.waitForFunction(() => earnedThemes !== null, null, { timeout: 8000 });
  await page.click('#themeBtn');
  assert.equal((await page.textContent('#earnedNote')).trim(), 'Finish a week in the top 10% of players to earn these. In your week ending 13 Dec you were in the top 34%.');
});
await run('no gain last week', { session: USER, routes: routes({ themes: [], last: { week_end: '2026-12-13', top_pct: 100, pct: 0 } }) }, async (page) => {
  await page.waitForFunction(() => typeof earnedThemes !== 'undefined' && earnedThemes !== null, null, { timeout: 8000 });
  await page.click('#themeBtn');
  assert.match(await page.textContent('#earnedNote'), /In your week ending 13 Dec you didn't make a gain\./);
});

// 4. Just earned: a notice, Gold open and tagged, then it applies.
await run('just earned', { session: USER, routes: routes({ themes: [{ theme: 'gold', week_end: '2026-12-06', new: true }], last: null }) }, async (page) => {
  await page.waitForFunction(() => document.getElementById('skinNotice').classList.contains('show'), null, { timeout: 8000 });
  assert.equal(await page.textContent('#skinNotice'), 'You earned the Gold theme for a top 10% week. Find it under Theme.');
  await page.click('#themeBtn');
  assert.equal(await page.textContent('#earnedNote'), 'Earned for your week ending 6 Dec.');
  assert.equal(await page.textContent('.theme-opt[data-theme-key="gold"] .tm-tag'), 'Earned');
  await page.click('.theme-opt[data-theme-key="gold"]');
  await page.waitForFunction(() => document.documentElement.dataset.theme === 'gold', null, { timeout: 4000 });
});

// 5. Earned and saved: Gold stays on screen while checking.
await run('earned and saved', { session: USER, storage: { 'pm-theme': 'gold' }, routes: routes({ themes: [{ theme: 'gold', week_end: '2026-12-06', new: false }], last: null }, { delay: 800 }) }, async (page) => {
  assert.equal(await theme(page), 'gold');
  await page.waitForFunction(() => earnedThemes && earnedThemes.has('gold'), null, { timeout: 8000 });
  assert.equal(await theme(page), 'gold');
  assert.ok(!(await page.isVisible('#skinNotice')), 'no notice for an old unlock');
});

// 6. The earner signs out (Gold goes, remembered for them), another player
// signs in (no Gold), then the earner again (Gold back). Account switches
// happen while earned themes are already on, so each one shows "checking".
const EARNERS = { u1: true, u2: false };
const sub = (req) => { const t = (req.headers()['authorization'] || '').split(' ')[1] || ''; try { return JSON.parse(Buffer.from(t.split('.')[1], 'base64url').toString()).sub; } catch (e) { return ''; } };
const authRoutes = {
  ...routes(undefined),
  token: async (req) => { const { email } = JSON.parse(req.postData() || '{}'); const id = email.split('@')[0]; return makeSession({ id, email }); },
  logout: () => ({}),
  'rpc/my_earned_themes': async (req) => {
    await sleep(300);
    const id = sub(req);
    return { themes: EARNERS[id] ? [{ theme: 'gold', week_end: '2026-12-06', new: false }] : [], last: null };
  },
};
const signIn = (page, id) => page.evaluate((email) => sb.auth.signInWithPassword({ email, password: 'pw123456' }), id + '@example.com');
await run('sign out and back in', { session: USER, storage: { 'pm-theme': 'gold' }, routes: authRoutes }, async (page) => {
  await page.waitForFunction(() => earnedThemes && earnedThemes.has('gold'), null, { timeout: 8000 });
  assert.equal(await theme(page), 'gold');
  await page.evaluate(() => sb.auth.signOut());
  await page.waitForFunction(() => document.documentElement.dataset.theme === 'normal', null, { timeout: 8000 });
  assert.deepEqual(JSON.parse(await page.evaluate(() => localStorage.getItem('pm-theme-earned'))), { uid: 'u1', theme: 'gold' });
  await signIn(page, 'u2');
  await page.waitForFunction(() => earnedFor === 'u2' && earnedThemes !== null, null, { timeout: 8000 });
  await sleep(200);
  assert.equal(await theme(page), 'normal', 'another player does not get it');
  await page.evaluate(() => sb.auth.signOut());
  await page.waitForFunction(() => earnedFor === '' && earnedThemes !== null, null, { timeout: 8000 });
  await signIn(page, 'u1');
  await page.waitForFunction(() => document.documentElement.dataset.theme === 'gold', null, { timeout: 8000 });
  assert.equal(await page.evaluate(() => localStorage.getItem('pm-theme-earned')), null, 'memory used up');
});

// 7. A failed re-check once earned themes are on: nothing given, nothing taken away.
let calls = 0;
await run('failed re-check', { session: USER, storage: { 'pm-theme': 'gold' }, routes: { ...routes(undefined), 'rpc/my_earned_themes': () => {
  calls += 1;
  if (calls > 1) throw new Error('boom');
  return { themes: [{ theme: 'gold', week_end: '2026-12-06', new: false }], last: null };
} } }, async (page) => {
  await page.waitForFunction(() => earnedThemes && earnedThemes.has('gold'), null, { timeout: 8000 });
  await page.evaluate(() => { earnedThemes = null; return checkEarned(true); });
  assert.equal(await theme(page), 'gold', 'kept');
  await page.click('#themeBtn');
  assert.equal(await groupOf(page, 'gold'), 'Earned', 'still an earned theme, not suddenly free');
  assert.equal(await page.getAttribute('.theme-opt[data-theme-key="gold"]', 'aria-disabled'), 'true');
  assert.equal(await page.getAttribute('.theme-opt[data-theme-key="gold"]', 'aria-describedby'), 'earnedNote');
}, { allow500: true });   // the failed check is logged by the browser

console.log('PASS earned-themes');
