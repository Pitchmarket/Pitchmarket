// League chat on the league page: messages (escaped, UK times), sending,
// refused sends, polling every 15 s with p_after, stopping (Back, hidden tab,
// "Not in this league."), the chat hidden before its SQL runs, the unread dot
// in My leagues, and phones.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const profile = () => ({ coin_balance: 2000, display_name: 'Fan' });
const plan = () => ({ tier: 'pro', source: 'stripe', has_subscription: true });

// unread: true shows a dot, false or missing (before the chat SQL) none.
const LIST = [
  { league_id: 1, name: 'Sunday League', type: 'classic', is_owner: true, member_count: 3, colour: null, emblem: null, unread: true },
  { league_id: 2, name: 'Office', type: 'classic', is_owner: false, member_count: 12, colour: null, emblem: null },
  { league_id: 3, name: 'Pub', type: 'classic', is_owner: false, member_count: 4, colour: null, emblem: null, unread: false },
];
const MEMBERS = [
  { member_id: 11, display_name: 'Fan', tier: 'pro', is_owner: true, is_me: true, joined_at: '2026-11-01T10:00:00Z' },
  { member_id: 12, display_name: '<b>Bold</b>', tier: 'pro', is_owner: false, joined_at: '2026-11-02T10:00:00Z' },
];
const detail = (id = 1, over = {}) => ({ id, name: LIST[id - 1].name, type: 'classic', is_owner: id === 1, invite_code: id === 1 ? 'ABC234' : null,
  colour: null, emblem: null, season_started: true, members: MEMBERS, ...over });
const TABLE = [{ rank: 1, member_id: 11, display_name: 'Fan', tier: 'pro', pct: 1 }];

// The page's clock: Monday 30 Nov 2026, 12:00 UK (GMT). The browser is in
// Los Angeles, so times must be turned into UK time to match.
const NOW = '2026-11-30T12:00:00Z';
const msg = (id, over) => ({ id, kind: 'user', name: 'Sam', is_me: false, can_delete: false, deleted: false, body: 'Hi', created_at: '2026-11-30T09:05:00Z', ...over });
const MSGS = [
  msg(5, { kind: 'system', name: null, can_delete: true, body: 'Week ending 29 Nov: Sam topped the league with +3.2%.', created_at: '2026-11-30T03:00:00Z' }),
  msg(6, { name: '<b>Bold</b>', can_delete: true, body: '<img src=x onerror=alert(1)> &amp; co', created_at: '2026-11-28T18:30:00Z' }),
  msg(7, { name: 'Sam', deleted: true, body: null, created_at: '2026-11-29T23:30:00Z' }),
  msg(8, { name: 'Fan', is_me: true, can_delete: true, body: 'Morning all', created_at: '2026-11-30T09:05:00Z' }),
];
const chatReply = (messages) => ({ messages, can_post: true });
const refused = (message) => withStatus(400, { code: 'P0001', message, details: null, hint: null });
const MISSING = withStatus(404, { code: 'PGRST202', message: 'Could not find the function public.league_chat(p_league) in the schema cache', details: null, hint: null });

function routes(log, over = {}) {
  const rec = (name, reply) => async (req) => { log.push({ name, body: req.postDataJSON() }); return typeof reply === 'function' ? reply(req.postDataJSON()) : reply; };
  return {
    profiles: profile, watchlist: () => [], 'rpc/my_plan': plan,
    'rpc/my_leagues': rec('my_leagues', LIST),
    'rpc/league_detail': rec('league_detail', (b) => detail(b.p_league)),
    'rpc/league_classic_table': rec('league_classic_table', TABLE),
    'rpc/league_player_of_week': rec('league_player_of_week', []),
    'rpc/league_chat': rec('league_chat', chatReply(MSGS)),
    'rpc/league_chat_send': rec('league_chat_send', 9),
    'rpc/league_chat_delete': rec('league_chat_delete', null),
    'rpc/set_league_branding': rec('set_league_branding', null),
    ...Object.fromEntries(Object.entries(over).map(([k, v]) => [k, rec(k.replace('rpc/', ''), v)])),
  };
}

// The page's timers run on Playwright's clock, so a 15 s poll can be
// skipped to with page.clock.runFor. allow: page errors expected (a refused
// RPC logs its HTTP status).
async function run(name, opts, fn, allow = null) {
  const { page, errors, browser } = await openPage(URL_, {
    session: USER, timezoneId: 'America/Los_Angeles',
    setup: (p) => p.clock.install({ time: new Date(NOW) }), ...opts,
  });
  try {
    await page.waitForSelector('#lbTabLeagues', { timeout: 8000 });
    await fn(page);
    assert.deepEqual(errors.filter((e) => !(allow && allow.test(e))), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const texts = (page, sel) => page.$$eval(sel, (els) => els.map((e) => e.textContent.replace(/\s+/g, ' ').trim()));
const calls = (log, n) => log.filter((c) => c.name === n);
async function until(fn, what, ms = 8000) {
  for (const end = Date.now() + ms; Date.now() < end; await new Promise((r) => setTimeout(r, 25))) if (fn()) return;
  throw new Error('timed out waiting for ' + what);
}
const settle = () => new Promise((r) => setTimeout(r, 300));
async function openLeague(page, id = 1) {
  await page.click('#lbTabLeagues');
  await page.waitForSelector('.lg-item[data-league="' + id + '"]', { timeout: 8000 });
  await page.click('.lg-item[data-league="' + id + '"]');
  await page.waitForSelector('#lgTable tbody tr', { timeout: 8000 });
}
const setVisible = (page, visible) => page.evaluate((v) => {
  Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => v ? 'visible' : 'hidden' });
  Object.defineProperty(document, 'hidden', { configurable: true, get: () => !v });
  document.dispatchEvent(new Event('visibilitychange'));
}, visible);

// 1. Messages, the unread dot, sending, a refused send, polling, deleting,
// a draft kept through a re-render, and stopping.
{
  const log = [];
  let sends = 0;
  let after = [];       // what a p_after poll returns next
  await run('chat', { routes: routes(log, {
    'rpc/league_chat': (b) => chatReply(b.p_after == null ? MSGS : after.filter((m) => m.id > b.p_after)),
    'rpc/league_chat_send': async () => { sends++; await new Promise((r) => setTimeout(r, 200)); return sends === 2 ? refused('Slow down a little.') : 8 + sends; },
  }) }, async (page) => {
    await page.click('#lbTabLeagues');
    await page.waitForSelector('.lg-item[data-league="3"]', { timeout: 8000 });
    // Unread dot: only where unread is true.
    assert.equal(await page.locator('.lg-item[data-league="1"] .lg-dot').count(), 1, 'dot for unread:true');
    assert.equal(await page.locator('.lg-item[data-league="2"] .lg-dot').count(), 0, 'no dot when unread is missing');
    assert.equal(await page.locator('.lg-item[data-league="3"] .lg-dot').count(), 0, 'no dot for unread:false');
    await page.click('.lg-item[data-league="1"]');
    await page.waitForSelector('#lgChatList .lg-chat-row', { timeout: 8000 });
    assert.deepEqual(calls(log, 'league_chat')[0].body, { p_league: 1 }, 'first load: the latest messages');
    // Rows: system note, escaped name and body, deleted, own message. UK times.
    const rows = await page.$$eval('#lgChatList .lg-chat-row', (els) => els.map((li) =>
      [...li.childNodes].flatMap((n) => n.nodeType === 3 ? [n] : n.matches('.lg-chat-meta') ? [...n.childNodes] : [n]).map((n) => n.textContent.trim()).join(' ')));
    assert.deepEqual(rows, [
      'Week ending 29 Nov: Sam topped the league with +3.2%. 03:00 Delete',
      '<b>Bold</b> Sat 18:30 Delete <img src=x onerror=alert(1)> &amp; co',
      'Sam Sun 23:30 Message deleted',
      'Fan 09:05 Delete Morning all',
    ]);
    assert.equal(await page.locator('#lgChat img').count(), 0, 'no img element in the chat');
    assert.equal(await page.locator('#lgChat b').count(), 0, 'names escaped');
    assert.equal(await page.locator('.lg-chat-row.sys').count(), 1, 'system note');
    assert.equal(await page.locator('.lg-chat-row.me').count(), 1, 'own message marked');
    assert.equal(await page.locator('.lg-chat-row[data-id="8"].me').count(), 1);
    const sysAlign = await page.$eval('.lg-chat-row.sys', (el) => getComputedStyle(el).textAlign);
    assert.equal(sysAlign, 'center', 'system note centred');
    assert.equal(await page.locator('.lg-chat-del').count(), 3, 'Delete only where can_delete');
    assert.equal(await page.locator('.lg-chat-row.sys .lg-chat-del').count(), 1, 'Delete on an automatic post (owner)');
    assert.equal(await page.locator('.lg-chat-row[data-id="7"] .lg-chat-del').count(), 0, 'no Delete on a deleted message');
    assert.equal(await page.textContent('#lgChatCount'), '0 / 280');

    // A typed draft, the focus and the loaded messages survive a re-render.
    await page.fill('#lgChatInput', 'Half typ');
    await page.focus('#lgChatInput');
    assert.equal(await page.textContent('#lgChatCount'), '8 / 280', 'live counter');
    await page.evaluate(() => lgRenderView());
    assert.equal(await page.inputValue('#lgChatInput'), 'Half typ', 'draft kept');
    assert.equal(await page.evaluate(() => document.activeElement.id), 'lgChatInput', 'focus kept');
    assert.equal(await page.locator('#lgChatList .lg-chat-row').count(), 4, 'messages kept');
    assert.equal(await page.textContent('#lgChatCount'), '8 / 280', 'counter kept');
    // So does the re-fetch after an owner action.
    const views = calls(log, 'league_detail').length;
    await page.evaluate(() => lgLoadView());
    await until(() => calls(log, 'league_detail').length > views, 'view re-fetched');
    await settle();
    assert.equal(await page.inputValue('#lgChatInput'), 'Half typ', 'draft kept after a re-fetch');
    assert.equal(calls(log, 'league_chat').length, 1, 'the chat is not reloaded by a view re-fetch');

    // Send (Enter): trimmed text; Send disabled meanwhile, so a second
    // Enter sends nothing; the box is cleared and new messages fetched.
    after = [msg(9, { name: 'Fan', is_me: true, can_delete: true, body: 'hi there', created_at: '2026-11-30T12:00:00Z' })];
    const polls = calls(log, 'league_chat').length;
    await page.fill('#lgChatInput', '  hi there  ');
    await page.press('#lgChatInput', 'Enter');
    assert.ok(await page.isDisabled('#lgChatSend'), 'Send disabled while sending');
    await page.press('#lgChatInput', 'Enter');
    await until(() => calls(log, 'league_chat').length > polls, 'fetch after sending');
    assert.deepEqual(calls(log, 'league_chat_send').map((c) => c.body), [{ p_league: 1, p_body: 'hi there' }], 'one send, trimmed');
    assert.deepEqual(calls(log, 'league_chat').at(-1).body, { p_league: 1, p_after: 8 }, 'asks only for newer messages');
    await page.waitForSelector('.lg-chat-row[data-id="9"]', { timeout: 8000 });
    assert.equal(await page.inputValue('#lgChatInput'), '', 'box cleared');
    assert.ok(!(await page.isDisabled('#lgChatSend')), 'Send enabled again');

    // Refused: the server's message under the box; the text is kept.
    await page.fill('#lgChatInput', 'again');
    await page.click('#lgChatSend');
    await page.waitForFunction(() => document.getElementById('lgChatMsg')?.textContent === 'Slow down a little.', null, { timeout: 8000 });
    assert.equal(await page.inputValue('#lgChatInput'), 'again', 'text kept');

    // Poll after 15 s with p_after = the newest id held; appended once.
    after.push(msg(10, { body: 'new one', created_at: '2026-11-30T12:00:10Z' }));
    const before = calls(log, 'league_chat').length;
    await page.clock.runFor(15000);
    await until(() => calls(log, 'league_chat').length === before + 1, 'poll');
    assert.deepEqual(calls(log, 'league_chat').at(-1).body, { p_league: 1, p_after: 9 });
    await page.waitForSelector('.lg-chat-row[data-id="10"]', { timeout: 8000 });
    assert.equal(await page.locator('#lgChatList .lg-chat-row').count(), 6, 'no duplicates');
    const atBottom = await page.$eval('#lgChatList', (el) => el.scrollHeight - el.scrollTop - el.clientHeight < 2);
    assert.ok(atBottom, 'kept at the bottom');

    // Delete is held to confirm (0.6 s, on the page's clock): the label says
    // so while pressed; letting go early does nothing; a full hold deletes,
    // then reloads the chat.
    const del = '.lg-chat-row[data-id="6"] .lg-chat-del';
    const pressDel = async (ms) => {
      await page.locator(del).scrollIntoViewIfNeeded();
      const b = await page.locator(del).boundingBox();
      await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2);
      await page.mouse.down();
      await page.clock.runFor(ms);
      const label = (await page.textContent(del)).trim();
      await page.mouse.up();
      return label;
    };
    assert.equal(await pressDel(300), 'Hold to delete');
    await page.clock.runFor(500);
    assert.equal(calls(log, 'league_chat_delete').length, 0);
    assert.equal((await page.textContent(del)).trim(), 'Delete');
    const full = calls(log, 'league_chat').length;
    await pressDel(700);
    await until(() => calls(log, 'league_chat').length > full, 'reload after delete');
    assert.deepEqual(calls(log, 'league_chat_delete')[0].body, { p_message: 6 });
    assert.deepEqual(calls(log, 'league_chat').at(-1).body, { p_league: 1 }, 'full reload');

    // Hidden tab: no polls. Visible again: fetch at once, then every 15 s.
    await settle();
    let n = calls(log, 'league_chat').length;
    await setVisible(page, false);
    await page.clock.runFor(60000);
    await settle();
    assert.equal(calls(log, 'league_chat').length, n, 'no polls while hidden');
    await setVisible(page, true);
    await until(() => calls(log, 'league_chat').length === n + 1, 'fetch on becoming visible');
    await setVisible(page, true);   // a second visible event must not add a timer
    await until(() => calls(log, 'league_chat').length === n + 2, 'second fetch');
    await settle();
    n = calls(log, 'league_chat').length;
    await page.clock.runFor(15000);
    await settle();
    assert.equal(calls(log, 'league_chat').length, n + 1, 'one timer: one poll per 15 s');

    // Overall tab: no polls; back to My leagues: fetch again.
    await page.click('#lbTabOverall');
    n = calls(log, 'league_chat').length;
    await page.clock.runFor(30000);
    await settle();
    assert.equal(calls(log, 'league_chat').length, n, 'no polls on the Overall tab');
    await page.click('#lbTabLeagues');
    await until(() => calls(log, 'league_chat').length === n + 1, 'fetch on returning');

    // Back to the list: polling stops; another league polls only for itself.
    await page.click('#lgBack');
    await settle();
    n = calls(log, 'league_chat').length;
    await page.clock.runFor(45000);
    await settle();
    assert.equal(calls(log, 'league_chat').length, n, 'no polls after closing');
    await page.click('.lg-item[data-league="2"]');
    await page.waitForSelector('#lgChatList .lg-chat-row', { timeout: 8000 });
    await page.clock.runFor(15000);
    await settle();
    assert.ok(calls(log, 'league_chat').slice(n).every((c) => c.body.p_league === 2), 'only league 2 asked for');
    assert.equal(calls(log, 'league_chat').length, n + 2, 'one load and one poll');
  }, /status of 400/);
}

// 1b. At most 200 messages are kept: polling drops the oldest.
{
  const log = [];
  const many = (from, to) => Array.from({ length: to - from + 1 }, (_, i) => msg(from + i, { body: 'm' + (from + i) }));
  await run('200 kept', { routes: routes(log, {
    'rpc/league_chat': (b) => chatReply(b.p_after == null ? many(1, 50) : b.p_after === 50 ? many(51, 250) : many(251, 260)),
  }) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('.lg-chat-row[data-id="50"]', { timeout: 8000 });
    const ids = () => page.$$eval('#lgChatList .lg-chat-row', (els) => els.map((e) => Number(e.dataset.id)));
    await page.clock.runFor(15000);
    await page.waitForSelector('.lg-chat-row[data-id="250"]', { timeout: 8000 });
    let got = await ids();
    assert.equal(got.length, 200, 'trimmed to 200');
    assert.deepEqual([got[0], got.at(-1)], [51, 250]);
    await page.clock.runFor(15000);
    await page.waitForSelector('.lg-chat-row[data-id="260"]', { timeout: 8000 });
    got = await ids();
    assert.equal(got.length, 200, 'still 200');
    assert.deepEqual([got[0], got.at(-1)], [61, 260]);
    assert.equal(await page.evaluate(() => lgChat.msgs.length), 200, '200 held');
    assert.deepEqual(calls(log, 'league_chat').at(-1).body, { p_league: 1, p_after: 250 });
    await page.evaluate(() => lgRenderView());
    assert.equal((await ids()).length, 200, 'a re-render draws the same 200');
  });
}

// 2. Kicked while the page is open: the next poll says "Not in this
// league."; the chat shows that and polling stops for good.
{
  const log = [];
  let kicked = false;
  await run('kicked', { routes: routes(log, {
    'rpc/league_chat': () => kicked ? refused('Not in this league.') : chatReply(MSGS),
  }) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('#lgChatList .lg-chat-row', { timeout: 8000 });
    await page.fill('#lgChatInput', 'typed');
    kicked = true;
    await page.clock.runFor(15000);
    await page.waitForFunction(() => document.querySelector('#lgChat .lg-note')?.textContent === 'Not in this league.', null, { timeout: 8000 });
    assert.equal(await page.locator('#lgChatInput').count(), 0, 'no box');
    assert.equal(await page.locator('#lgChatList').count(), 0, 'messages gone');
    const n = calls(log, 'league_chat').length;
    await page.clock.runFor(120000);
    await setVisible(page, false);
    await setVisible(page, true);
    await page.evaluate(() => lgRenderView());
    await settle();
    assert.equal(calls(log, 'league_chat').length, n, 'no more calls');
    assert.match(await page.textContent('#lgChat'), /Not in this league\./, 'kept through a re-render');
  }, /status of 400/);
}
// A send refused with "Not in this league." does the same.
{
  const log = [];
  await run('kicked (send)', { routes: routes(log, { 'rpc/league_chat_send': refused('Not in this league.') }) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('#lgChatInput', { timeout: 8000 });
    await page.fill('#lgChatInput', 'hello');
    await page.click('#lgChatSend');
    await page.waitForFunction(() => /Not in this league\./.test(document.getElementById('lgChat')?.textContent || ''), null, { timeout: 8000 });
    const n = calls(log, 'league_chat').length;
    await page.clock.runFor(60000);
    await settle();
    assert.equal(calls(log, 'league_chat').length, n, 'no more calls');
  }, /status of 400/);
}

// 3. Before the chat SQL runs: no chat section, no more calls, the rest of
// the league page as before.
{
  const log = [];
  await run('missing function', { routes: routes(log, { 'rpc/league_chat': MISSING }) }, async (page) => {
    await openLeague(page, 1);
    await until(() => calls(log, 'league_chat').length === 1, 'chat asked for once');
    await settle();
    assert.equal(await page.locator('#lgChat').count(), 0, 'chat hidden');
    await page.clock.runFor(60000);
    await page.evaluate(() => lgRenderView());
    await settle();
    assert.equal(await page.locator('#lgChat').count(), 0, 'still hidden after a re-render');
    assert.equal(calls(log, 'league_chat').length, 1, 'no polling');
    assert.ok(await page.isVisible('#lgTable'), 'table shown');
  }, /status of 404/);
}

// 3b. Deletes by other people: polls ask only for newer ids, so every 4th
// poll (about a minute) and coming back to the tab fetch the latest 50 again.
{
  const log = [];
  let gone = false;
  await run('full fetch', { routes: routes(log, {
    'rpc/league_chat': (b) => chatReply(MSGS.map((m) => (gone && m.id === 6 ? { ...m, deleted: true, body: '' } : m))),
  }) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('.lg-chat-row[data-id="6"]', { timeout: 8000 });
    await settle();
    gone = true;
    await page.fill('#lgChatInput', 'my draft');
    for (let i = 1; i <= 3; i++) {
      const n = calls(log, 'league_chat').length;
      await page.clock.runFor(15000);
      await until(() => calls(log, 'league_chat').length === n + 1, 'poll ' + i);
      assert.ok(calls(log, 'league_chat').at(-1).body.p_after != null, 'poll ' + i + ' asks for newer ids only');
    }
    assert.ok(!(await page.textContent('.lg-chat-row[data-id="6"]')).includes('Message deleted'), 'not seen yet');
    const n = calls(log, 'league_chat').length;
    await page.clock.runFor(15000);
    await until(() => calls(log, 'league_chat').length === n + 1, 'poll 4');
    assert.deepEqual(calls(log, 'league_chat').at(-1).body, { p_league: 1 }, 'the 4th poll is a full fetch');
    await page.waitForFunction(() => /Message deleted/.test(document.querySelector('.lg-chat-row[data-id="6"]')?.textContent || ''), null, { timeout: 8000 });
    assert.equal(await page.inputValue('#lgChatInput'), 'my draft', 'draft kept');
    // The count starts again: the next poll is a p_after one.
    const m = calls(log, 'league_chat').length;
    await page.clock.runFor(15000);
    await until(() => calls(log, 'league_chat').length === m + 1, 'poll 5');
    assert.ok(calls(log, 'league_chat').at(-1).body.p_after != null, 'back to newer ids only');
    // Coming back to the tab: a full fetch.
    await setVisible(page, false);
    await setVisible(page, true);
    await until(() => calls(log, 'league_chat').length === m + 2, 'fetch on becoming visible');
    assert.deepEqual(calls(log, 'league_chat').at(-1).body, { p_league: 1 }, 'full fetch on becoming visible');
  });
}

// 3c. The league view fails to load ("Try again"): no chat card, so no
// polling; Try again loads it and polling starts.
{
  const log = [];
  let fail = true;
  await run('view failed', { routes: routes(log, {
    'rpc/league_detail': (b) => (fail ? refused('Nope.') : detail(b.p_league)),
  }) }, async (page) => {
    await page.click('#lbTabLeagues');
    await page.waitForSelector('.lg-item[data-league="1"]', { timeout: 8000 });
    await page.click('.lg-item[data-league="1"]');
    await page.waitForSelector('#lgViewRetry', { timeout: 8000 });
    await settle();
    const n = calls(log, 'league_chat').length;
    await page.clock.runFor(60000);
    await settle();
    assert.equal(calls(log, 'league_chat').length, n, 'no polls behind a failed view');
    assert.equal(await page.locator('#lgChat').count(), 0, 'no chat card');
    fail = false;
    await page.click('#lgViewRetry');
    await page.waitForSelector('#lgChatList .lg-chat-row', { timeout: 8000 });
    const m = calls(log, 'league_chat').length;
    await page.clock.runFor(15000);
    await until(() => calls(log, 'league_chat').length === m + 1, 'polling restarted');
  }, /status of 400/);
}

// 4. Phones: long automatic posts and unbroken words wrap; nothing wider
// than the screen.
const wide = (page) => page.evaluate(() => [...document.querySelectorAll('body *')].filter((el) => {
  if (el.tagName === 'CANVAS') return false;
  const r = el.getBoundingClientRect();
  if (!r.width || r.right <= innerWidth + 0.5 || getComputedStyle(el).position === 'fixed') return false;
  for (let a = el.parentElement; a && a !== document.body; a = a.parentElement) {
    const cs = getComputedStyle(a);
    if (cs.overflowX !== 'visible' || cs.position === 'fixed') return false;
  }
  return true;
}).map((el) => el.tagName + '#' + el.id + '.' + el.className));
for (const width of [320, 390]) {
  const log = [];
  const word = 'Averyveryverylongwordwithoutanyspacesatallthatkeepsgoingandgoing';
  const long = [
    msg(1, { kind: 'system', name: null, body: 'Week ending 29 Nov results: ' + Array.from({ length: 12 }, (_, i) => 'Player' + i + ' beat Maximilian_Longname_' + i).join(', ') + '. ' + word }),
    msg(2, { name: 'Maximilian_Longname_99_and_more', can_delete: true, body: word + ' ' + word }),
    msg(3, { name: 'Fan', is_me: true, can_delete: true, body: word }),
  ];
  await run('phone ' + width, { viewport: { width, height: 844 }, routes: routes(log, { 'rpc/league_chat': chatReply(long) }) }, async (page) => {
    await openLeague(page, 1);
    await page.waitForSelector('#lgChatList .lg-chat-row', { timeout: 8000 });
    assert.ok(long[0].body.length > 280, 'a long automatic post');
    assert.deepEqual(await wide(page), [], 'nothing wider than the screen');
    const sideways = await page.$$eval('#lgChat, #lgChat *', (els) => els.filter((el) => el.scrollWidth > el.clientWidth + 1 && /auto|scroll/.test(getComputedStyle(el).overflowX)).map((el) => el.id || el.className));
    assert.deepEqual(sideways, [], 'no sideways scroll inside the chat');
    const list = await page.$eval('#lgChatList', (el) => [el.scrollWidth, el.clientWidth]);
    assert.ok(list[0] <= list[1], 'messages wrap inside the list: ' + list);
    const card = await page.$eval('#lgChat', (el) => el.getBoundingClientRect().right);
    assert.ok(card <= width, 'chat card inside the screen');
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width, 'page not wider than the screen');
  });
}

console.log('ok');
