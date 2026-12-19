// Readability (research paper R1): in every theme, all text must stand out
// from what is behind it — at least 4.5:1 for normal text, 3:1 for large
// text (WCAG 1.4.3). axe-core measures every visible piece of text.
// Checked per theme: signed-in page, the trade window open, signed out,
// and the phone layout.
// Needs axe-core: npm install --no-save axe-core@4.10.2
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { openPage } from './harness.mjs';

const require = createRequire(import.meta.url);
const AXE = require.resolve('axe-core/axe.min.js');
const URL_ = 'http://127.0.0.1:8765/index.html';
const THEMES = ['normal', 'light', 'contrast', 'broadcast', 'grid', 'analyst', 'gold', 'stock', 'football', 'fifa', 'fm', 'programme',
  'stickers', 'chalk', 'newspaper', 'retro', 'floodlights', 'trophy', 'terrace'];
const PRO = ['floodlights', 'trophy', 'terrace'];
const mk = (i, name, price, chg) => ({ id: 'bbbbbbbb-0000-0000-0000-' + String(i).padStart(12, '0'), name, league: 'epl',
  league_label: 'Premier League', league_order: 1, tier: 'ENG · TIER 1', price, chg, closed: false, ucl_stage: null });
// Rises, falls and a flat price, so every chip colour is on screen.
const TEAMS = () => [mk(1, 'Arsenal', 300, 0.3), mk(2, 'Liverpool', 268.6, -1.1), mk(3, 'Chelsea', 237.3, 2.1),
  mk(4, 'Everton', 205.9, -2.5), mk(5, 'Fulham', 174.5, 0)];
const signedIn = (tier) => ({
  teams: TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => (tier === 'pro' ? { tier: 'pro', source: 'stripe', has_subscription: true } : { tier: 'free', source: null, has_subscription: false }),
  holdings: () => [], trades: () => [], watchlist: () => [], bets: () => [],
  // One unread alert, so the red count badge on the bell is showing.
  notifications: () => [{ id: 'n1', team_id: 'bbbbbbbb-0000-0000-0000-000000000001', kind: 'above', threshold: 250,
    price: 300, team_name: 'Arsenal', read: false, created_at: '2026-12-01T12:00:00Z' }],
});

async function failures(page, include) {
  await page.addScriptTag({ path: AXE });
  return page.evaluate(async (inc) => {
    const r = await axe.run(inc ? { include: [inc] } : document, { runOnly: ['color-contrast'] });
    return r.violations.flatMap((v) => v.nodes.map((n) => {
      const d = (n.any[0] || {}).data || {};
      return n.target.join(' ') + ' — ' + d.fgColor + ' on ' + d.bgColor + ' = ' + d.contrastRatio + ' (needs ' + d.expectedContrastRatio + ')';
    }));
  }, include);
}

// Small solid badges axe can skip (the one-letter logo tile, for example):
// measure text against background ourselves.
async function badges(page) {
  return page.evaluate(() => {
    const lin = (v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; };
    const lum = (c) => { const [r, g, b] = c.match(/[\d.]+/g).map(Number); return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b); };
    const out = [];
    const ratio = (x, y) => { const [a, b] = [lum(x), lum(y)].sort((p, q) => q - p); return (a + 0.05) / (b + 0.05); };
    // Small solid badges.
    for (const sel of ['#brandMark', '#notifBadge', '#proBadge']) {
      const el = document.querySelector(sel);
      if (!el || !el.offsetParent) continue;
      const cs = getComputedStyle(el);
      if (cs.backgroundImage !== 'none' || /rgba\(.*, 0\)|transparent/.test(cs.backgroundColor)) continue;
      const r = ratio(cs.color, cs.backgroundColor);
      if (r < 4.5) out.push(sel + ' — ' + cs.color + ' on ' + cs.backgroundColor + ' = ' + r.toFixed(2) + ' (needs 4.5:1)');
    }
    // Text on a gradient (axe can't judge these): every colour stop must pass.
    for (const el of document.querySelectorAll('button, a, .pro-btn, .brand-mark, .badge-pop')) {
      if (!el.offsetParent || !el.textContent.trim()) continue;
      const cs = getComputedStyle(el);
      if (!cs.backgroundImage.includes('gradient')) continue;
      const stops = cs.backgroundImage.match(/rgba?\([^)]*\)/g) || [];
      const size = parseFloat(cs.fontSize), bold = Number(cs.fontWeight) >= 700;
      const need = size >= 24 || (bold && size >= 18.66) ? 3 : 4.5;
      const worst = Math.min(...stops.map((c) => ratio(cs.color, c)));
      if (worst < need) out.push((el.id ? '#' + el.id : el.className) + ' «' + el.textContent.trim().slice(0, 20) + '» — ' + cs.color + ' on gradient, worst stop ' + worst.toFixed(2) + ' (needs ' + need + ':1)');
    }
    return out;
  });
}

async function check(theme, label, opts, fn) {
  const storage = { 'pm-theme': theme, ...(PRO.includes(theme) ? { 'pm-theme-pro': JSON.stringify({ theme }) } : {}) };
  const { page, browser } = await openPage(URL_, { storage, contextOptions: { reducedMotion: 'reduce' }, ...opts });
  try {
    await page.waitForFunction(() => teamsLoaded, null, { timeout: 10000 });
    await page.waitForSelector('#tableBody tr:not(.sk-row)', { timeout: 8000 });
    await page.waitForTimeout(400);
    return (await fn(page)).map((x) => theme + ' / ' + label + ': ' + x);
  } finally { await browser.close(); }
}

const problems = [];
for (const theme of THEMES) {
  const tryIt = async (label, opts, fn) => {
    try { problems.push(...await check(theme, label, opts, fn)); } catch (e) { problems.push(theme + ' / ' + label + ': ' + e.message); }
  };
  await tryIt('signed in', { session: { id: 'u1', email: 'fan@example.com' }, routes: signedIn(PRO.includes(theme) ? 'pro' : 'free') }, async (page) => {
    await page.waitForSelector('#notifBadge', { state: 'visible', timeout: 8000 });
    const page1 = (await failures(page)).concat(await badges(page));
    await page.locator('#tableBody .buy-btn[data-id]').first().click();
    await page.waitForSelector('#tradeOverlay.open', { timeout: 8000 });
    await page.waitForTimeout(300);
    const trade = await failures(page, '#tradeOverlay');
    await page.evaluate(() => showTradeTab('bet'));
    await page.waitForTimeout(200);
    const bet = await failures(page, '#tradeOverlay');
    return page1.concat(trade.map((x) => 'trade window: ' + x), bet.map((x) => 'trade window, Bet tab: ' + x));
  });
  await tryIt('signed out, phone', { routes: { teams: TEAMS }, viewport: { width: 390, height: 844 } }, async (page) => {
    const front = (await failures(page)).concat(await badges(page));
    await page.evaluate(() => openAuth());
    await page.waitForSelector('#authOverlay.open', { timeout: 5000 });
    await page.waitForTimeout(300);
    return front.concat((await failures(page, '#authOverlay')).map((x) => 'sign-in window: ' + x), (await badges(page)).map((x) => 'sign-in window: ' + x));
  });
  console.log((problems.some((p) => p.startsWith(theme + ' ')) ? 'FAIL - ' : 'ok - ') + theme);
}
assert.equal(problems.length, 0, 'Text that is hard to read:\n  ' + problems.join('\n  '));
console.log('PASS theme-contrast: all text readable in all ' + THEMES.length + ' themes');
