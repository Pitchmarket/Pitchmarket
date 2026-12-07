// Admin "Emails" tab: the overview numbers and last runs, the settings form
// (switch, news, daily limit, reserve) and its checks, the 80-player warning,
// and the tab before supabase-emails-1.sql has run.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/admin.html';
const ADMIN = { id: 'a1', email: 'pitchmarketadmin@gmail.com' };
const EMAILS = { enabled: false, daily_limit: 100, reserve: 20, news: 'Old news', extra: 'kept' };
const WARNING = "More than 80 players get the Monday recap. Resend's free plan sends 100 a day; upgrade before the next recap.";
const MISSING = { code: 'PGRST202', message: 'Could not find the function public.admin_email_overview without parameters in the schema cache' };
const RUNS = [
  { id: 3, kind: 'recap', started_at: '2026-11-30T07:00:02Z', finished_at: '2026-11-30T07:01:10Z', sent: 40, skipped: 5, failed: 1,
    notes: { nothing: 3, limit: 2, ai_written: 38, ai_fallback: 2, achievements_refresh_failed: 4,
             failures: [{ user: 'u1', reason: 'Resend 422: <b>bad</b> address' }] } },
  { id: 2, kind: 'preview', started_at: '2026-11-27T18:00:01Z', finished_at: '2026-11-27T18:00:30Z', sent: 1, skipped: 0, failed: 0,
    notes: { test: true } },
  { id: 1, kind: 'recap', started_at: '2026-11-23T07:00:00Z', finished_at: null, sent: 0, skipped: 0, failed: 0, notes: {} },
];
const overview = (over = {}) => ({ recap_yes: 42, preview_yes: 17, answered: 60, players: 250, sent_today: 41, runs: RUNS, ...over });

async function run(name, fn, { ov = overview(), viewport, failedLoads = 0, settings = EMAILS } = {}) {
  const state = { upserts: [] };
  const routes = {
    site_settings: (req) => {
      if (req.method() === 'POST') { state.upserts.push(req.postDataJSON()); return []; }
      return settings ? [{ key: 'emails', value: settings }] : [];
    },
    'rpc/admin_email_overview': () => ov,
  };
  const { page, errors, browser } = await openPage(URL_, { session: ADMIN, routes, viewport });
  try {
    await page.click('.section-tab[data-pane="emailsPane"]');
    await page.waitForFunction(() => document.getElementById('emailsOverview').dataset.loaded === '1', null, { timeout: 8000 });
    await fn(page, state);
    const failed = errors.filter((e) => e.includes('Failed to load resource'));
    assert.equal(failed.length, failedLoads, 'failed loads');
    assert.deepEqual(errors.filter((e) => !failed.includes(e)), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}

const text = (page, sel) => page.textContent(sel).then((t) => t.replace(/\s+/g, ' '));

// 1. Overview numbers, the runs table and the test note.
await run('overview', async (page) => {
  const ov = await text(page, '#emailsOverview');
  assert.match(ov, /42/, 'recap yes');
  assert.match(ov, /17/, 'preview yes');
  assert.match(ov, /60 of 250/, 'answered of players');
  assert.match(ov, /41/, 'sent today');
  assert.ok(!ov.includes(WARNING), 'no warning at 42');
  const rows = await page.$$eval('#emailRunsTable tbody tr', (trs) => trs.map((t) => t.textContent.replace(/\s+/g, ' ')));
  assert.equal(rows.length, 3);
  assert.match(rows[0], /Monday recap/);
  assert.match(rows[0], /40/);
  assert.match(rows[0], /3 with nothing to say/);
  assert.match(rows[0], /2 over the daily limit/);
  assert.match(rows[0], /38 with AI wording, 2 plain/);
  assert.match(rows[0], /achievements refresh failed for 4/);
  assert.doesNotMatch(rows[1], /AI wording|achievements refresh/, 'no AI or refresh note without counts');
  assert.match(rows[0], /Resend 422: <b>bad<\/b> address/, 'reasons escaped as text');
  assert.equal(await page.locator('#emailRunsTable b').count(), 0);
  assert.match(rows[1], /Thursday preview/);
  assert.match(rows[1], /Test/);
  assert.match(rows[2], /Still running, or didn't finish/);
  const pane = await text(page, '#emailsPane');
  assert.match(pane, /Actions → Send PitchMarket emails → Run workflow/);
  assert.match(pane, /test_to/);
  // The form shows the stored settings.
  assert.equal(await page.isChecked('#emailsEnabled'), false);
  assert.equal(await page.inputValue('#emailsNews'), 'Old news');
  assert.equal(await page.inputValue('#emailsLimit'), '100');
  assert.equal(await page.inputValue('#emailsReserve'), '20');
});

// 2. Save writes the whole emails setting; bad numbers are refused.
await run('save', async (page, state) => {
  const status = '#emailsStatus';
  const tryNumbers = async (limit, reserve, re) => {
    await page.fill('#emailsLimit', limit);
    await page.fill('#emailsReserve', reserve);
    await page.click('#saveEmailsBtn');
    await page.waitForTimeout(100);
    assert.equal(state.upserts.length, 0, 'not saved: ' + limit + '/' + reserve);
    assert.match(await page.textContent(status), re);
  };
  await tryNumbers('', '20', /whole number/);
  await tryNumbers('100', '-1', /whole number/);
  await tryNumbers('100.5', '20', /whole number/);
  await tryNumbers('100', '100', /less than the daily limit/);
  await tryNumbers('50', '60', /less than the daily limit/);

  await page.check('#emailsEnabled');
  await page.fill('#emailsNews', '  New season starts Friday!  ');
  await page.fill('#emailsLimit', '90');
  await page.fill('#emailsReserve', '0');
  await page.click('#saveEmailsBtn');
  await page.waitForFunction(() => /Saved/.test(document.getElementById('emailsStatus').textContent), null, { timeout: 8000 });
  assert.equal(state.upserts.length, 1);
  const up = state.upserts[0];
  assert.equal(up.key, 'emails');
  assert.deepEqual(up.value, { enabled: true, daily_limit: 90, reserve: 0, news: 'New season starts Friday!', extra: 'kept' });

  // Switching off again sends enabled false.
  await page.uncheck('#emailsEnabled');
  await page.click('#saveEmailsBtn');
  for (let i = 0; i < 40 && state.upserts.length < 2; i++) await page.waitForTimeout(100);
  assert.equal(state.upserts.length, 2);
  assert.equal(state.upserts[1].value.enabled, false);
});

// 2b. No stored row yet: the defaults show and save.
await run('defaults', async (page, state) => {
  assert.equal(await page.isChecked('#emailsEnabled'), false);
  assert.equal(await page.inputValue('#emailsLimit'), '100');
  assert.equal(await page.inputValue('#emailsReserve'), '20');
  assert.equal(await page.inputValue('#emailsNews'), '');
  await page.click('#saveEmailsBtn');
  await page.waitForFunction(() => /Saved/.test(document.getElementById('emailsStatus').textContent), null, { timeout: 8000 });
  assert.deepEqual(state.upserts[0].value, { enabled: false, daily_limit: 100, reserve: 20, news: '' });
}, { settings: null });

// 3. The 80 warning: shown at 81, not at 80.
await run('warning at 81', async (page) => {
  assert.ok((await text(page, '#emailsOverview')).includes(WARNING));
}, { ov: overview({ recap_yes: 81 }) });
await run('no warning at 80', async (page) => {
  assert.ok(!(await text(page, '#emailsOverview')).includes(WARNING));
}, { ov: overview({ recap_yes: 80 }) });

// 3b. The latest run hit the daily limit: a warning with the number.
const LIMIT_WARNING = 'The last run skipped 2 players because of the daily limit. Upgrade Resend or raise the limit.';
await run('daily limit warning', async (page) => {
  assert.ok((await text(page, '#emailsOverview')).includes(LIMIT_WARNING));
  assert.equal(await page.locator('#emailsOverview .email-warn').count(), 1);
});
await run('one player over the limit', async (page) => {
  assert.ok((await text(page, '#emailsOverview')).includes('The last run skipped 1 player because of the daily limit.'));
}, { ov: overview({ runs: [{ ...RUNS[0], notes: { limit: 1 } }] }) });
await run('no limit warning when the latest run fit', async (page) => {
  assert.ok(!(await text(page, '#emailsOverview')).includes('because of the daily limit'));
}, { ov: overview({ runs: [RUNS[1], RUNS[0]] }) });

// 4. Before supabase-emails-1.sql: a plain note, nothing breaks.
await run('not set up', async (page) => {
  const ov = await text(page, '#emailsOverview');
  assert.match(ov, /Run supabase-emails-1\.sql to turn on emails\./);
  assert.equal(await page.locator('#emailRunsTable tbody tr').count(), 0);
  // The rest of admin still works.
  await page.click('.section-tab[data-pane="plansPane"]');
  assert.ok(await page.isVisible('#plansPane'));
}, { ov: withStatus(404, MISSING), failedLoads: 1 });

// 4b. Any other error is shown as it is.
await run('other error', async (page) => {
  const ov = await text(page, '#emailsOverview');
  assert.match(ov, /Couldn't load the overview: Not authorized/);
  assert.ok(!/supabase-emails-1/.test(ov));
}, { ov: withStatus(400, { code: 'P0001', message: 'Not authorized' }), failedLoads: 1 });

// 5. Phone width: no sideways scroll on the tab.
await run('phone', async (page) => {
  const over = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  assert.ok(over <= 0, 'no sideways scroll (' + over + 'px)');
}, { viewport: { width: 390, height: 844 } });

console.log('ok');
