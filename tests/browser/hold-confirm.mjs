// Hold to confirm: Delete league, Leave league, Remove member, Delete chat
// message and Cash out need a press-and-hold (a fill sweeps across the
// button) instead of a confirm() pop-up. A quick tap explains the gesture,
// letting go early cancels, the explaining line is captured at press time,
// live re-renders wait for the hold, and keyboard, touch and reduced motion
// all keep the hold.
import assert from 'node:assert/strict';
import { openPage, withStatus } from './harness.mjs';

const URL_ = 'http://127.0.0.1:8765/index.html';
const USER = { id: 'u1', email: 'fan@example.com' };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ----- League fixtures (as tests/browser/leagues.mjs and chat.mjs) -----
const LIST = [
  { league_id: 1, name: 'Sunday League', type: 'classic', is_owner: true, member_count: 3, colour: null, emblem: null },
  { league_id: 2, name: 'Office', type: 'classic', is_owner: false, member_count: 12, colour: null, emblem: null },
];
const MEMBERS = [
  { member_id: 11, display_name: 'Fan', tier: 'pro', is_owner: true, is_me: true, joined_at: '2026-11-01T10:00:00Z' },
  { member_id: 12, display_name: 'Bold', tier: 'pro', is_owner: false, joined_at: '2026-11-02T10:00:00Z' },
  { member_id: 13, display_name: 'Sam', tier: 'free', is_owner: false, joined_at: '2026-11-03T10:00:00Z' },
];
const TABLE = [{ rank: 1, member_id: 11, display_name: 'Fan', tier: 'pro', pct: 1 }];
const MSGS = [
  { id: 6, kind: 'user', name: 'Bold', is_me: false, can_delete: true, deleted: false, body: 'Hi all', created_at: '2026-11-28T18:30:00Z' },
  { id: 8, kind: 'user', name: 'Fan', is_me: true, can_delete: true, deleted: false, body: 'Morning', created_at: '2026-11-30T09:05:00Z' },
];

function leagueRoutes(log, state, over = {}) {
  const rec = (name, reply) => async (req) => { log.push({ name, body: req.postDataJSON() }); return typeof reply === 'function' ? reply(req.postDataJSON()) : reply; };
  const detail = (b) => b.p_league === 2
    ? { id: 2, name: 'Office', type: 'classic', is_owner: false, invite_code: null, colour: null, emblem: null, season_started: true, members: MEMBERS.map((m) => ({ ...m, is_owner: m.member_id === 12, is_me: m.member_id === 11 })) }
    : { id: 1, name: state.name, type: 'classic', is_owner: true, invite_code: 'ABC234', colour: null, emblem: null, season_started: true, members: MEMBERS };
  return {
    profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }), watchlist: () => [],
    'rpc/my_plan': () => ({ tier: 'pro', source: 'stripe', has_subscription: true }),
    'rpc/my_leagues': rec('my_leagues', LIST),
    'rpc/league_detail': rec('league_detail', detail),
    'rpc/league_classic_table': rec('league_classic_table', TABLE),
    'rpc/league_player_of_week': rec('league_player_of_week', []),
    'rpc/league_chat': rec('league_chat', { messages: MSGS, can_post: true }),
    'rpc/league_chat_delete': rec('league_chat_delete', null),
    'rpc/kick_member': rec('kick_member', null),
    'rpc/leave_league': rec('leave_league', null),
    'rpc/delete_league': rec('delete_league', null),
    ...Object.fromEntries(Object.entries(over).map(([k, v]) => [k, rec(k.replace('rpc/', ''), v)])),
  };
}

// Every run fails if a confirm() (or any dialog) ever opens.
async function run(name, opts, fn) {
  const { page, errors, browser } = await openPage(URL_, opts);
  let dialogs = 0;
  page.on('dialog', (d) => { dialogs++; d.dismiss(); });
  try {
    if (opts.reduced) await page.emulateMedia({ reducedMotion: 'reduce' });
    await page.waitForSelector('#lbTabLeagues', { timeout: 8000 });
    await fn(page);
    assert.equal(dialogs, 0, 'no confirm() pop-up');
    assert.deepEqual(errors.filter((e) => !(opts.allow && opts.allow.test(e))), [], 'page errors');
  } catch (e) { e.message = name + ': ' + e.message; throw e; }
  finally { await browser.close(); }
}
const count = (log, n) => log.filter((c) => c.name === n).length;
async function until(fn, what, ms = 8000) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(25)) if (await fn()) return;
  throw new Error('timed out waiting for ' + what);
}
async function openLeague(page, id = 1) {
  await page.click('#lbTabLeagues');
  await page.waitForSelector('.lg-item[data-league="' + id + '"]', { timeout: 8000 });
  await page.click('.lg-item[data-league="' + id + '"]');
  await page.waitForSelector('#lgTable tbody tr', { timeout: 8000 });
}
// Presses the mouse on the middle of an element (scrolled into view first).
async function press(page, sel) {
  const el = page.locator(sel).first();
  await el.scrollIntoViewIfNeeded();
  const b = await el.boundingBox();
  await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2);
  await page.mouse.down();
}
async function hold(page, sel, ms) { await press(page, sel); await sleep(ms); await page.mouse.up(); }
const noteOf = (page, sel) => page.$eval(sel, (b) => { const n = b.nextElementSibling; return n && n.classList.contains('pm-hold-note') ? n.textContent : null; });
const scaleOf = (page, sel) => page.$eval(sel + ' .pm-hold-fill', (f) => { const t = getComputedStyle(f).transform; return t === 'none' ? 1 : new DOMMatrix(t).a; });

// 1. tap hint: a quick tap explains the gesture for 2 s and sends nothing.
{
  const log = [];
  await run('tap hint', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    assert.equal(await page.$eval('#lgDelete', (b) => b.classList.contains('pm-hold')), true, 'Delete league is a hold button');
    assert.equal(await page.$eval('#lgDelete', (b) => b.dataset.holdMs), '1500');
    // Screen readers and switch access are told it needs a hold.
    for (const sel of ['#lgDelete', '#lgLeave', '.lg-kick', '.lg-chat-del']) {
      await page.waitForSelector(sel, { timeout: 8000 });
      assert.deepEqual(await page.$$eval(sel, (els) => [...new Set(els.map((b) => b.getAttribute('aria-description')))]), ['Press and hold to confirm'], sel + ' aria-description');
    }
    assert.equal(await page.getAttribute('.lg-chat-del', 'aria-label'), 'Delete this message');
    await page.click('#lgDelete');
    assert.equal(await noteOf(page, '#lgDelete'), 'Hold to confirm');
    assert.ok(await page.isVisible('#lgDelete + .pm-hold-note'), 'hint shown');
    await sleep(300);
    assert.equal(count(log, 'delete_league'), 0, 'a tap sends nothing');
    await sleep(1800);
    assert.equal(await noteOf(page, '#lgDelete'), '', 'hint gone after 2 s');
    assert.equal(count(log, 'delete_league'), 0);
  });
}

// 2. cancel: letting go early sends nothing and the fill drains.
{
  const log = [];
  await run('cancel', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    await press(page, '#lgDelete');
    await sleep(700);
    const mid = await scaleOf(page, '#lgDelete');
    assert.ok(mid > 0.3 && mid < 0.65, 'fill part-way at 700 ms: ' + mid);
    await page.mouse.up();
    await sleep(300);
    assert.equal(await scaleOf(page, '#lgDelete'), 0, 'drained within 300 ms');
    assert.equal(await noteOf(page, '#lgDelete'), '', 'no hint after a long-ish press');
    await sleep(1000);
    assert.equal(count(log, 'delete_league'), 0, 'cancelled: nothing sent');
  });
}

// 3. complete: a full 1.5 s hold deletes once; the note says what's at stake.
{
  const log = [];
  await run('complete', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    await press(page, '#lgDelete');
    await sleep(300);
    const note = await noteOf(page, '#lgDelete');
    assert.match(note, /Sunday League/);
    assert.match(note, /can't be undone/);
    await sleep(1300);
    await page.mouse.up();
    await until(() => count(log, 'delete_league') === 1, 'delete_league');
    await page.waitForFunction(() => /Deleted Sunday League\./.test(document.getElementById('lgListMsg').textContent), null, { timeout: 8000 });
    await sleep(300);
    assert.equal(count(log, 'delete_league'), 1, 'exactly one call');
    assert.deepEqual(log.find((c) => c.name === 'delete_league').body, { p_league: 1 });
  });
}

// 4. times: Leave 1 s, Remove member 1 s, chat delete 0.6 s.
{
  const log = [];
  await run('times: leave', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page, 2);
    await press(page, '#lgLeave');
    await sleep(200);
    assert.equal(await noteOf(page, '#lgLeave'), 'Leave Office?');
    await sleep(500);
    await page.mouse.up();
    await sleep(500);
    assert.equal(count(log, 'leave_league'), 0, 'not at 700 ms');
    await hold(page, '#lgLeave', 1100);
    await until(() => count(log, 'leave_league') === 1, 'leave_league');
    await page.waitForFunction(() => /You left Office\./.test(document.getElementById('lgListMsg').textContent), null, { timeout: 8000 });
  });
}
{
  const log = [];
  await run('times: remove member and chat delete', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page, 1);
    // Owner's Leave explains who takes over.
    await press(page, '#lgLeave');
    await sleep(200);
    assert.match(await noteOf(page, '#lgLeave'), /^Leave Sunday League\? Another member becomes the owner/);
    await page.mouse.up();
    // Remove member
    await press(page, '.lg-kick[data-member="13"]');
    await sleep(200);
    assert.equal(await noteOf(page, '.lg-kick[data-member="13"]'), "Remove Sam? They'll need a new code to rejoin.");
    await sleep(500);
    await page.mouse.up();
    await sleep(400);
    assert.equal(count(log, 'kick_member'), 0, 'not at 700 ms');
    await hold(page, '.lg-kick[data-member="13"]', 1100);
    await until(() => count(log, 'kick_member') === 1, 'kick_member');
    assert.deepEqual(log.find((c) => c.name === 'kick_member').body, { p_league: 1, p_member: 13 });
    await page.waitForFunction(() => /Removed Sam\./.test(document.getElementById('lgMembersMsg')?.textContent || ''), null, { timeout: 8000 });

    // Chat delete: 0.6 s, the label says what to do, no note.
    const del = '.lg-chat-row[data-id="6"] .lg-chat-del';
    await page.waitForSelector(del, { timeout: 8000 });
    assert.equal(await page.$eval(del, (b) => b.dataset.holdMs), '600');
    assert.equal((await page.textContent(del)).trim(), 'Delete');
    await press(page, del);
    await sleep(200);
    assert.equal((await page.textContent(del)).trim(), 'Hold to delete', 'label while pressed');
    assert.equal(await noteOf(page, del), null, 'no note for chat delete');
    await sleep(200);
    await page.mouse.up();
    await sleep(300);
    assert.equal(count(log, 'league_chat_delete'), 0, 'not at 400 ms');
    assert.equal((await page.textContent(del)).trim(), 'Delete', 'label back after cancelling');
    const chats = count(log, 'league_chat');
    await hold(page, del, 700);
    await until(() => count(log, 'league_chat_delete') === 1, 'league_chat_delete');
    assert.deepEqual(log.find((c) => c.name === 'league_chat_delete').body, { p_message: 6 });
    await until(() => count(log, 'league_chat') > chats, 'chat reloaded after the delete');
  });
}

// 5. survives re-render: a league reload mid-hold waits; the hold completes once;
//    the deferred re-render waits for the reply too (here a refusal, so the
//    view stays), so a second full hold before the reply sends nothing.
{
  const log = [];
  const state = { name: 'Sunday League' };
  await run('survives re-render', { session: USER, allow: /status of 400/, routes: leagueRoutes(log, state, {
    'rpc/delete_league': async () => { await sleep(2500); return withStatus(400, { code: 'P0001', message: 'Try again later.' }); },
  }) }, async (page) => {
    await openLeague(page);
    await page.$eval('#lgDelete', (b) => { b.dataset.mark = 'first'; });
    await press(page, '#lgDelete');
    await sleep(500);
    state.name = 'Renamed FC';
    await page.evaluate(() => lgLoadView());
    await until(() => log.filter((c) => c.name === 'league_detail').length >= 2, 'reloaded');
    await sleep(300);
    assert.equal(await page.$eval('#lgDelete', (b) => b.dataset.mark), 'first', 'button not rebuilt mid-hold');
    assert.equal(await page.textContent('#lgViewName'), 'Sunday League', 're-render waits');
    assert.ok((await scaleOf(page, '#lgDelete')) > 0.4, 'fill still running');
    await sleep(800);   // ~1.6 s in
    await page.mouse.up();
    await until(() => count(log, 'delete_league') === 1, 'delete_league');
    // The reply is still on its way: no rebuild yet, and a second hold sends nothing.
    assert.equal(await page.textContent('#lgViewName'), 'Sunday League', 're-render waits for the reply');
    await hold(page, '#lgDelete', 1600);
    assert.equal(count(log, 'delete_league'), 1, 'no second call while the first is in flight');
    // The reply: the deferred re-render runs, with the refusal kept.
    await page.waitForFunction(() => document.getElementById('lgViewName')?.textContent === 'Renamed FC', null, { timeout: 5000 });
    await page.waitForFunction(() => /Try again later\./.test(document.getElementById('lgDeleteMsg')?.textContent || ''), null, { timeout: 5000 });
    assert.notEqual(await page.$eval('#lgDelete', (b) => b.dataset.mark || ''), 'first', 'rebuilt after the reply');
    assert.equal(await page.isDisabled('#lgDelete'), false, 'can try again');
    assert.equal(count(log, 'delete_league'), 1, 'exactly one call');
    assert.equal(await page.evaluate(() => holdBusy()), false);
  });
}

// 6. keyboard: holding Space on a focused button.
{
  const log = [];
  await run('keyboard', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page, 2);
    await page.focus('#lgLeave');
    await page.keyboard.down('Space');
    await sleep(500);
    assert.equal(await noteOf(page, '#lgLeave'), 'Leave Office?');
    await sleep(300);
    assert.equal(count(log, 'leave_league'), 0, 'not yet');
    await sleep(300);
    await page.keyboard.up('Space');
    await until(() => count(log, 'leave_league') === 1, 'leave_league');
    await sleep(300);
    assert.equal(count(log, 'leave_league'), 1, 'exactly one call');
  });
}
{
  const log = [];
  await run('keyboard: Enter, released early', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page, 2);
    await page.focus('#lgLeave');
    await page.keyboard.down('Enter');
    await sleep(500);
    await page.keyboard.up('Enter');
    await sleep(800);
    assert.equal(count(log, 'leave_league'), 0, 'Enter released at 500 ms cancels');
  });
}

// 7. touch (a phone context, CDP touch events): a still long press completes
//    and doesn't select text or open a menu; a drag that starts on a hold
//    button scrolls and never confirms. Desktop: moving off the button cancels.
const PHONE = { viewport: { width: 375, height: 700 }, contextOptions: { hasTouch: true, isMobile: true } };
async function touchDrag(page, sel, steps, dy, gap) {
  const cdp = await page.context().newCDPSession(page);
  await page.$eval(sel, (b) => b.scrollIntoView({ block: 'center', behavior: 'instant' }));
  await sleep(400);
  const b = await page.locator(sel).first().boundingBox();
  const x = b.x + b.width / 2; let y = b.y + b.height / 2;
  const y0 = await page.evaluate(() => scrollY);
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y }] });
  for (let i = 0; i < steps; i++) { y -= dy; await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x, y }] }); await sleep(gap); }
  if (!steps) await sleep(gap);
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  await sleep(500);
  return (await page.evaluate(() => scrollY)) - y0;
}
{
  const log = [];
  await run('touch: still hold', { session: USER, ...PHONE, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    await page.locator('#lgDelete').scrollIntoViewIfNeeded();
    const st = await page.$eval('#lgDelete', (b) => { const c = getComputedStyle(b); return { us: c.userSelect, ta: c.touchAction }; });
    assert.equal(st.us, 'none');
    assert.equal(st.ta, 'manipulation', 'the page can still scroll from the button');
    assert.equal(await page.$eval('#lgDelete', (b) => {
      const e = new MouseEvent('contextmenu', { bubbles: true, cancelable: true });
      b.dispatchEvent(e); return e.defaultPrevented;
    }), true, 'long-press menu prevented');
    await touchDrag(page, '#lgDelete', 0, 0, 1700);
    await until(() => count(log, 'delete_league') === 1, 'delete_league');
  });
}
{
  const log = [];
  await run('touch: drag on Delete league', { session: USER, ...PHONE, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    const moved = await touchDrag(page, '#lgDelete', 20, 15, 90);   // 1.8 s, 300px up
    await sleep(500);
    assert.equal(count(log, 'delete_league'), 0, 'a drag never deletes (scrolled ' + moved + 'px)');
    assert.equal(await noteOf(page, '#lgDelete'), '', 'no "Hold to confirm" hint after a drag');
  });
}
{
  const log = [];
  await run('touch: drag on a chat Delete', { session: USER, ...PHONE, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    await page.waitForSelector('.lg-chat-del', { timeout: 8000 });
    await touchDrag(page, '.lg-chat-del', 8, 15, 90);   // 720 ms, 120px up
    await sleep(300);
    assert.equal(count(log, 'league_chat_delete'), 0, 'a drag never deletes a message');
    assert.equal((await page.textContent('.lg-chat-del')).trim(), 'Delete', 'label back, no hint');
  });
}
{
  const log = [];
  await run('desktop: moving off the button cancels', { session: USER, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    await press(page, '#lgDelete');
    await sleep(200);
    const b = await page.locator('#lgDelete').boundingBox();
    await page.mouse.move(b.x + b.width / 2, b.y - 80, { steps: 5 });
    await sleep(1600);
    await page.mouse.up();
    await sleep(300);
    assert.equal(count(log, 'delete_league'), 0, 'moved off: nothing sent');
    assert.equal(await noteOf(page, '#lgDelete'), '', 'no hint after moving off');
    assert.equal(await scaleOf(page, '#lgDelete'), 0, 'fill drained');
  });
}

// 8. reduced motion: still needs the full hold; the fill is a plain bar.
{
  const log = [];
  await run('reduced motion', { session: USER, reduced: true, routes: leagueRoutes(log, { name: 'Sunday League' }) }, async (page) => {
    await openLeague(page);
    await press(page, '#lgDelete');
    await sleep(700);
    const t = await page.$eval('#lgDelete .pm-hold-fill', (f) => { const s = getComputedStyle(f); return { dur: s.transitionDuration, ease: s.transitionTimingFunction, anim: s.animationName }; });
    const durs = t.dur.split(',').map((d) => parseFloat(d));
    const eases = t.ease.split(/,(?![^(]*\))/).map((e) => e.trim());
    assert.ok(durs.every((d, i) => d === 0 || eases[i % eases.length] === 'linear'), 'no eased transition: ' + JSON.stringify(t));
    assert.equal(t.anim, 'none');
    const mid = await scaleOf(page, '#lgDelete');
    assert.ok(mid > 0.3 && mid < 0.65, 'still fills over 1.5 s: ' + mid);
    await page.mouse.up();
    await sleep(100);
    assert.equal(await scaleOf(page, '#lgDelete'), 0, 'resets');
    await sleep(500);
    assert.equal(count(log, 'delete_league'), 0, 'not at 700 ms');
    await hold(page, '#lgDelete', 1600);
    await until(() => count(log, 'delete_league') === 1, 'delete_league');
  });
}

// ----- Cash out (fixtures as tests/browser/bets-portfolio.mjs) -----
const BRENTFORD = 'aaaaaaaa-0000-0000-0000-000000000001';
const TEAMS = [{ id: BRENTFORD, name: 'Brentford', league: 'epl', league_label: 'Premier League', tier: 'EPL', price: 63, chg: 0, league_order: 1, closed: false, ucl_stage: null }];
// Under 100 at 70, target 60 / stop 85; at 63: cash-out 99.29 with a 10.71 fee.
const bet = (price) => ({ id: 7, team_id: BRENTFORD, direction: 'down', stake: 100, entry_price: 70, target: 60, stop: 85, opened_at: '2026-12-01T10:00:00Z', closed_at: null, payout: null, closed_how: null, teams: { name: 'Brentford', price } });

// 9. Cash out: 0.8 s; the payout is captured at press time; a price update
//    mid-hold changes neither the note nor (until the hold ends) the table.
{
  const sent = [];
  const state = { price: 63 };
  const { page, errors, browser } = await openPage(URL_, { session: USER, routes: {
    teams: () => TEAMS, profiles: () => ({ coin_balance: 2000, display_name: 'Fan' }),
    'rpc/my_plan': () => ({ tier: 'free', source: null, has_subscription: false }),
    holdings: () => [], trades: () => [], watchlist: () => [], notifications: () => [],
    bets: (req) => (/closed_at=is\.null/.test(req.url()) ? [bet(state.price)] : []),
    'rpc/cash_out_bet': (req) => { sent.push(JSON.parse(req.postData())); return 99.29; },
  } });
  let dialogs = 0;
  page.on('dialog', (d) => { dialogs++; d.dismiss(); });
  try {
    const btn = '#betsBody .bet-cashout[data-bet="7"]';
    await page.waitForSelector(btn, { timeout: 8000 });
    assert.equal(await page.$eval(btn, (b) => b.dataset.holdMs), '800');
    assert.equal(await page.getAttribute(btn, 'aria-description'), 'Press and hold to confirm');
    // Not at 500 ms
    await hold(page, btn, 500);
    await sleep(400);
    assert.deepEqual(sent, [], 'not at 500 ms');
    // Full hold, with a price change at 250 ms
    await press(page, btn);
    await sleep(150);
    const note = await noteOf(page, btn);
    assert.equal(note, "Cash out your Under bet on Brentford? You'll get 99.29 coins (includes a 10.71 early-exit fee).");
    state.price = 50;
    await page.evaluate(() => loadBets());
    await sleep(250);
    assert.equal(await noteOf(page, btn), note, 'note unchanged by the price update');
    assert.match(await page.textContent('#betsBody tr'), /110\.00/, 'table waits for the hold');
    await sleep(500);   // ~900 ms in
    await page.mouse.up();
    await page.waitForFunction(() => /Cashed out: \+99\.29 coins/.test(document.getElementById('betsMsg').textContent), null, { timeout: 8000 });
    assert.deepEqual(sent, [{ p_bet_id: 7 }], 'one cash-out call');
    await page.waitForFunction(() => /128\.57/.test(document.querySelector('#betsBody tr')?.textContent || ''), null, { timeout: 8000 });
    assert.equal(dialogs, 0, 'no confirm() pop-up');
    assert.deepEqual(errors, [], 'page errors');
  } catch (e) { e.message = 'cash out: ' + e.message; throw e; }
  finally { await browser.close(); }
}

console.log('ok');
