// Weekly emails on the site: the one-time banner (Yes / No thanks), the Email
// settings section in the account box (also at /#email-settings, opening after
// sign-in), the sign-up checkbox (unticked, sent as weekly_emails),
// touch_last_seen once per load, everything hiding quietly when the email
// RPCs are missing, prefs never shown for a player who has since changed, and
// the unsubscribe box (/#unsubscribe=<token>, the link in each email).
import assert from 'node:assert/strict';
import { openPage, withStatus, makeSession } from './harness.mjs';
import { signToken } from '../../supabase/functions/email-link/email-token.js';

const BASE = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const ASK = 'Get your Monday recap and Thursday preview by email?';
const missing = () => withStatus(404, { code: 'PGRST202', message: 'Could not find the function', details: null, hint: null });

// Routes for a signed-in player; `log` collects every email RPC call.
function routes(log, prefs, over = {}) {
  const rec = (name, reply) => async (req) => { log.push({ name, body: req.postDataJSON() }); return typeof reply === 'function' ? reply(req.postDataJSON()) : reply; };
  return {
    profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
    watchlist: () => [],
    'rpc/my_plan': () => ({ tier: 'free', source: 'free', has_subscription: false }),
    'rpc/my_email_prefs': rec('my_email_prefs', prefs),
    'rpc/set_email_prefs': rec('set_email_prefs', null),
    'rpc/touch_last_seen': rec('touch_last_seen', null),
    ...Object.fromEntries(Object.entries(over).map(([k, v]) => [k, rec(k.replace('rpc/', ''), v)])),
  };
}
const named = (log, name) => log.filter((c) => c.name === name);
const noOverflow = async (page) => {
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  assert.ok(overflow <= 0, 'no sideways scroll (' + overflow + 'px)');
};

// expected: HTTP statuses the test causes on purpose (the browser logs them).
async function run(name, url, opts, fn, { expected = [] } = {}) {
  const { page, errors, browser } = await openPage(url, opts);
  try {
    await fn(page);
    const ok = (e) => expected.some((s) => e.includes('status of ' + s));
    assert.deepEqual(errors.filter((e) => !ok(e)), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// 1. Not answered yet: the banner asks; Yes opts in to both and the banner goes.
{
  const log = [];
  await run('banner yes', BASE, { session: USER, routes: routes(log, { recap: false, preview: false, answered: false }) }, async (page) => {
    const bar = page.locator('#emailAsk');
    await bar.waitFor({ state: 'visible', timeout: 8000 });
    assert.equal((await page.locator('#emailAskText').textContent()).trim(), ASK);
    // Above the page content, not over the market table.
    assert.equal(await bar.evaluate((el) => getComputedStyle(el).position), 'static');
    await page.locator('#emailAskYes').click();
    await bar.waitFor({ state: 'hidden', timeout: 5000 });
    assert.deepEqual(named(log, 'set_email_prefs').map((c) => c.body), [{ p_recap: true, p_preview: true }]);
    await page.waitForTimeout(300);
    assert.equal(named(log, 'touch_last_seen').length, 1, 'touch_last_seen once per load');
    // The settings now show the new choice.
    await page.locator('#walletChip').click();
    await page.locator('#emailSettings').waitFor({ state: 'visible' });
    assert.equal(await page.locator('#emailRecap').isChecked(), true);
    assert.equal(await page.locator('#emailPreview').isChecked(), true);
  });
}

// 2. Already answered: no banner. #email-settings opens the settings with the
// saved choices; turning Thursday off saves at once.
{
  const log = [];
  await run('settings', BASE + '#email-settings', { session: USER, routes: routes(log, { recap: true, preview: true, answered: true }) }, async (page) => {
    await page.locator('#nameOverlay.open').waitFor({ timeout: 8000 });
    await page.locator('#emailSettings').waitFor({ state: 'visible' });
    assert.equal(await page.locator('#emailAsk').isVisible(), false, 'no banner once answered');
    assert.equal(await page.locator('#helpOverlay.open').count(), 0, 'help box stays shut');
    assert.equal(await page.locator('#emailRecap').isChecked(), true);
    assert.equal(await page.locator('#emailPreview').isChecked(), true);
    await page.locator('#emailPreview').click();
    await page.waitForFunction(() => document.getElementById('emailMsg').textContent === 'Saved.');
    assert.deepEqual(named(log, 'set_email_prefs').map((c) => c.body), [{ p_recap: true, p_preview: false }]);
    assert.equal(await page.locator('#emailPreview').isChecked(), false);
    await page.locator('#nameClose').click();
    assert.ok(!page.url().includes('#email-settings'), 'closing clears the address');
    assert.equal(named(log, 'touch_last_seen').length, 1);
  });
}

// 3. A failed save puts the toggle back and says so.
{
  const log = [];
  const fail = () => withStatus(500, { code: 'XX000', message: 'Something <b>broke</b>', details: null, hint: null });
  await run('save fails', BASE + '#email-settings', { session: USER, routes: routes(log, { recap: true, preview: false, answered: true }, { 'rpc/set_email_prefs': fail }) }, async (page) => {
    await page.locator('#emailSettings').waitFor({ state: 'visible', timeout: 8000 });
    await page.locator('#emailRecap').click();
    await page.waitForFunction(() => document.getElementById('emailMsg').classList.contains('err'));
    assert.equal(await page.locator('#emailRecap').isChecked(), true, 'toggle reverted');
    assert.equal(await page.locator('#emailMsg b').count(), 0, 'error text escaped');
  }, { expected: [500] });
}

// 4. Signed out: #email-settings asks to sign in; sign-up shows the unticked
// checkbox and sends weekly_emails false, then true once ticked. No banner,
// no last seen.
{
  const log = [];
  const signups = [];
  const r = {
    'rpc/my_email_prefs': async () => { log.push('prefs'); return { recap: false, preview: false, answered: false }; },
    'rpc/touch_last_seen': async () => { log.push('touch'); return null; },
    signup: async (req) => { signups.push(req.postDataJSON()); return { id: 'u2', email: 'new@example.com', aud: 'authenticated', role: '', identities: [{ id: 'x' }] }; },
  };
  await run('sign-up', BASE + '#email-settings', { routes: r }, async (page) => {
    await page.locator('#authOverlay.open').waitFor({ timeout: 8000 });
    assert.equal(await page.locator('#authWeeklyEmails').isVisible(), false, 'no checkbox when signing in');
    assert.equal(await page.locator('#authAgeRow').isVisible(), false, 'no age box when signing in');
    await page.locator('#authToggle').click();
    const box = page.locator('#authWeeklyEmails');
    assert.equal(await box.isVisible(), true);
    assert.equal(await box.isChecked(), false, 'unticked by default');
    assert.equal((await page.locator('#authWeeklyRow').textContent()).trim(), 'Email me a Monday recap and a Thursday preview');
    await page.locator('#authEmail').fill('new@example.com');
    await page.locator('#authPassword').fill('secret123');
    // The 13-or-over box must be ticked before anything is sent.
    assert.equal(await page.locator('#authAge').isChecked(), false, 'age box starts unticked');
    // Its Privacy link opens the policy above the sign-up box, which stays open.
    await page.locator('#authAgeRow a[href="#privacy"]').click();
    await page.locator('#infoOverlay.open').waitFor();
    assert.equal(await page.locator('#infoTitle').textContent(), 'Privacy policy');
    await page.locator('#infoClose').click();
    assert.equal(await page.locator('#authOverlay.open').count(), 1, 'sign-up box still open');
    assert.equal(await page.locator('#authAge').isChecked(), false, 'following the link does not tick the box');
    await page.locator('#authSubmit').click();
    await page.waitForFunction(() => /13 or over/.test(document.getElementById('authMsg').textContent));
    assert.equal(signups.length, 0, 'no sign-up without the age box');
    await page.locator('#authAge').check();
    await page.locator('#authSubmit').click();
    await page.waitForFunction(() => document.getElementById('authMsg').classList.contains('ok'));
    await box.check();
    await page.locator('#authSubmit').click();
    for (let i = 0; i < 50 && signups.length < 2; i++) await page.waitForTimeout(100);
    assert.deepEqual(signups.map((s) => s.data && s.data.weekly_emails), [false, true]);
    assert.deepEqual(signups.map((s) => s.data && s.data.age_13_plus), [true, true]);
    assert.equal(await page.locator('#emailAsk').isVisible(), false, 'no banner when signed out');
    assert.equal(await page.locator('#footEmailSettings').isVisible(), false, 'no footer link when signed out');
    assert.deepEqual(log, [], 'no email RPCs when signed out');
  });
}

// 5. Migration not run (RPCs 404): no banner, no Email settings, no errors.
{
  const log = [];
  await run('missing rpcs', BASE + '#email-settings', { session: USER, routes: routes(log, missing, { 'rpc/touch_last_seen': missing }) }, async (page) => {
    await page.locator('#nameOverlay.open').waitFor({ timeout: 8000 });
    await page.waitForTimeout(400);
    assert.equal(named(log, 'my_email_prefs').length, 1);
    assert.equal(await page.locator('#emailAsk').isVisible(), false);
    assert.equal(await page.locator('#emailSettings').isVisible(), false);
    assert.equal(await page.locator('#footEmailSettings').isVisible(), false);
  }, { expected: [404] });
}

// 6. On a phone: the banner and the settings fit; No thanks opts out of both;
// the footer's Email settings link opens the settings (no wallet on phones).
{
  const log = [];
  const phone = { width: 390, height: 844 };
  await run('phone', BASE, { session: USER, viewport: phone, routes: routes(log, { recap: false, preview: false, answered: false }) }, async (page) => {
    await page.locator('#emailAsk').waitFor({ state: 'visible', timeout: 8000 });
    await noOverflow(page);
    await page.locator('#emailAskNo').click();
    await page.locator('#emailAsk').waitFor({ state: 'hidden', timeout: 5000 });
    assert.deepEqual(named(log, 'set_email_prefs').map((c) => c.body), [{ p_recap: false, p_preview: false }]);
    // The wallet is hidden on phones; the footer has the way in.
    assert.equal(await page.locator('#walletChip').isVisible(), false);
    const link = page.locator('#footEmailSettings');
    assert.equal(await link.isVisible(), true, 'Email settings link in the footer');
    await link.click();
    await page.locator('#emailSettings').waitFor({ state: 'visible', timeout: 5000 });
    assert.ok(page.url().endsWith('#email-settings'));
    assert.equal(await page.locator('#emailRecap').isChecked(), false);
    await noOverflow(page);
  });
}

// 7. Signed out, #email-settings: sign in, and the Email settings open.
{
  const log = [];
  const r = { ...routes(log, { recap: true, preview: false, answered: true }),
    token: async () => makeSession(USER) };
  await run('sign in to settings', BASE + '#email-settings', { routes: r }, async (page) => {
    await page.locator('#authOverlay.open').waitFor({ timeout: 8000 });
    await page.locator('#authEmail').fill(USER.email);
    await page.locator('#authPassword').fill('secret123');
    await page.locator('#authSubmit').click();
    await page.locator('#emailSettings').waitFor({ state: 'visible', timeout: 8000 });
    assert.equal(await page.locator('#nameOverlay.open').count(), 1);
    assert.equal(await page.locator('#authOverlay.open').count(), 0);
    assert.equal(await page.locator('#emailRecap').isChecked(), true);
    assert.equal(await page.locator('#emailPreview').isChecked(), false);
    assert.ok(page.url().endsWith('#email-settings'));
  });
}

// 7b. Closing the sign-in box drops the wish: signing in later opens nothing.
{
  const log = [];
  const r = { ...routes(log, { recap: true, preview: false, answered: true }),
    token: async () => makeSession(USER) };
  await run('closed sign-in', BASE + '#email-settings', { routes: r }, async (page) => {
    await page.locator('#authOverlay.open').waitFor({ timeout: 8000 });
    await page.locator('#authClose').click();
    assert.ok(!page.url().includes('#email-settings'), 'closing clears the address');
    await page.locator('#authBtn').click();
    await page.locator('#authEmail').fill(USER.email);
    await page.locator('#authPassword').fill('secret123');
    await page.locator('#authSubmit').click();
    await page.waitForFunction(() => document.getElementById('walletChip').style.display === 'flex', null, { timeout: 8000 });
    await page.waitForTimeout(500);
    assert.equal(await page.locator('#emailSettings').isVisible(), false, 'settings stay shut');
  });
}

// 8. A slow answer for a player who has since switched account is dropped.
{
  let calls = 0;
  const r = {
    ...routes([], null),
    'rpc/my_email_prefs': async () => {
      if (calls++ === 0) {
        await new Promise((res) => setTimeout(res, 1500));
        return { recap: false, preview: false, answered: false };
      }
      return { recap: true, preview: true, answered: true };
    },
    token: async () => makeSession({ id: 'u9', email: 'other@example.com' }),
  };
  await run('switched player', BASE, { session: USER, routes: r }, async (page) => {
    await page.waitForFunction(() => document.getElementById('walletChip').style.display === 'flex', null, { timeout: 8000 });
    await page.evaluate(() => sb.auth.signInWithPassword({ email: 'other@example.com', password: 'secret123' }));
    await page.waitForTimeout(2200);
    assert.equal(calls, 2);
    assert.equal(await page.locator('#emailAsk').isVisible(), false, "the first player's banner never shows");
    assert.deepEqual(await page.evaluate(() => emailPrefs), { recap: true, preview: true, answered: true });
  });
}

// 9. The unsubscribe box: signed out, a Thursday preview link. The button
// POSTs the token to the email-link function with the anon key.
const TOKEN = await signToken({ u: 'u1', k: 'preview' }, 'any-secret');
function unsubRoutes(reply, posts) {
  return {
    'email-link': async (req) => {
      posts.push({ method: req.method(), url: req.url(), headers: req.headers() });
      return reply;
    },
  };
}
{
  const posts = [];
  await run('unsubscribe', BASE + '#unsubscribe=' + TOKEN, { routes: unsubRoutes({ ok: true, kind: 'preview' }, posts) }, async (page) => {
    await page.locator('#unsubOverlay.open').waitFor({ timeout: 8000 });
    assert.equal(await page.locator('#helpOverlay.open').count(), 0, 'help box stays shut');
    assert.equal((await page.locator('#unsubText').textContent()).trim(), 'Unsubscribe from the Thursday preview?');
    await page.waitForTimeout(300);
    assert.equal(posts.length, 0, 'nothing sent before the button');
    await page.locator('#unsubBtn').click();
    await page.waitForFunction(() => document.getElementById('unsubMsg').classList.contains('ok'), null, { timeout: 8000 });
    assert.equal((await page.locator('#unsubMsg').textContent()).replace(/\s+/g, ' ').trim(),
      "You're unsubscribed from the Thursday preview. Email settings");
    assert.equal(await page.locator('#unsubMsg a[href="#email-settings"]').count(), 1, 'link to Email settings');
    assert.equal(await page.locator('#unsubBtn').isVisible(), false, 'button gone once done');
    assert.equal(posts.length, 1);
    assert.equal(posts[0].method, 'POST');
    const u = new URL(posts[0].url);
    assert.equal(u.origin + u.pathname, 'https://ljpwxujlyqhlznasnhfk.supabase.co/functions/v1/email-link');
    assert.equal(u.searchParams.get('t'), TOKEN);
    assert.ok(posts[0].headers.apikey, 'apikey header');
    assert.equal(posts[0].headers.authorization, 'Bearer ' + posts[0].headers.apikey);
    await page.locator('#unsubClose').click();
    assert.equal(await page.locator('#unsubOverlay.open').count(), 0);
    assert.ok(!page.url().includes('#unsubscribe'), 'closing clears the address');
  });
}

// 10. A link the function refuses (400), and a server fault (500).
{
  const posts = [];
  await run('unsubscribe invalid', BASE + '#unsubscribe=' + TOKEN, { routes: unsubRoutes(withStatus(400, { ok: false, error: 'invalid' }), posts) }, async (page) => {
    await page.locator('#unsubOverlay.open').waitFor({ timeout: 8000 });
    await page.locator('#unsubBtn').click();
    await page.waitForFunction(() => document.getElementById('unsubMsg').classList.contains('err'), null, { timeout: 8000 });
    assert.equal((await page.locator('#unsubMsg').textContent()).trim(), "This link isn't valid.");
  }, { expected: [400] });
}
{
  const posts = [];
  await run('unsubscribe fails', BASE + '#unsubscribe=' + TOKEN, { routes: unsubRoutes(withStatus(500, { ok: false, error: 'server' }), posts) }, async (page) => {
    await page.locator('#unsubOverlay.open').waitFor({ timeout: 8000 });
    await page.locator('#unsubBtn').click();
    await page.waitForFunction(() => document.getElementById('unsubMsg').classList.contains('err'), null, { timeout: 8000 });
    assert.equal((await page.locator('#unsubMsg').textContent()).trim(),
      'Something went wrong. Try again, or email support@pitchmarketgame.com.');
    assert.equal(await page.locator('#unsubBtn').isVisible(), true, 'can try again');
  }, { expected: [500] });
}

// 11. On a phone, a link whose wording can't be read (and with markup in it):
// "PitchMarket emails", nothing injected, no sideways scroll. The Email
// settings link then asks a signed-out player to sign in.
{
  const posts = [];
  const odd = encodeURIComponent('<img src=x onerror=window.__x=1>.sig');
  await run('unsubscribe phone', BASE + '#unsubscribe=' + odd, { viewport: { width: 390, height: 844 }, routes: unsubRoutes({ ok: true, kind: 'all' }, posts) }, async (page) => {
    await page.locator('#unsubOverlay.open').waitFor({ timeout: 8000 });
    assert.equal((await page.locator('#unsubText').textContent()).trim(), 'Unsubscribe from PitchMarket emails?');
    await noOverflow(page);
    await page.locator('#unsubBtn').click();
    await page.waitForFunction(() => document.getElementById('unsubMsg').classList.contains('ok'), null, { timeout: 8000 });
    assert.match(await page.locator('#unsubMsg').textContent(), /You're unsubscribed from PitchMarket emails\./);
    assert.equal(await page.locator('#unsubOverlay img').count(), 0);
    assert.equal(await page.evaluate(() => window.__x), undefined);
    assert.equal(new URL(posts[0].url).searchParams.get('t'), '<img src=x onerror=window.__x=1>.sig');
    await noOverflow(page);
    await page.locator('#unsubMsg a').click();
    await page.locator('#authOverlay.open').waitFor({ timeout: 5000 });
    assert.equal(await page.locator('#unsubOverlay.open').count(), 0, 'unsubscribe box closed');
    assert.ok(page.url().endsWith('#email-settings'));
  });
}

console.log('ok');
