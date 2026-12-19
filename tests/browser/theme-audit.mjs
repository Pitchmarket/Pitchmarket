// Theme audit: a repeatable "before and after" record for design changes.
// For every theme it saves a phone (390 px) and a desktop (1280 px)
// screenshot of the front page and the Market, and runs the axe
// accessibility checker on the desktop page. Nothing is asserted: it
// writes a report for a person to compare.
//
// Usage (test server on 127.0.0.1:8765, as for the other browser tests):
//   npm install --no-save axe-core@4.10.2
//   AUDIT_OUT=/some/folder node tests/browser/theme-audit.mjs
// Writes <AUDIT_OUT>/<theme>-phone.png, <theme>-desktop.png and report.json,
// and prints a table of axe findings per theme. Real Google Fonts are used,
// so the screenshots match what players see.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { openPage } from './harness.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const AXE = path.join(ROOT, 'node_modules/axe-core/axe.min.js');
const URL_ = 'http://127.0.0.1:8765/index.html';
const OUT = process.env.AUDIT_OUT;
if (!OUT) { console.error('Set AUDIT_OUT to a folder for the screenshots and report.'); process.exit(1); }
if (!fs.existsSync(AXE)) { console.error('axe-core is missing: npm install --no-save axe-core@4.10.2'); process.exit(1); }
fs.mkdirSync(OUT, { recursive: true });

const THEMES = ['normal', 'light', 'contrast', 'broadcast', 'grid', 'analyst', 'gold', 'stock', 'football', 'fifa', 'fm', 'programme', 'stickers',
  'chalk', 'newspaper', 'retro', 'floodlights', 'trophy', 'terrace'];
const mk = (i, name, price, chg) => ({ id: 'bbbbbbbb-0000-0000-0000-' + String(i).padStart(12, '0'), name, league: 'epl',
  league_label: 'Premier League', league_order: 1, tier: 'ENG · TIER 1', price, chg, closed: false, ucl_stage: null });
const TEAMS = ['Arsenal', 'Liverpool', 'Chelsea', 'Everton', 'Fulham', 'Brentford', 'Wolves', 'Burnley']
  .map((n, i) => mk(i + 1, n, 300 - i * 31.37, i % 3 === 1 ? -(i * 0.7 + 0.4) : i * 0.9 + 0.3));
// Pro skins only stay applied for a paying plan, so the audit signs in as a Pro player.
const routes = {
  teams: () => TEAMS,
  profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
  'rpc/my_plan': () => ({ tier: 'pro', source: 'stripe', has_subscription: true }),
  holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [],
};
const realFonts = async (page) => { await page.route(/fonts\.(googleapis|gstatic)\.com/, (r) => r.continue()); };

async function shot(theme, viewport, file, audit) {
  const { page, browser } = await openPage(URL_, {
    routes, viewport, session: { id: 'u1', email: 'fan@example.com' },
    storage: { 'pm-theme': theme, ...(['floodlights', 'trophy', 'terrace'].includes(theme) ? { 'pm-theme-pro': JSON.stringify({ theme }) } : {}) },
    setup: realFonts,
    contextOptions: { reducedMotion: 'reduce' },   // freeze the ticker so pictures line up
  });
  try {
    await page.waitForFunction(() => typeof teamsLoaded !== 'undefined' && teamsLoaded, null, { timeout: 10000 }).catch(() => {});
    await page.evaluate(() => document.fonts && document.fonts.ready);
    await page.waitForTimeout(600);
    const applied = await page.getAttribute('html', 'data-theme');
    await page.screenshot({ path: path.join(OUT, file) });
    let result = null;
    if (audit) {
      await page.addScriptTag({ path: AXE });
      result = await page.evaluate(async () => {
        const r = await window.axe.run(document, { resultTypes: ['violations'] });
        return r.violations.map((v) => ({ id: v.id, impact: v.impact, nodes: v.nodes.length,
          sample: v.nodes.slice(0, 3).map((n) => n.target.join(' ')) }));
      });
    }
    return { applied, result };
  } finally { await browser.close(); }
}

const report = {};
for (const theme of THEMES) {
  await shot(theme, { width: 390, height: 844 }, theme + '-phone.png', false);
  const { applied, result } = await shot(theme, { width: 1280, height: 900 }, theme + '-desktop.png', true);
  report[theme] = { applied, violations: result };
  const total = result.reduce((s, v) => s + v.nodes, 0);
  console.log(theme.padEnd(12), (applied === theme ? '' : '(fell back to ' + applied + ') ').padEnd(4),
    String(total).padStart(4), 'issues:', result.map((v) => v.id + '×' + v.nodes).join(', '));
}
fs.writeFileSync(path.join(OUT, 'report.json'), JSON.stringify(report, null, 2));
console.log('Saved to', OUT);
