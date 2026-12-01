// Admin "Stats" tab: totals, 30-day bars, countries (Unknown for null),
// players with Regular/Drifting tags, escaping, and the tab before
// supabase-stats-1.sql has run.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/admin.html';
const ADMIN = { id: 'a1', email: 'pitchmarketadmin@gmail.com' };
const today = new Date();
const day = (n) => new Date(today.getTime() - n * 864e5).toISOString().slice(0, 10);
const STATS = {
  totals: { today: { visits: 14, players: 6 }, d7: { visits: 82, players: 11 }, d30: { visits: 310, players: 15 } },
  daily: Array.from({ length: 30 }, (_, i) => ({ day: day(29 - i), visits: i === 29 ? 14 : i, players: i === 29 ? 6 : 0 })),
  countries: [{ country: 'GB', visits: 190 }, { country: 'US', visits: 100 }, { country: null, visits: 20 }],
  players: [
    { name: 'Jake <b>', last_visit: new Date().toISOString(), days_7: 6, days_30: 20, tag: 'regular' },
    { name: 'Sam', last_visit: new Date(today.getTime() - 9 * 864e5).toISOString(), days_7: 0, days_30: 3, tag: 'drifting' },
  ],
};

async function run(name, rpc, fn) {
  const { page, errors, browser } = await openPage(URL_, { session: ADMIN, routes: { 'rpc/admin_visitor_stats': rpc } });
  try {
    await page.click('.section-tab[data-pane="statsPane"]');
    await page.waitForFunction(() => document.getElementById('statsBody').dataset.loaded === '1', null, { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors.filter((e) => !e.includes('Failed to load resource')), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

await run('renders', () => STATS, async (page) => {
  const text = await page.locator('#statsBody').innerText();
  for (const s of ['14', '82', '310', '6', '11', '15']) assert.ok(text.includes(s), 'total ' + s);
  assert.equal(await page.locator('#statsBody .st-bar').count(), 30, '30 bars');
  assert.match(text, /United Kingdom[\s\S]*61%/, 'UK share');
  assert.match(text, /United States/, 'US');
  assert.match(text, /Unknown[\s\S]*6%/, 'Unknown for null');
  assert.match(text, /Jake <b>/, 'name shown as text');
  assert.equal(await page.locator('#statsBody b').count(), 0, 'name escaped');
  assert.match(text, /Regular/, 'Regular tag');
  assert.match(text, /Drifting/, 'Drifting tag');
  assert.match(text, /9 days ago/, 'last visit wording');
  assert.match(text, /today/i, 'today wording');
});

await run('migration missing', () => withStatus(404, { code: 'PGRST202', message: 'Could not find the function public.admin_visitor_stats' }), async (page) => {
  assert.match(await page.locator('#statsBody').innerText(), /Run supabase-stats-1\.sql to turn on visitor stats\./);
});

console.log('ok');
