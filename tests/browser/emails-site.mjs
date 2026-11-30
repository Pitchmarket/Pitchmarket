// Weekly emails on the site: the one-time banner (Yes / No thanks), the Email
// settings section in the account box (also at /#email-settings), the sign-up
// checkbox (unticked, sent as weekly_emails), touch_last_seen once per load,
// and everything hiding quietly when the email RPCs are missing.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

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
    await page.locator('#authToggle').click();
    const box = page.locator('#authWeeklyEmails');
    assert.equal(await box.isVisible(), true);
    assert.equal(await box.isChecked(), false, 'unticked by default');
    assert.equal((await page.locator('#authWeeklyRow').textContent()).trim(), 'Email me a Monday recap and a Thursday preview');
    await page.locator('#authEmail').fill('new@example.com');
    await page.locator('#authPassword').fill('secret123');
    await page.locator('#authSubmit').click();
    await page.waitForFunction(() => document.getElementById('authMsg').classList.contains('ok'));
    await box.check();
    await page.locator('#authSubmit').click();
    for (let i = 0; i < 50 && signups.length < 2; i++) await page.waitForTimeout(100);
    assert.deepEqual(signups.map((s) => s.data && s.data.weekly_emails), [false, true]);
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

console.log('ok');
