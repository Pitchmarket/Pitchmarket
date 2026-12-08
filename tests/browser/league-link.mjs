// League invite links (#join=CODE): the signed-out invite box, joining after
// sign-in, bad codes, Create for free players and the Share / Copy link
// buttons on the league page.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const BASE = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const plan = (tier) => () => ({ tier, source: tier === 'free' ? 'free' : 'stripe', has_subscription: tier !== 'free' });
const PREVIEW = { name: 'Sunday <i>League</i>', type: 'classic', members: 3, full: false };
const LIST = [
  { league_id: 1, name: 'Sunday <i>League</i>', type: 'classic', is_owner: true, member_count: 3, colour: null, emblem: null },
  { league_id: 2, name: 'Office', type: 'classic', is_owner: false, member_count: 12, colour: null, emblem: null },
];
const detail = (over = {}) => ({ id: 1, name: 'Sunday <i>League</i>', type: 'classic', is_owner: true, invite_code: 'ABC234',
  colour: null, emblem: null, season_started: true,
  members: [{ member_id: 11, display_name: 'Fan', tier: 'free', is_owner: true, is_me: true, joined_at: '2026-11-01T10:00:00Z' }], ...over });
const pending = (code, ageDays = 0) => ({ 'pm-join': JSON.stringify({ code, at: Date.now() - ageDays * 86400000 }) });
const SERVER_ERR = /status of (400|404|500)/;

function routes(log, over = {}) {
  const rec = (name, reply) => async (req) => {
    log.push({ name, body: req.postDataJSON() });
    return typeof reply === 'function' ? reply(req.postDataJSON()) : reply;
  };
  const base = {
    'rpc/my_plan': plan('free'),
    'rpc/my_leagues': LIST,
    'rpc/league_detail': detail(),
    'rpc/league_classic_table': [],
    'rpc/league_player_of_week': [],
    'rpc/league_chat_list': [],
    'rpc/league_invite_preview': PREVIEW,
    'rpc/join_league': 1,
    ...over,
  };
  const out = { profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }), watchlist: () => [] };
  for (const [k, v] of Object.entries(base)) out[k] = rec(k.replace('rpc/', ''), v);
  return out;
}

async function run(name, url, opts, fn, { allow = null } = {}) {
  const { page, errors, browser } = await openPage(url, opts);
  try {
    await page.waitForSelector('#lbTabLeagues', { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors.filter((e) => !(allow && allow.test(e))), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const count = (log, n) => log.filter((c) => c.name === n).length;
const stored = (page) => page.evaluate(() => localStorage.getItem('pm-join'));
async function until(fn, what, ms = 8000) {
  for (const end = Date.now() + ms; Date.now() < end; await new Promise((r) => setTimeout(r, 25))) if (fn()) return;
  throw new Error('timed out waiting for ' + what);
}
const settle = (ms = 400) => new Promise((r) => setTimeout(r, ms));

// 1. Signed out: the invite box with the league's name (escaped), the code
// saved, the address cleared, and no welcome box on top.
{
  const log = [];
  await run('signed out link', BASE + '#join=ABC234', { routes: routes(log), storage: { 'pm-help': 'on' } }, async (page) => {
    await page.waitForSelector('#joinOverlay.open', { timeout: 8000 });
    await page.waitForFunction(() => /Sunday/.test(document.getElementById('joinText').textContent), null, { timeout: 8000 });
    assert.equal(await page.textContent('#joinText'), "You've been invited to Sunday <i>League</i> (3 players)");
    assert.equal(await page.locator('#joinText i').count(), 0, 'name escaped');
    assert.ok(!(await page.isVisible('#joinFull')), 'not full');
    assert.ok(!(await page.locator('#helpOverlay.open').count()), 'no welcome box on a link visit');
    assert.equal(await page.evaluate(() => location.hash), '', 'hash cleared');
    assert.equal(JSON.parse(await stored(page)).code, 'ABC234');
    assert.deepEqual(log.find((c) => c.name === 'league_invite_preview').body, { p_code: 'ABC234' });
    assert.equal(count(log, 'join_league'), 0, 'no join while signed out');
    // Sign up opens the auth box in sign-up mode; the code is kept.
    await page.click('#joinSignUp');
    assert.ok(!(await page.locator('#joinOverlay.open').count()), 'invite box closed');
    assert.ok(await page.locator('#authOverlay.open').count(), 'auth box open');
    assert.equal(await page.textContent('#authTitle'), 'Create account');
    assert.equal(JSON.parse(await stored(page)).code, 'ABC234', 'code kept');
    // The mode link keeps working after each switch.
    await page.click('#authToggle');
    assert.equal(await page.textContent('#authTitle'), 'Sign in');
    assert.ok(await page.isVisible('#authForgotRow'));
    await page.click('#authToggle');
    assert.equal(await page.textContent('#authTitle'), 'Create account');
    assert.ok(await page.isVisible('#authWeeklyRow'));
    await page.click('#authToggle');
    assert.equal(await page.textContent('#authSubmit'), 'Sign in');
  });
}

// 2. Signed out, full league; Sign in opens sign-in mode; closing keeps the code.
{
  const log = [];
  await run('full league', BASE + '#join=ABC234', { routes: routes(log, { 'rpc/league_invite_preview': { ...PREVIEW, members: 20, full: true } }) }, async (page) => {
    await page.waitForFunction(() => /20 players/.test(document.getElementById('joinText').textContent), null, { timeout: 8000 });
    assert.ok(await page.isVisible('#joinFull'));
    assert.match(await page.textContent('#joinFull'), /This league is full/);
    await page.click('#joinClose');
    assert.ok(!(await page.locator('#joinOverlay.open').count()));
    assert.equal(JSON.parse(await stored(page)).code, 'ABC234', 'code kept after closing');
    // A second link while on the page (hashchange) opens it again.
    await page.evaluate(() => { location.hash = '#join=XYZ987'; });
    await page.waitForSelector('#joinOverlay.open', { timeout: 8000 });
    assert.equal(JSON.parse(await stored(page)).code, 'XYZ987');
    await page.click('#joinSignIn');
    assert.ok(await page.locator('#authOverlay.open').count());
    assert.equal(await page.textContent('#authTitle'), 'Sign in');
  });
}

// 3. Signed out, preview missing (SQL not run yet): "to a league", no error shown.
{
  const log = [];
  await run('no preview', BASE + '#join=ABC234', { routes: routes(log, { 'rpc/league_invite_preview': () => withStatus(404, { message: 'Could not find the function' }) }) }, async (page) => {
    await page.waitForSelector('#joinOverlay.open', { timeout: 8000 });
    assert.equal(await page.textContent('#joinText'), "You've been invited to a league");
    assert.ok(!(await page.isVisible('#joinFull')));
  }, { allow: SERVER_ERR });
}

// 4. Signed in with a pending code: joins once, lands on the league.
{
  const log = [];
  await run('pending with session', BASE, { session: USER, storage: { ...pending('ABC234'), 'pm-help': 'on' }, routes: routes(log) }, async (page) => {
    await page.waitForFunction(() => /You've joined Sunday <i>League<\/i>/.test(document.getElementById('lgView')?.textContent || ''), null, { timeout: 8000 });
    assert.ok(await page.isVisible('#lgPanel'), 'leagues tab open');
    assert.ok(await page.isVisible('#lgView'), 'on the league');
    await settle();
    assert.equal(count(log, 'join_league'), 1, 'joined once');
    assert.deepEqual(log.find((c) => c.name === 'join_league').body, { p_code: 'ABC234' });
    assert.equal(await stored(page), null, 'code cleared');
    assert.ok(!(await page.locator('#joinOverlay.open').count()), 'no invite box');
    assert.ok(!(await page.locator('#helpOverlay.open').count()), 'no welcome box with a pending code');
  });
}

// 5. Signed in, link opened: joins straight away.
{
  const log = [];
  await run('link with session', BASE + '#join=ABC234', { session: USER, storage: { 'pm-help': 'on' }, routes: routes(log) }, async (page) => {
    await page.waitForFunction(() => /You've joined/.test(document.getElementById('lgView')?.textContent || ''), null, { timeout: 8000 });
    await settle();
    assert.equal(count(log, 'join_league'), 1);
    assert.ok(!(await page.locator('#helpOverlay.open').count()), 'no welcome box');
    assert.equal(await page.evaluate(() => location.hash), '');
  });
}

// 5b. A second link while the first join is in flight is joined after it.
{
  const log = [];
  const slow = async (b) => { await new Promise((r) => setTimeout(r, 600)); return b.p_code === 'ABC234' ? 1 : 2; };
  await run('link during join', BASE + '#join=ABC234', { session: USER, routes: routes(log, { 'rpc/join_league': slow }) }, async (page) => {
    await until(() => count(log, 'join_league') === 1, 'first join');
    await page.evaluate(() => { location.hash = '#join=XYZ987'; });
    await until(() => count(log, 'join_league') === 2, 'second join');
    assert.deepEqual(log.filter((c) => c.name === 'join_league').map((c) => c.body.p_code), ['ABC234', 'XYZ987']);
    await settle(900);
    assert.equal(count(log, 'join_league'), 2, 'no more joins');
    assert.equal(await stored(page), null);
  });
}

// 6. Already a member: opens that league (found by name), no "joined" message.
{
  const log = [];
  await run('already member', BASE, { session: USER, storage: pending('ABC234'), routes: routes(log, { 'rpc/join_league': () => withStatus(400, { message: "You're already in this league.", code: 'P0001' }) }) }, async (page) => {
    await page.waitForFunction(() => document.getElementById('lgViewName')?.textContent === 'Sunday <i>League</i>', null, { timeout: 8000 });
    assert.ok(!/You've joined/.test(await page.textContent('#lgView')));
    assert.equal(await stored(page), null);
    assert.equal(count(log, 'join_league'), 1);
  }, { allow: SERVER_ERR });
}

// 7. Any other error: the server's message on the leagues tab, code cleared, no loop.
{
  const log = [];
  await run('full on join', BASE, { session: USER, storage: pending('ABC234'), routes: routes(log, { 'rpc/join_league': () => withStatus(400, { message: 'This league is full (20 players).', code: 'P0001' }) }) }, async (page) => {
    await page.waitForFunction(() => /This league is full \(20 players\)\./.test(document.getElementById('lgJoinMsg')?.textContent || ''), null, { timeout: 8000 });
    assert.ok(await page.isVisible('#lgPanel'));
    assert.equal(await stored(page), null);
    await settle();
    assert.equal(count(log, 'join_league'), 1, 'tried once');
  }, { allow: SERVER_ERR });
}

// 8. Bad codes: HTML, too long, or an expired saved code are ignored.
for (const [label, url, storage] of [
  ['html code', BASE + '#join=' + encodeURIComponent('<b>x</b>'), {}],
  ['quote code', BASE + '#join=AB"C234', {}],
  ['long code', BASE + '#join=ABCDEFGHJKLMN', {}],
  ['expired code', BASE, pending('ABC234', 8)],
]) {
  for (const session of [null, USER]) {
    const log = [];
    await run(label + (session ? ' (signed in)' : ''), url, { session, storage, routes: routes(log) }, async (page) => {
      await settle(800);
      assert.ok(!(await page.locator('#joinOverlay.open').count()), 'no invite box');
      assert.equal(count(log, 'join_league'), 0, 'no join');
      assert.equal(count(log, 'league_invite_preview'), 0, 'no preview');
      assert.equal(await stored(page), null, 'nothing kept');
    });
  }
}

// 9. A free player can create: the button is enabled, with no Pro note.
{
  const log = [];
  await run('free create', BASE, { session: USER, routes: routes(log) }, async (page) => {
    await page.waitForFunction(() => document.getElementById('wlPlanTag').textContent === 'FREE', null, { timeout: 8000 });
    await page.click('#lbTabLeagues');
    await page.waitForFunction(() => document.getElementById('lgCreateBtn') && !document.getElementById('lgCreateBtn').disabled, null, { timeout: 8000 });
    assert.ok(!(await page.isVisible('#lgCreateLock')), 'no lock note');
    assert.ok(!/Pro or Ultimate/.test(await page.textContent('#lgCreate')));
  });
}

// 10. Share without navigator.share copies the full link; Copy link too; with
// navigator.share, the share menu gets the title, text and link, and a
// cancelled share says nothing.
async function ownerPage(page) {
  await page.click('#lbTabLeagues');
  await page.waitForSelector('.lg-item[data-league="1"]', { timeout: 8000 });
  await page.click('.lg-item[data-league="1"]');
  await page.waitForSelector('#lgShare', { timeout: 8000 });
}
const LINK = BASE + '#join=ABC234';
{
  const log = [];
  const setup = (page) => page.addInitScript(() => {
    window.__copied = [];
    try { delete Navigator.prototype.share; } catch (e) {}
    Object.defineProperty(navigator, 'clipboard', { value: { writeText: async (t) => { window.__copied.push(t); } }, configurable: true });
  });
  await run('share copies', BASE, { session: USER, routes: routes(log), setup }, async (page) => {
    await ownerPage(page);
    assert.equal(await page.textContent('#lgCopy'), 'Copy link');
    assert.match(await page.textContent('#lgView'), /Send the link to your mates\. They'll join as soon as they sign in\. A new code stops the old link working\./);
    assert.equal(await page.evaluate(() => typeof navigator.share), 'undefined');
    await page.click('#lgShare');
    await page.waitForFunction(() => window.__copied.length === 1, null, { timeout: 8000 });
    assert.deepEqual(await page.evaluate(() => window.__copied), [LINK]);
    await page.click('#lgCopy');
    await page.waitForFunction(() => window.__copied.length === 2, null, { timeout: 8000 });
    assert.equal(await page.evaluate(() => window.__copied[1]), LINK);
    assert.match(await page.textContent('#lgCodeMsg'), /Link copied/);
  });
}
{
  const log = [];
  const setup = (page) => page.addInitScript(() => {
    window.__shared = [];
    window.__cancel = false;
    navigator.share = async (d) => { window.__shared.push(d); if (window.__cancel) { const e = new Error('cancelled'); e.name = 'AbortError'; throw e; } };
  });
  await run('share menu', BASE, { session: USER, routes: routes(log), setup }, async (page) => {
    await ownerPage(page);
    await page.click('#lgShare');
    await page.waitForFunction(() => window.__shared.length === 1, null, { timeout: 8000 });
    const d = await page.evaluate(() => window.__shared[0]);
    assert.equal(d.url, LINK);
    assert.equal(d.text, 'Join my league Sunday <i>League</i> on PitchMarket: ' + LINK);
    assert.ok(d.title);
    await page.evaluate(() => { window.__cancel = true; });
    await page.click('#lgShare');
    await page.waitForFunction(() => window.__shared.length === 2, null, { timeout: 8000 });
    await settle(200);
    assert.equal((await page.textContent('#lgCodeMsg')).trim(), '', 'a cancelled share says nothing');
  });
}

console.log('ok');
