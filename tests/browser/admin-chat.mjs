// Admin "Recent chat" tab: the list (escaped, auto posts, deleted rows), Delete
// (confirm, league_chat_delete with the id, reload) and the tab before
// supabase-chat-1.sql has run.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/admin.html';
const ADMIN = { id: 'a1', email: 'pitchmarketadmin@gmail.com' };
const HINT = 'Run supabase-chat-1.sql to turn on league chat.';
const MISSING = { code: 'PGRST202', message: 'Could not find the function public.admin_recent_chat(p_limit) in the schema cache' };
const ROWS = [
  { id: 12, league_name: 'Sunday <b>XI</b>', name: 'Sam <img src=x onerror=alert(1)>', body: '<img src=x onerror=alert(1)> &amp; hi', deleted: false, created_at: '2026-12-07T10:30:00Z' },
  { id: 11, league_name: 'Sunday <b>XI</b>', name: null, body: 'Week ending 30 Nov: Sam topped the league with +4.2%.', deleted: false, created_at: '2026-12-07T07:00:00Z' },
  { id: 10, league_name: 'Pals', name: 'Kim', body: null, deleted: true, created_at: '2026-12-06T12:00:00Z' },
];

async function run(name, fn, { chat = ROWS, missing = false } = {}) {
  const state = { deletes: [], list: chat };
  const routes = {
    'rpc/admin_recent_chat': (req) => (missing ? withStatus(404, MISSING) : state.list),
    'rpc/league_chat_delete': (req) => {
      const b = req.postDataJSON();
      state.deletes.push(b);
      state.list = state.list.map((r) => (r.id === b.p_message ? { ...r, deleted: true, body: null } : r));
      return null;
    },
  };
  const { page, errors, browser } = await openPage(URL_, { session: ADMIN, routes });
  try {
    await page.click('.section-tab[data-pane="chatPane"]');
    await page.waitForFunction(() => document.getElementById('chatHint').dataset.loaded === '1', null, { timeout: 8000 });
    await fn(page, state);
    const failed = errors.filter((e) => e.includes('Failed to load resource'));
    assert.deepEqual(errors.filter((e) => !failed.includes(e)), [], 'page errors');
    assert.equal(failed.length, missing ? 1 : 0, 'failed loads');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const text = (page, sel) => page.textContent(sel).then((t) => t.replace(/\s+/g, ' '));

await run('list', async (page) => {
  const rows = await page.$$eval('#chatTable tbody tr', (trs) => trs.map((t) => t.textContent.replace(/\s+/g, ' ')));
  assert.equal(rows.length, 3);
  assert.match(rows[0], /Sunday <b>XI<\/b>/, 'league escaped');
  assert.match(rows[0], /Sam <img src=x onerror=alert\(1\)>/, 'name escaped');
  assert.match(rows[0], /<img src=x onerror=alert\(1\)> &amp; hi/, 'body shown literally');
  assert.match(rows[0], /10:30/, 'UK time (GMT in December)');
  assert.match(rows[1], /PitchMarket/);
  assert.match(rows[1], /auto/);
  assert.match(rows[2], /Kim/);
  assert.match(rows[2], /Deleted/);
  assert.equal(await page.locator('#chatTable img, #chatTable b').count(), 0, 'no HTML injected');
  assert.equal(await page.locator('#chatTable .chat-del').count(), 2, 'no Delete on a deleted row');
  assert.equal(await text(page, '#chatHint'), '');
});

await run('delete', async (page, state) => {
  let asked = 0;
  page.on('dialog', (d) => { asked++; d.accept(); });
  await page.click('#chatTable tr[data-id="11"] .chat-del');
  await page.waitForFunction(() => document.querySelectorAll('#chatTable .chat-del').length === 1, null, { timeout: 5000 });
  assert.equal(asked, 1, 'confirmed once');
  assert.deepEqual(state.deletes, [{ p_message: 11 }]);
  assert.match(await text(page, '#chatTable tr[data-id="11"]'), /Deleted/);
});

await run('delete declined', async (page, state) => {
  page.on('dialog', (d) => d.dismiss());
  await page.click('#chatTable tr[data-id="12"] .chat-del');
  assert.deepEqual(state.deletes, []);
  assert.equal(await page.locator('#chatTable .chat-del').count(), 2);
});

await run('missing function', async (page) => {
  assert.equal(await text(page, '#chatHint'), HINT);
  assert.equal(await page.locator('#chatTable tbody tr').count(), 0);
}, { missing: true });

console.log('ok');
