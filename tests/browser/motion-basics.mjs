// Shared motion basics: switches whose knob squashes as it travels, menus
// that grow out of the button that opened them (and shrink back without
// blocking taps), all off for reduced motion, and right in every theme.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const signedIn = {
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  watchlist: () => [],
  notifications: () => [],
  'rpc/my_plan': () => ({ tier: 'free', source: 'free', has_subscription: false }),
  'rpc/my_email_prefs': () => ({ recap: true, preview: false, answered: true }),
  'rpc/set_email_prefs': () => null,
  'rpc/touch_last_seen': () => null,
};

async function run(name, url, opts, fn) {
  const { page, errors, browser } = await openPage(url, opts);
  try {
    if (opts.reduced) await page.emulateMedia({ reducedMotion: 'reduce' });
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// Horizontal scale of the knob next to a switch's input, from its computed matrix.
const knobScale = (page, id) => page.evaluate((id) => {
  const knob = document.getElementById(id).closest('.pm-switch').querySelector('.pm-knob');
  const m = getComputedStyle(knob).transform;
  if (m === 'none') return 1;
  return Number(m.match(/matrix\(([^,]+)/)[1]);
}, id);

// Where the menu grows from, and where the trigger's centre is, both relative to the menu's box.
const origin = (page, menuId, btnId) => page.evaluate(([menuId, btnId]) => {
  const menu = document.getElementById(menuId), btn = document.getElementById(btnId);
  const m = menu.getBoundingClientRect(), b = btn.getBoundingClientRect();
  const [ox, oy] = getComputedStyle(menu).transformOrigin.split(' ').map(parseFloat);
  return { ox, oy, bx: b.left + b.width / 2 - m.left, by: b.top + b.height / 2 - m.top };
}, [menuId, btnId]);

// Opens a menu, checks its origin, closes it, and checks it stops taking taps at once.
async function menuOpensAndCloses(page, menuId, btnId) {
  await page.click('#' + btnId);
  assert.ok(await page.evaluate((id) => document.getElementById(id).classList.contains('open'), menuId), menuId + ' open');
  await page.waitForTimeout(300);
  const o = await origin(page, menuId, btnId);
  assert.ok(Math.abs(o.ox - o.bx) <= 2 && Math.abs(o.oy - o.by) <= 2, menuId + ' grows from its button: ' + JSON.stringify(o));
  await page.click('#' + btnId);
  const now = await page.evaluate((id) => { const m = document.getElementById(id); return [m.classList.contains('open'), getComputedStyle(m).pointerEvents]; }, menuId);
  assert.deepEqual(now, [false, 'none'], menuId + ' closed and takes no taps at once');
  await page.waitForFunction((id) => getComputedStyle(document.getElementById(id)).visibility === 'hidden', menuId, { timeout: 300 });
}

// 1. Switches: inside a .pm-switch, clicking toggles, the knob squashes on the way and settles round.
await run('switch squash', BASE + '#email-settings', { session: USER, routes: signedIn }, async (page) => {
  await page.locator('#emailSettings').waitFor({ state: 'visible', timeout: 8000 });
  assert.equal(await page.evaluate(() => typeof motionOK === 'function' && motionOK()), true, 'motionOK() is true');
  for (const id of ['emailRecap', 'emailPreview', 'helpShowAgain']) {
    assert.equal(await page.evaluate((id) => !!document.getElementById(id).closest('label.pm-switch'), id), true, id + ' in a .pm-switch');
  }
  for (const id of ['emailPreview', 'emailRecap']) {
    const before = await page.locator('#' + id).isChecked();
    await page.locator('#' + id).click();
    await page.waitForTimeout(80);
    const mid = await knobScale(page, id);
    assert.ok(mid > 1, id + ': knob stretches mid-way (' + mid + ')');
    await page.waitForFunction(() => document.getElementById('emailMsg').textContent === 'Saved.');
    assert.equal(await page.locator('#' + id).isChecked(), !before, id + ' toggled');
    await page.waitForTimeout(400);
    assert.equal(await knobScale(page, id), 1, id + ': settles round');
  }
  // The help box switch, too.
  await page.locator('#nameClose').click();
  await page.click('#helpBtn');
  await page.locator('#helpOverlay.open').waitFor();
  await page.locator('#helpShowAgain').click();
  assert.equal(await page.locator('#helpShowAgain').isChecked(), true);
  await page.waitForTimeout(80);
  assert.ok(await knobScale(page, 'helpShowAgain') > 1, 'help switch stretches');
  await page.waitForTimeout(400);
  assert.equal(await knobScale(page, 'helpShowAgain'), 1);
  assert.equal(await page.evaluate(() => localStorage.getItem('pm-help')), 'on');
  // Keyboard: Space toggles, and the focus ring shows on the track.
  await page.locator('#helpShowAgain').focus();
  await page.keyboard.press('Space');
  assert.equal(await page.locator('#helpShowAgain').isChecked(), false, 'space toggles');
  const ring = await page.evaluate(() => getComputedStyle(document.querySelector('#helpShowAgain + .pm-knob-track')).outlineStyle);
  assert.equal(ring, 'solid', 'focus ring on the track');
});

// 2. Menus grow from their button and shrink back; closed menus take no taps.
await run('menu origin', BASE, { session: USER, routes: signedIn }, async (page) => {
  await page.locator('#notifWrap').waitFor({ state: 'visible', timeout: 8000 });
  await menuOpensAndCloses(page, 'themeMenu', 'themeBtn');
  await menuOpensAndCloses(page, 'notifPanel', 'notifBell');
});

// 3. Rapid toggling ends in the right state, and once closed the page behind takes the tap.
await run('menu rapid toggle', BASE, {}, async (page) => {
  await page.locator('#themeBtn').waitFor({ timeout: 8000 });
  await page.evaluate(() => { const b = document.getElementById('themeBtn'); b.click(); setTimeout(() => b.click(), 20); setTimeout(() => b.click(), 40); });
  await page.waitForTimeout(60);
  assert.equal(await page.evaluate(() => document.getElementById('themeMenu').classList.contains('open')), true, 'ends open');
  await page.waitForTimeout(300);
  const spot = await page.evaluate(() => { const r = document.getElementById('themeMenu').getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + 40 }; });
  await page.click('#themeBtn');
  const hit = await page.evaluate(({ x, y }) => { const el = document.elementFromPoint(x, y); return !!el && !document.getElementById('themeMenu').contains(el); }, spot);
  assert.equal(hit, true, 'the page behind takes the tap straight after closing');
});

// 4. Reduced motion: no squash, menus switch instantly.
await run('reduced motion', BASE + '#email-settings', { session: USER, routes: signedIn, reduced: true }, async (page) => {
  await page.locator('#emailSettings').waitFor({ state: 'visible', timeout: 8000 });
  assert.equal(await page.evaluate(() => motionOK()), false, 'motionOK() is false');
  await page.locator('#emailPreview').click();
  for (let i = 0; i < 6; i++) {
    assert.ok(await knobScale(page, 'emailPreview') <= 1, 'knob never stretches');
    await page.waitForTimeout(40);
  }
  await page.locator('#nameClose').click();
  await page.click('#themeBtn');
  const d = await page.evaluate(() => getComputedStyle(document.getElementById('themeMenu')).transitionDuration);
  assert.equal(d, '0s', 'menu has no transition');
  assert.equal(await page.evaluate(() => getComputedStyle(document.getElementById('themeMenu')).visibility), 'visible');
});

// 5. Every theme at 375 wide: the switch row and the theme menu stay on screen,
// and the knob stands out from its track on and off.
await run('themes', BASE + '#email-settings', { session: USER, routes: signedIn, viewport: { width: 375, height: 760 } }, async (page) => {
  await page.locator('#emailSettings').waitFor({ state: 'visible', timeout: 8000 });
  const themes = await page.evaluate(() => Object.keys(THEMES));
  assert.ok(themes.length >= 10, 'themes found');
  const inView = (sel) => page.evaluate((sel) => {
    const W = document.documentElement.clientWidth;
    return [...document.querySelectorAll(sel)].map((el) => el.getBoundingClientRect())
      .every((r) => r.left >= -0.5 && r.right <= W + 0.5) && document.documentElement.scrollWidth <= W;
  }, sel);
  for (const t of themes) {
    const c = await page.evaluate((t) => {
      applyTheme(t);
      const out = [];
      for (const id of ['emailRecap', 'emailPreview']) {
        const sw = document.getElementById(id).closest('.pm-switch');
        out.push([getComputedStyle(sw.querySelector('.pm-knob')).backgroundColor, getComputedStyle(sw.querySelector('.pm-knob-track')).backgroundColor]);
      }
      return out;
    }, t);
    for (const [knob, track] of c) assert.notEqual(knob, track, t + ': knob differs from track');
    assert.ok(await inView('#emailSettings .pm-switch, #emailSettings .pm-knob-track'), t + ': switch rows fit');
  }
  await page.locator('#nameClose').click();
  for (const t of themes) {
    await page.evaluate((t) => applyTheme(t), t);
    await page.click('#themeBtn');
    await page.waitForTimeout(250);
    assert.ok(await inView('#themeMenu'), t + ': theme menu fits');
    await page.click('#themeMenu .tm-done');   // on a phone the sheet's backdrop covers the button
  }
});

console.log('ok');
