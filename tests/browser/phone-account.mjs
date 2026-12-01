// On a phone the top bar has an account button: "Sign in" when signed out
// (opens the sign-in box), the coin balance when signed in (opens the
// account box, which has Sign out).
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const PHONE = { width: 390, height: 844 };

{
  const { page, errors, browser } = await openPage(URL_, { viewport: PHONE, routes: { teams: () => [] } });
  try {
    const btn = page.locator('#mAccountBtn');
    await btn.waitFor({ state: 'visible', timeout: 8000 });
    assert.equal((await btn.innerText()).trim(), 'Sign in');
    await btn.click();
    await page.locator('#authOverlay.open').waitFor({ timeout: 5000 });
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    assert.ok(overflow <= 0, 'no sideways scroll');
    assert.deepEqual(errors, []);
  } finally { await browser.close(); }
}

{
  let signedOut = false;
  const routes = {
    teams: () => [],
    profiles: () => ({ coin_balance: 2310.4, display_name: 'Fan' }),
    logout: () => { signedOut = true; return {}; },
  };
  const { page, errors, browser } = await openPage(URL_, { viewport: PHONE, routes, session: { id: 'u1', email: 'fan@example.com' } });
  try {
    const btn = page.locator('#mAccountBtn');
    await page.waitForFunction(() => /2,310/.test(document.getElementById('mAccountBtn').textContent), null, { timeout: 8000 });
    await btn.click();
    await page.locator('#nameOverlay.open').waitFor({ timeout: 5000 });
    const out = page.locator('#nameSignOut');
    assert.ok(await out.isVisible(), 'Sign out in the account box');
    await out.click();
    await page.waitForFunction(() => document.getElementById('mAccountBtn').textContent.trim() === 'Sign in', null, { timeout: 8000 });
    assert.ok(!(await page.locator('#nameOverlay.open').count()), 'account box closed');
    assert.ok(signedOut, 'signed out with Supabase');
    assert.deepEqual(errors, []);
  } finally { await browser.close(); }
}

// On a computer the button stays hidden (the top bar already has Sign in).
{
  const { page, browser } = await openPage(URL_, { routes: { teams: () => [] } });
  try {
    await page.waitForTimeout(800);
    assert.ok(!(await page.locator('#mAccountBtn').isVisible()), 'hidden on desktop');
  } finally { await browser.close(); }
}
console.log('ok');
