// Bot check (Cloudflare Turnstile) on sign-in, sign-up, forgot password and the
// admin sign-in: the token goes to Supabase with each request, a fresh check
// is started after each try, and the site still works if the check can't load.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const SITE = 'http://127.0.0.1:8765/index.html';
const ADMIN = 'http://127.0.0.1:8765/admin.html';
const KEY = '0x4AAAAAAGuUtqsB9qifTq47';
const SERVER_ERR = /status of (400|404|500)/;

function authRoutes(log, reply = {}) {
  const rec = (name) => async (req) => {
    log.push({ name, body: req.postDataJSON() });
    return reply[name] !== undefined ? reply[name] : withStatus(400, { error: 'invalid_grant', error_description: 'Invalid login credentials', message: 'Invalid login credentials' });
  };
  return { token: rec('token'), signup: rec('signup'), recover: rec('recover') };
}
const tokenOf = (body) => body && body.gotrue_meta_security && body.gotrue_meta_security.captcha_token;

async function openAuthBox(page) {
  await page.click('#authBtn');
  await page.waitForSelector('#authOverlay.open');
  await page.waitForSelector('#authCaptcha .ts-stub', { state: 'attached' });
}
async function fill(page, email = 'fan@example.com', pw = 'secret123') {
  await page.fill('#authEmail', email);
  await page.fill('#authPassword', pw);
}

// 1. Sign in sends the token; the box renders with our site key; a fresh check starts after.
{
  const log = [];
  const { page, errors } = await openPage(SITE, { routes: authRoutes(log) });
  await openAuthBox(page);
  assert.equal(await page.getAttribute('#authCaptcha .ts-stub', 'data-sitekey'), KEY);
  await fill(page);
  await page.click('#authSubmit');
  await page.waitForFunction(() => document.getElementById('authMsg').textContent.length > 0);
  const t = log.find((c) => c.name === 'token');
  assert.ok(t, 'sign-in request sent');
  assert.equal(tokenOf(t.body), 'test-token');
  assert.ok((await page.evaluate(() => window.__ts.resets)) >= 1, 'check reset after a try');
  // Opening the box again doesn't draw a second widget.
  await page.click('#authClose');
  await page.click('#authBtn');
  assert.equal(await page.locator('#authCaptcha .ts-stub').count(), 1);
  assert.deepEqual(errors.filter((e) => !SERVER_ERR.test(e)), []);
  await page.close_();
}

// 2. Sign up and forgot password send the token too.
{
  const log = [];
  const { page } = await openPage(SITE, { routes: authRoutes(log, { signup: { id: 'u1', email: 'fan@example.com' }, recover: {} }) });
  await openAuthBox(page);
  await page.click('#authToggle');
  await fill(page);
  await page.check('#authAge');
  await page.click('#authSubmit');
  await page.waitForFunction(() => /check your email/i.test(document.getElementById('authMsg').textContent));
  assert.equal(tokenOf(log.find((c) => c.name === 'signup').body), 'test-token');

  await page.click('#authToggle');
  await page.waitForFunction(() => window.__ts.resets >= 1);
  await page.click('#authForgot');
  await page.waitForFunction(() => document.getElementById('authMsg').className.includes('ok'));
  const r = log.find((c) => c.name === 'recover');
  assert.ok(r, 'reset request sent');
  assert.equal(tokenOf(r.body), 'test-token');
  await page.close_();
}

// 3. Check not finished yet: nothing is sent, and the player is asked to wait.
{
  const log = [];
  const { page } = await openPage(SITE, { routes: authRoutes(log), turnstile: 'pending' });
  await openAuthBox(page);
  await fill(page);
  await page.click('#authSubmit');
  await page.waitForFunction(() => document.getElementById('authMsg').textContent.length > 0);
  assert.match(await page.textContent('#authMsg'), /not a bot/i);
  await page.click('#authForgot');
  assert.match(await page.textContent('#authMsg'), /not a bot/i);
  assert.equal(log.length, 0);
  await page.close_();
}

// 4. Supabase rejects the check: a plain message, not the raw error.
{
  const log = [];
  const { page } = await openPage(SITE, { routes: authRoutes(log, {
    token: withStatus(400, { code: 400, error_code: 'captcha_failed', msg: 'captcha protection: request disallowed (invalid-input-response)', message: 'captcha protection: request disallowed (invalid-input-response)' }),
  }) });
  await openAuthBox(page);
  await fill(page);
  await page.click('#authSubmit');
  await page.waitForFunction(() => document.getElementById('authMsg').textContent.length > 0);
  const msg = await page.textContent('#authMsg');
  assert.match(msg, /bot check/i);
  assert.doesNotMatch(msg, /captcha protection/i);
  await page.close_();
}

// 5. The check's script won't load (blocked or offline): sign-in still goes
//    through without a token, and Supabase decides.
{
  const log = [];
  const { page } = await openPage(SITE, { routes: authRoutes(log), turnstile: 'fail' });
  await page.click('#authBtn');
  await page.waitForSelector('#authOverlay.open');
  await fill(page);
  // Give the failed load a moment to register.
  await page.waitForTimeout(300);
  await page.click('#authSubmit');
  await page.waitForFunction(() => document.getElementById('authMsg').textContent.length > 0);
  const t = log.find((c) => c.name === 'token');
  assert.ok(t, 'sign-in still sent');
  assert.equal(tokenOf(t.body), undefined);
  await page.close_();
}

// 6. Admin sign-in shows the check and sends the token.
{
  const log = [];
  const { page, errors } = await openPage(ADMIN, { routes: authRoutes(log) });
  await page.waitForSelector('#gateCaptcha .ts-stub', { state: 'attached' });
  assert.equal(await page.getAttribute('#gateCaptcha .ts-stub', 'data-sitekey'), KEY);
  await page.fill('#email', 'pitchmarketadmin@gmail.com');
  await page.fill('#password', 'secret123');
  await page.click('#signInBtn');
  await page.waitForFunction(() => document.getElementById('gateMsg').textContent.length > 0);
  assert.equal(tokenOf(log.find((c) => c.name === 'token').body), 'test-token');
  assert.ok((await page.evaluate(() => window.__ts.resets)) >= 1);
  assert.deepEqual(errors.filter((e) => !SERVER_ERR.test(e)), []);
  await page.close_();
}

// 7. The smallest phones get the compact box, which fits; wider ones the flexible box.
for (const [w, size] of [[320, 'compact'], [390, 'flexible']]) {
  const { page } = await openPage(SITE, { viewport: { width: w, height: 800 } });
  await page.evaluate(() => openAuth());
  await page.waitForSelector('#authCaptcha .ts-stub', { state: 'attached' });
  assert.equal(await page.getAttribute('#authCaptcha .ts-stub', 'data-size'), size, 'size at ' + w);
  await page.close_();
}

// 8. The check reports an error (e.g. a hostname not on the widget): sign-in
//    still goes through without a token, on the site and in admin.
{
  const log = [];
  const { page } = await openPage(SITE, { routes: authRoutes(log), turnstile: 'error' });
  await openAuthBox(page);
  await fill(page);
  await page.waitForTimeout(100);
  await page.click('#authSubmit');
  await page.waitForFunction(() => document.getElementById('authMsg').textContent.length > 0);
  assert.doesNotMatch(await page.textContent('#authMsg'), /One moment/);
  const t = log.find((c) => c.name === 'token');
  assert.ok(t, 'sign-in still sent');
  assert.equal(tokenOf(t.body), undefined);
  await page.close_();
}
{
  const log = [];
  const { page } = await openPage(ADMIN, { routes: authRoutes(log), turnstile: 'error' });
  await page.waitForSelector('#gateCaptcha .ts-stub', { state: 'attached' });
  await page.fill('#email', 'pitchmarketadmin@gmail.com');
  await page.fill('#password', 'secret123');
  await page.waitForTimeout(100);
  await page.click('#signInBtn');
  await page.waitForFunction(() => document.getElementById('gateMsg').textContent.length > 0);
  assert.ok(log.find((c) => c.name === 'token'), 'admin sign-in still sent');
  await page.close_();
}

// 9. A double click sends one request, so the single-use token isn't sent twice.
{
  const log = [];
  const slow = async (req) => { log.push({ name: 'token', body: req.postDataJSON() }); await new Promise((r) => setTimeout(r, 300)); return withStatus(400, { message: 'Invalid login credentials' }); };
  const { page } = await openPage(SITE, { routes: { token: slow } });
  await openAuthBox(page);
  await fill(page);
  await page.dblclick('#authSubmit');
  await page.waitForFunction(() => document.getElementById('authMsg').textContent.length > 0);
  await page.waitForTimeout(400);
  assert.equal(log.length, 1);
  await page.close_();
}

// 10. Opened and closed before the script loads: the widget is drawn when the
//     box is next opened, at the right size, not into the hidden box.
{
  const { page } = await openPage(SITE, { setup: async (_p, context) => {
    await context.route(/challenges\.cloudflare\.com/, async (r) => { await new Promise((res) => setTimeout(res, 500)); return r.fallback(); });
  } });
  await page.evaluate(() => openAuth());
  await page.click('#authClose');
  await page.waitForTimeout(800);
  assert.equal(await page.locator('#authCaptcha .ts-stub').count(), 0);
  await page.evaluate(() => openAuth());
  await page.waitForSelector('#authCaptcha .ts-stub', { state: 'attached' });
  assert.equal(await page.getAttribute('#authCaptcha .ts-stub', 'data-size'), 'flexible');
  await page.close_();
}

console.log('ok');
