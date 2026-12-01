// The site notes one visit per tab per 30 minutes, with the country worked
// out from the time zone, and never breaks if the function is missing.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/index.html';

async function visits(timezoneId, extraRoutes = {}) {
  const sent = [];
  const routes = { teams: () => [], 'rpc/log_visit': (req) => { sent.push(JSON.parse(req.postData() || '{}')); return null; }, ...extraRoutes };
  const opened = await openPage(BASE, { routes, timezoneId });
  return { ...opened, sent };
}

// London → GB, once; a reload in the same tab sends nothing more.
{
  const { page, errors, browser, sent } = await visits('Europe/London');
  try {
    await page.waitForFunction(() => document.readyState === 'complete');
    await page.waitForTimeout(1500);
    assert.deepEqual(sent, [{ p_country: 'GB' }], 'one visit noted, GB');
    await page.reload();
    await page.waitForTimeout(1500);
    assert.equal(sent.length, 1, 'reload within 30 minutes adds nothing');
    assert.deepEqual(errors, []);
  } finally { await browser.close(); }
}

// New York → US.
{
  const { page, browser, sent } = await visits('America/New_York');
  try {
    await page.waitForTimeout(2000);
    assert.deepEqual(sent, [{ p_country: 'US' }], 'US');
  } finally { await browser.close(); }
}

// Function missing (SQL not run): no page errors.
{
  const { page, errors, browser } = await openPage(BASE, { routes: { teams: () => [], 'rpc/log_visit': () => withStatus(404, { message: 'Could not find the function' }) }, timezoneId: 'Europe/London' });
  try {
    await page.waitForTimeout(2000);
    assert.deepEqual(errors.filter(e => !/Failed to load resource/.test(e)), []);
  } finally { await browser.close(); }
}

// Signing in within 30 minutes links the tab's visit instead of counting
// again; signing out counts nothing; another account counts.
{
  const calls = [];
  const routes = { teams: () => [],
    'rpc/log_visit': (req) => { calls.push(['log', JSON.parse(req.postData() || '{}')]); return 42; },
    'rpc/link_visit': (req) => { calls.push(['link', JSON.parse(req.postData() || '{}')]); return null; } };
  const { page, errors, browser } = await openPage(BASE, { routes, timezoneId: 'Europe/London' });
  try {
    await page.waitForFunction(() => document.readyState === 'complete');
    await page.waitForTimeout(1500);
    assert.deepEqual(calls, [['log', { p_country: 'GB' }]], 'signed-out visit');
    await page.evaluate(() => noteVisit('u-1'));          // signs in
    await page.waitForTimeout(500);
    assert.deepEqual(calls.slice(1), [['link', { p_id: 42 }]], 'sign-in links the visit');
    await page.evaluate(() => noteVisit(null));           // signs out
    await page.waitForTimeout(500);
    assert.equal(calls.length, 2, 'sign-out counts nothing');
    await page.evaluate(() => noteVisit('u-2'));          // someone else signs in
    await page.waitForTimeout(500);
    assert.deepEqual(calls[2], ['log', { p_country: 'GB' }], 'another account counts');
    assert.deepEqual(errors, []);
  } finally { await browser.close(); }
}
console.log('ok');
