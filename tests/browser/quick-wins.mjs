// Accessibility quick wins (research paper R2, R4, R13):
// 1. Price changes: the ▲/▼ arrow and number stay on screen but are hidden
//    from screen readers, which hear one phrase instead ("up 2.4 percent").
// 2. Ticker: a Pause button (remembered on this device); the copy that makes
//    the loop seamless is hidden from screen readers; with reduced motion the
//    tape stands still, can be swiped, and the button is not needed.
// 3. Trade window: a named dialog; focus moves in when it opens, stays inside
//    while it is open, goes back to the Buy button when it closes; Escape closes it.
// 4. Keyboard focus: a two-tone ring (white inside, near-black outside) in every theme.
import assert from 'node:assert/strict';
import { openPage } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const mk = (i, name, price, chg) => ({ id: 'bbbbbbbb-0000-0000-0000-00000000000' + i, name, league: 'epl', league_label: 'Premier League',
  league_order: 1, tier: 'ENG · TIER 1', price, chg, closed: false, ucl_stage: null });
const TEAMS = () => [mk(1, 'Arsenal', 100, 2.4), mk(2, 'Chelsea', 90, -1.8), mk(3, 'Everton', 41.5, 0)];
const signedIn = {
  teams: TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
  holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [], bets: () => [],
};

async function run(name, opts, fn) {
  const { page, errors, browser } = await openPage(URL_, { routes: { teams: TEAMS }, ...opts });
  try {
    await page.waitForFunction(() => teamsLoaded, null, { timeout: 8000 });
    await page.waitForSelector('#tableBody tr:not(.sk-row)', { timeout: 8000 });   // real rows, not placeholders
    await fn(page);
    assert.deepEqual(errors, [], 'page errors');
    console.log('ok -', name);
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

// 1. Spoken labels for price changes.
await run('price changes are spoken as words, not arrows', {}, async (page) => {
  // No arrow anywhere on the page is left for a screen reader to read out.
  const exposed = await page.evaluate(() => {
    const out = [];
    const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      const n = walk.currentNode;
      if (/[▲▼]/.test(n.nodeValue) && !n.parentElement.closest('[aria-hidden="true"]') && n.parentElement.offsetParent !== null) out.push(n.parentElement.outerHTML.slice(0, 120));
    }
    return out;
  });
  assert.deepEqual(exposed, [], 'arrows exposed to screen readers');

  const tableSnap = await page.locator('#tableBody').ariaSnapshot();
  assert.match(tableSnap, /up 2\.4 percent/);
  assert.match(tableSnap, /down 1\.8 percent/);
  assert.match(tableSnap, /no change/, 'a 0.0% move is "no change"');
  assert.doesNotMatch(tableSnap, /[▲▼]/);
  // The visible text is unchanged.
  const chips = await page.$$eval('#tableBody .chip', (els) => els.map((e) => e.querySelector('[aria-hidden="true"]').textContent));
  assert.deepEqual(chips, ['▲ 2.4%', '▼ 1.8%', '▲ 0.0%']);
  // Labels set with textContent before now use the same pattern.
  const hero = await page.locator('#heroChartChg').ariaSnapshot();
  assert.match(hero, /(up|down) \d+\.\d percent|no change/);
  assert.doesNotMatch(hero, /[▲▼]/);
});

// 2. The ticker.
await run('ticker can be paused, and remembers it', {}, async (page) => {
  const btn = page.locator('#tickerToggle');
  assert.equal(await btn.getAttribute('type'), 'button');
  assert.equal(await btn.getAttribute('aria-label'), 'Pause prices');
  assert.equal(await btn.getAttribute('aria-pressed'), 'false');
  const state = () => page.$eval('#tickerTrack', (t) => getComputedStyle(t).animationPlayState);
  await page.mouse.move(640, 600);   // the pointer starts at the top-left corner, over the tape
  assert.equal(await state(), 'running');
  assert.ok((await btn.boundingBox()).width >= 24 && (await btn.boundingBox()).height >= 24, 'target at least 24 px');

  await btn.focus();
  await page.keyboard.press('Space');
  assert.equal(await btn.getAttribute('aria-pressed'), 'true');
  await page.mouse.move(640, 600);   // not hovering the tape
  await page.locator('#tableBody').click({ position: { x: 5, y: 5 } }).catch(() => {});
  assert.equal(await state(), 'paused', 'paused after keyboard toggle, without hover or focus');

  await page.reload();
  await page.waitForFunction(() => teamsLoaded, null, { timeout: 8000 });
  assert.equal(await page.locator('#tickerToggle').getAttribute('aria-pressed'), 'true', 'remembered after reload');
  assert.equal(await state(), 'paused');
  await page.locator('#tickerToggle').click();
  await page.mouse.move(640, 600);
  assert.equal(await page.locator('#tickerToggle').getAttribute('aria-pressed'), 'false');
  assert.equal(await state(), 'running', 'Play restarts the tape even while the button keeps focus');
  // Its focus ring sits inside the button, since the tape clips anything outside.
  await page.locator('#tickerToggle').focus();
  await page.keyboard.press('Shift+Tab'); await page.keyboard.press('Tab');
  const ring = await page.$eval('#tickerToggle', (b) => ({ off: getComputedStyle(b).outlineOffset, shadow: getComputedStyle(b).boxShadow }));
  assert.equal(ring.off, '-3px');
  assert.match(ring.shadow, /inset/);
});

await run('ticker loop copy is hidden from screen readers', {}, async (page) => {
  const ticks = await page.$$eval('#tickerTrack .tick', (els) => els.map((e) => ({ hidden: e.getAttribute('aria-hidden') === 'true', text: e.textContent })));
  assert.equal(ticks.length, 6);
  assert.deepEqual(ticks.map((t) => t.hidden), [false, false, false, true, true, true]);
  const snap = await page.locator('#tickerTrack').ariaSnapshot();
  assert.equal((snap.match(/ARSE/g) || []).length, 1, 'each club heard once: ' + snap);
});

await run('reduced motion: ticker stands still and can be swiped', { contextOptions: { reducedMotion: 'reduce' } }, async (page) => {
  const s = await page.evaluate(() => ({
    anim: getComputedStyle(document.getElementById('tickerTrack')).animationName,
    overflow: getComputedStyle(document.querySelector('.ticker-wrap')).overflowX,
    toggle: getComputedStyle(document.getElementById('tickerToggle')).display,
    dup: getComputedStyle(document.querySelector('#tickerTrack .tick[aria-hidden="true"]')).display,
  }));
  assert.deepEqual(s, { anim: 'none', overflow: 'auto', toggle: 'none', dup: 'none' });
  assert.equal(await page.getAttribute('.ticker-wrap', 'tabindex'), '0', 'keyboard can reach the still tape to scroll it');
});

// 3. The trade window.
await run('trade window: named dialog, focus in, trapped, Escape returns focus', { session: USER, routes: signedIn }, async (page) => {
  const attrs = await page.$eval('#tradeOverlay', (o) => ({ role: o.getAttribute('role'), modal: o.getAttribute('aria-modal'),
    label: document.getElementById(o.getAttribute('aria-labelledby'))?.textContent.trim() }));
  assert.deepEqual(attrs, { role: 'dialog', modal: 'true', label: 'Trade' });
  assert.equal(await page.getAttribute('#tradeClose', 'aria-label'), 'Close trade');

  const buy = page.locator('#tableBody .buy-btn[data-id]').first();
  await buy.waitFor({ timeout: 8000 });
  await buy.focus();
  await page.keyboard.press('Enter');
  await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
  const inside = () => page.evaluate(() => document.getElementById('tradeOverlay').contains(document.activeElement));
  assert.ok(await inside(), 'focus moved into the trade window');

  for (let i = 0; i < 25; i++) { await page.keyboard.press('Tab'); assert.ok(await inside(), 'Tab stays inside (' + i + ')'); }
  for (let i = 0; i < 25; i++) { await page.keyboard.press('Shift+Tab'); assert.ok(await inside(), 'Shift+Tab stays inside (' + i + ')'); }

  await page.keyboard.press('Escape');
  await page.waitForFunction(() => !document.querySelector('#tradeOverlay.open'), null, { timeout: 3000 });
  assert.ok(await page.evaluate(() => document.activeElement && document.activeElement.matches('#tableBody .buy-btn[data-id]')),
    'focus back on the Buy button');
});

await run('trade window: the close button also returns focus', { session: USER, routes: signedIn }, async (page) => {
  const buy = page.locator('#tableBody .buy-btn[data-id]').nth(1);
  await buy.waitFor({ timeout: 8000 });
  await buy.focus();
  await page.keyboard.press('Enter');
  await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
  await page.click('#tradeClose');
  await page.waitForFunction(() => !document.querySelector('#tradeOverlay.open'), null, { timeout: 3000 });
  assert.equal(await page.evaluate(() => document.activeElement.dataset.id), await buy.getAttribute('data-id'));
  await page.keyboard.press('Escape');   // nothing open: harmless
});

await run('trade window: focus finds the new Buy button if the table was redrawn', { session: USER, routes: signedIn }, async (page) => {
  const buy = page.locator('#tableBody .buy-btn[data-id]').nth(2);
  await buy.waitFor({ timeout: 8000 });
  const id = await buy.getAttribute('data-id');
  await buy.focus();
  await page.keyboard.press('Enter');
  await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
  await page.evaluate(() => drawTable('epl'));   // e.g. a live price update while the box is open
  await page.keyboard.press('Escape');
  await page.waitForFunction(() => !document.querySelector('#tradeOverlay.open'), null, { timeout: 3000 });
  assert.equal(await page.evaluate(() => document.activeElement.matches('.buy-btn') && document.activeElement.dataset.id), id);
});

// 4. Two-tone focus ring, including the phone bottom bar.
for (const theme of ['normal', 'light', 'stickers', 'chalk']) {
  await run('two-tone focus ring (' + theme + ')', { storage: { 'pm-theme': theme } }, async (page) => {
    await page.keyboard.press('Tab');
    await page.keyboard.press('Tab');
    const ring = await page.evaluate(() => {
      const s = getComputedStyle(document.activeElement);
      return { style: s.outlineStyle, width: s.outlineWidth, color: s.outlineColor, shadow: s.boxShadow };
    });
    assert.equal(ring.style, 'solid');
    assert.equal(ring.width, '3px');
    assert.equal(ring.color, 'rgb(11, 12, 12)');
    assert.match(ring.shadow, /rgb\(255, 255, 255\)/);
  });
}

for (const theme of ['floodlights', 'terrace']) {
  await run('white inner ring beats the theme button shadow (' + theme + ')', {
    session: USER, routes: { ...signedIn, 'rpc/my_plan': () => ({ tier: 'pro', source: 'stripe', has_subscription: true }) },
    storage: { 'pm-theme': theme, 'pm-theme-pro': JSON.stringify({ theme }) },
  }, async (page) => {
    await page.waitForFunction((t) => document.documentElement.getAttribute('data-theme') === t && planStatus === 'ok', theme, { timeout: 8000 });
    const btn = page.locator('.btn-primary:visible').first();
    await btn.focus();
    await page.keyboard.press('Shift+Tab'); await page.keyboard.press('Tab');
    const shadow = await page.evaluate(() => getComputedStyle(document.activeElement).boxShadow);
    assert.match(shadow, /^rgb\(255, 255, 255\) 0px 0px 0px 2px$/, shadow);
  });
}

await run('two-tone focus ring on the phone bottom bar', { viewport: { width: 390, height: 844 } }, async (page) => {
  await page.focus('#mNav .m-nav-btn');
  await page.keyboard.press('Tab');
  const ring = await page.evaluate(() => {
    const el = document.activeElement, s = getComputedStyle(el);
    return { inNav: !!el.closest('#mNav'), color: s.outlineColor, width: s.outlineWidth, shadow: s.boxShadow };
  });
  assert.ok(ring.inNav, 'focus still in the bottom bar');
  assert.equal(ring.color, 'rgb(11, 12, 12)');
  assert.equal(ring.width, '3px');
  assert.match(ring.shadow, /rgb\(255, 255, 255\)/);
});

console.log('quick-wins: all passed');
