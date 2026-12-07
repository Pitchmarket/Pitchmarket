import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { inSendWindow, ukWeekStart, sendBudget, runSend, resendSender, timedFetch } from '../send-emails.js';
import { verifyToken } from '../supabase/functions/email-link/email-token.js';

const SECRET = 'test-secret-for-links';
const SUPABASE_URL = 'https://example.supabase.co';
const NOW = new Date('2026-12-07T07:00:00Z');   // Monday 07:00 GMT

const at = (iso) => new Date(iso);

// ---------- Time window and week ----------

test('inSendWindow: recap Monday 07:00-20:59 UK, preview Thu 18:00-23:59 and Fri 07:00-13:59', () => {
  const cases = [
    ['recap', '2026-12-07T07:00:00Z', true],     // Mon 07:00 GMT
    ['recap', '2026-12-07T20:59:00Z', true],
    ['recap', '2026-12-07T21:00:00Z', false],
    ['recap', '2026-12-07T06:59:00Z', false],
    ['recap', '2026-07-06T06:17:00Z', true],     // Mon 07:17 BST
    ['recap', '2026-07-06T05:59:00Z', false],    // Mon 06:59 BST
    ['recap', '2026-12-08T08:00:00Z', false],    // Tuesday
    ['preview', '2026-12-10T18:17:00Z', true],   // Thu 18:17
    ['preview', '2026-12-10T23:59:00Z', true],
    ['preview', '2026-12-10T17:59:00Z', false],
    ['preview', '2026-12-11T00:17:00Z', false],  // Fri 00:17
    ['preview', '2026-12-11T07:17:00Z', true],
    ['preview', '2026-12-11T13:59:00Z', true],
    ['preview', '2026-12-11T14:00:00Z', false],
    ['preview', '2026-12-09T18:00:00Z', false],  // Wed 18:00
    ['preview', '2026-07-10T06:17:00Z', true],   // Fri 07:17 BST
    ['nonsense', '2026-12-10T18:00:00Z', false],
  ];
  for (const [kind, iso, want] of cases) assert.equal(inSendWindow(kind, at(iso)), want, `${kind} ${iso}`);
});

test('Thursday and Friday previews share one week key, so email_log dedupes across both days', () => {
  assert.equal(ukWeekStart(at('2026-12-10T18:17:00Z')), '2026-12-07');
  assert.equal(ukWeekStart(at('2026-12-11T07:17:00Z')), '2026-12-07');
});

test('workflow cron: hourly at minute 17 over the UTC hours, kind chosen from the UTC weekday', () => {
  const yml = readFileSync(new URL('../.github/workflows/send-emails.yml', import.meta.url), 'utf8');
  assert.match(yml, /cron: '17 6-20 \* \* 1'/);
  assert.match(yml, /cron: '17 17-23 \* \* 4'/);
  assert.match(yml, /cron: '17 6-13 \* \* 5'/);
  assert.match(yml, /\*' \* \* 1'\) KIND=recap/);
  assert.match(yml, /\*' \* \* 4'\|\*' \* \* 5'\) KIND=preview/);
  assert.match(yml, /delay/i);
});

test('ukWeekStart is the UK Monday of the week', () => {
  assert.equal(ukWeekStart(at('2026-12-10T18:00:00Z')), '2026-12-07');
  assert.equal(ukWeekStart(at('2026-12-06T23:30:00Z')), '2026-11-30');      // Sunday 23:30 GMT
  assert.equal(ukWeekStart(at('2026-12-07T00:30:00Z')), '2026-12-07');      // Monday 00:30 GMT
  assert.equal(ukWeekStart(at('2026-07-05T23:30:00Z')), '2026-07-06');      // Monday 00:30 BST
});

test('sendBudget keeps the reserve and never goes below 0', () => {
  assert.equal(sendBudget({ dailyLimit: 100, reserve: 20, sentToday: 75 }), 5);
  assert.equal(sendBudget({ dailyLimit: 100, reserve: 20, sentToday: 0 }), 80);
  assert.equal(sendBudget({ dailyLimit: 100, reserve: 20, sentToday: 95 }), 0);
});

test('sendBudget: a limit or reserve that is not a number falls back to 100 / 20', () => {
  assert.equal(sendBudget({ dailyLimit: 'abc', reserve: 20, sentToday: 0 }), 80);
  assert.equal(sendBudget({ dailyLimit: null, reserve: null, sentToday: 0 }), 80);
  assert.equal(sendBudget({ dailyLimit: undefined, reserve: 'abc', sentToday: 10 }), 70);
  assert.equal(sendBudget({ dailyLimit: '50', reserve: '10', sentToday: 0 }), 40);
  assert.equal(sendBudget({ dailyLimit: 50.7, reserve: 10.2, sentToday: 0 }), 40);
  assert.equal(sendBudget({ dailyLimit: Infinity, reserve: 20, sentToday: 0 }), 80);
});

// ---------- runSend with a fake database and sender ----------

const busyFacts = (name = 'Sam') => ({
  display_name: name,
  last_seen_at: '2026-12-06T10:00:00Z',
  value_now: 2100,
  holdings: [{ team: 'Chelsea', league: 'Premier League', shares: 10, price: 12.4, price_week_ago: 11.1, chg_week_pct: 11.7, closed: false }],
  fixtures: [],
  leagues: [],
  kickabout_won_today: 4,
  best_value_before: 2000,
});
const quietFacts = () => ({ ...busyFacts(), holdings: [{ ...busyFacts().holdings[0], chg_week_pct: 1, price_week_ago: 12.3 }] });

function fakeDb({ enabled = true, recipients = [], facts = {}, sentToday = 0, dailyLimit = 100, reserve = 20, logSent, sweep } = {}) {
  const calls = { logSent: [], finishRun: [], facts: [], startRun: [], dropRun: [], sweep: [], order: [] };
  const db = {
    calls,
    async settings() { return { enabled, daily_limit: dailyLimit, reserve, news: 'Big news' }; },
    async recipients(kind, weekStart) { calls.recipients = [kind, weekStart]; return recipients; },
    async sweep(userId, now) {
      calls.sweep.push([userId, now]);
      calls.order.push(`sweep ${userId}`);
      if (sweep) return sweep(userId);
      return 0;
    },
    async facts(userId, kind) {
      calls.facts.push([userId, kind]);
      calls.order.push(`facts ${userId}`);
      const f = facts[userId];
      if (f instanceof Error) throw f;
      return f ?? busyFacts();
    },
    async logSent(userId, kind, weekStart, resendId) {
      calls.logSent.push([userId, kind, weekStart, resendId]);
      return logSent ? logSent(userId) : true;
    },
    async sentToday() { return sentToday; },
    async startRun(kind) { calls.startRun.push(kind); return 42; },
    async finishRun(id, summary) { calls.finishRun.push([id, summary]); },
    async dropRun(id) { calls.dropRun.push(id); },
    async userByEmail(email) {
      calls.userByEmail = email;
      return email === 'me@example.com' ? { user_id: 'u-me', email: 'me@example.com', display_name: 'Me' } : null;
    },
  };
  return db;
}

function fakeSender({ failFor = [] } = {}) {
  const sent = [];
  const sendEmail = async (msg) => {
    if (failFor.includes(msg.to)) throw new Error('Resend 422: The to address is invalid');
    sent.push(msg);
    return { id: `re_${sent.length}` };
  };
  return { sent, sendEmail };
}

const people = (n) => Array.from({ length: n }, (_, i) => ({ user_id: `u${i + 1}`, email: `p${i + 1}@example.com`, display_name: `P${i + 1}` }));
const quietLog = () => {};
const run = (over) => runSend({ kind: 'recap', now: NOW, secret: SECRET, supabaseUrl: SUPABASE_URL, log: quietLog, wait: async () => {}, ...over });

test('disabled setting: nothing sent, note says disabled, no run row', async () => {
  const db = fakeDb({ enabled: false, recipients: people(3) });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail });
  assert.equal(r.sent, 0);
  assert.equal(sent.length, 0);
  assert.match(String(r.notes.disabled), /disabled|off/i);
  assert.equal(db.calls.facts.length, 0);
  assert.equal(db.calls.startRun.length, 0);
  assert.equal(db.calls.finishRun.length, 0);
});

test('nobody left to email: sends nothing and the log says so neutrally', async () => {
  const db = fakeDb({ recipients: [] });
  const { sent, sendEmail } = fakeSender();
  const lines = [];
  const r = await run({ db, sendEmail, log: (l) => lines.push(l) });
  assert.equal(r.sent, 0);
  assert.equal(sent.length, 0);
  assert.ok(lines.some((l) => /Nothing to send: no player is left to email for the recap of 2026-12-07/.test(l)), lines.join('|'));
  assert.ok(!lines.some((l) => /outside the .*window/i.test(l)));
});

test('an in-window run where everyone has nothing to say keeps no run row and says so', async () => {
  const db = fakeDb({ recipients: people(3), facts: { u1: quietFacts(), u2: quietFacts(), u3: quietFacts() } });
  const { sent, sendEmail } = fakeSender();
  const lines = [];
  const r = await run({ db, sendEmail, log: (l) => lines.push(l) });
  assert.equal(sent.length, 0);
  assert.equal(r.notes.nothing, 3);
  assert.deepEqual(db.calls.finishRun, []);
  assert.deepEqual(db.calls.dropRun, [42]);
  assert.ok(lines.includes('Nothing new to send: everyone due has had it or has nothing to say.'), lines.join('|'));
});

test('an empty recipient list keeps no run row', async () => {
  const db = fakeDb({ recipients: [] });
  const { sendEmail } = fakeSender();
  await run({ db, sendEmail });
  assert.deepEqual(db.calls.finishRun, []);
  assert.deepEqual(db.calls.dropRun, [42]);
});

test('a run that sends, fails or hits the limit keeps and finishes its row', async () => {
  for (const [name, over, sender] of [
    ['sends', { recipients: people(2) }, fakeSender()],
    ['fails', { recipients: people(1) }, fakeSender({ failFor: ['p1@example.com'] })],
    ['limit', { recipients: people(2), sentToday: 80 }, fakeSender()],
  ]) {
    const db = fakeDb(over);
    const r = await run({ db, sendEmail: sender.sendEmail });
    assert.deepEqual(db.calls.startRun, ['recap'], name);
    assert.deepEqual(db.calls.finishRun, [[42, r]], name);
    assert.deepEqual(db.calls.dropRun, [], name);
  }
});

test('a test run that sends nothing still keeps its row', async () => {
  const db = fakeDb();
  const { sendEmail } = fakeSender();
  await run({ db, sendEmail, testTo: 'nobody@example.com' });
  assert.equal(db.calls.finishRun.length, 1);
  assert.deepEqual(db.calls.dropRun, []);
});

test('7 recipients, budget 5, one with nothing: 5 sent in order, 2 skipped', async () => {
  const db = fakeDb({ recipients: people(7), facts: { u3: quietFacts() }, sentToday: 75 });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail });
  assert.equal(r.sent, 5);
  assert.equal(r.skipped, 2);
  assert.equal(r.failed, 0);
  assert.equal(r.notes.nothing, 1);
  assert.equal(r.notes.limit, 1);
  assert.deepEqual(sent.map((m) => m.to), ['p1@example.com', 'p2@example.com', 'p4@example.com', 'p5@example.com', 'p6@example.com']);
  assert.deepEqual(db.calls.recipients, ['recap', '2026-12-07']);
  assert.deepEqual(db.calls.logSent.map((c) => c[0]), ['u1', 'u2', 'u4', 'u5', 'u6']);
  assert.deepEqual(db.calls.logSent[0], ['u1', 'recap', '2026-12-07', 're_1']);
  assert.deepEqual(db.calls.finishRun[0][1], r);
});

test('logSent returning false is not counted as sent', async () => {
  const db = fakeDb({ recipients: people(3), logSent: (u) => u !== 'u2' });
  const { sendEmail } = fakeSender();
  const r = await run({ db, sendEmail });
  assert.equal(r.sent, 2);
  assert.equal(r.notes.already_sent, 1);
});

test('logSent failing every time stops the run: no more sends, rest skipped', async () => {
  const db = fakeDb({ recipients: people(5), logSent: (u) => { if (u === 'u2') throw new Error('timeout'); return true; } });
  const { sent, sendEmail } = fakeSender();
  const waits = [];
  const r = await run({ db, sendEmail, wait: async (ms) => waits.push(ms) });
  assert.deepEqual(sent.map((m) => m.to), ['p1@example.com', 'p2@example.com']);
  assert.equal(db.calls.logSent.filter((c) => c[0] === 'u2').length, 3);
  assert.deepEqual(waits, [1000, 2000]);
  assert.equal(r.sent, 1);
  assert.equal(r.failed, 1);
  assert.equal(r.skipped, 3);
  assert.equal(r.notes.stopped, 3);
  assert.match(r.notes.failures[0].reason, /not logged.*timeout/);
  assert.equal(db.calls.finishRun.length, 1);
});

test('logSent failing once then working carries on', async () => {
  let failures = 0;
  const db = fakeDb({ recipients: people(3), logSent: (u) => { if (u === 'u1' && failures++ === 0) throw new Error('blip'); return true; } });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail });
  assert.equal(sent.length, 3);
  assert.equal(r.sent, 3);
  assert.equal(r.failed, 0);
  assert.equal(r.notes.stopped, undefined);
});

test('one send throwing counts failed 1 and the rest still go', async () => {
  const db = fakeDb({ recipients: people(4) });
  const { sent, sendEmail } = fakeSender({ failFor: ['p2@example.com'] });
  const lines = [];
  const r = await run({ db, sendEmail, log: (s) => lines.push(s) });
  assert.equal(r.sent, 3);
  assert.equal(r.failed, 1);
  assert.equal(sent.length, 3);
  assert.equal(r.notes.failures.length, 1);
  assert.equal(r.notes.failures[0].user, 'u2');
  assert.match(r.notes.failures[0].reason, /422/);
  // No email address in the notes or the log.
  assert.doesNotMatch(JSON.stringify(r.notes) + lines.join('\n'), /@/);
});

test('a facts error counts as failed and the run carries on', async () => {
  const db = fakeDb({ recipients: people(2), facts: { u1: new Error('facts broke') } });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail });
  assert.equal(r.failed, 1);
  assert.equal(r.sent, 1);
  assert.equal(sent[0].to, 'p2@example.com');
  assert.match(r.notes.failures[0].reason, /facts broke/);
});

test('daily limit as text in the settings still sends within 100 - 20', async () => {
  const db = fakeDb({ recipients: people(3), dailyLimit: 'abc', reserve: null, sentToday: 79 });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail });
  assert.equal(sent.length, 1);
  assert.equal(r.notes.limit, 2);
});

test('the log names no player: counts only', async () => {
  const db = fakeDb({ recipients: people(4), logSent: (u) => u !== 'u3' });
  const { sendEmail } = fakeSender({ failFor: ['p2@example.com'] });
  const lines = [];
  const r = await run({ db, sendEmail, log: (s) => lines.push(s) });
  assert.equal(r.failed, 1);
  assert.equal(r.notes.failures[0].user, 'u2', 'details stay in the run notes');
  assert.doesNotMatch(lines.join('\n'), /\bu\d\b/);
  // Not even inside an error message.
  const id = '11111111-2222-3333-4444-555555555555';
  const idLines = [];
  const r2 = await run({ db: fakeDb({ recipients: people(1), facts: { u1: new Error(`no profile ${id}`) } }), sendEmail, log: (s) => idLines.push(s) });
  assert.match(r2.notes.failures[0].reason, new RegExp(id));
  assert.doesNotMatch(idLines.join('\n'), new RegExp(id));
  const test = [];
  await run({ db: fakeDb(), sendEmail, testTo: 'me@example.com', log: (s) => test.push(s) });
  assert.doesNotMatch(test.join('\n'), /u-me/);
});

test('each email has the sender, reply-to, unsubscribe headers and a signed link', async () => {
  const db = fakeDb({ recipients: people(2) });
  const { sent, sendEmail } = fakeSender();
  await run({ db, sendEmail });
  assert.equal(sent.length, 2);
  for (const [i, m] of sent.entries()) {
    assert.equal(m.from, 'PitchMarket <no-reply@pitchmarketgame.com>');
    assert.equal(m.reply_to, 'support@pitchmarketgame.com');
    assert.equal(m.headers['List-Unsubscribe-Post'], 'List-Unsubscribe=One-Click');
    const match = m.headers['List-Unsubscribe'].match(/^<([^>]+)>, <mailto:support@pitchmarketgame\.com\?subject=unsubscribe>$/);
    assert.ok(match, m.headers['List-Unsubscribe']);
    const url = new URL(match[1]);
    assert.equal(url.origin + url.pathname, `${SUPABASE_URL}/functions/v1/email-link`);
    assert.deepEqual(await verifyToken(url.searchParams.get('t'), SECRET), { u: `u${i + 1}`, k: 'recap' });
    assert.ok(m.html.includes('https://pitchmarketgame.com/#email-settings'));
    // The links in the body open the site's unsubscribe box; only the
    // header (mail apps' one-click POST) goes to the function.
    const site = `https://pitchmarketgame.com/#unsubscribe=${url.searchParams.get('t')}`;
    assert.ok(m.html.includes(`href="${site}"`), 'html unsubscribe link on the site');
    assert.ok(m.text.includes(`Unsubscribe: ${site}`), 'text unsubscribe link on the site');
    assert.ok(!m.html.includes('/functions/v1/') && !m.text.includes('/functions/v1/'), 'no function link in the body');
    assert.ok(m.text.includes('Big news'));
    assert.ok(m.subject && !m.subject.startsWith('[Test]'));
  }
});

test('test run: [Test] subject, no email_log, sends while disabled', async () => {
  const db = fakeDb({ enabled: false, recipients: people(3), facts: { 'u-me': quietFacts() } });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail, testTo: 'me@example.com', kind: 'preview' });
  assert.equal(r.sent, 1);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].to, 'me@example.com');
  assert.ok(sent[0].subject.startsWith('[Test] '));
  assert.equal(db.calls.logSent.length, 0);
  assert.equal(db.calls.recipients, undefined);
  assert.equal(r.notes.test, true);
  const t = new URL(sent[0].headers['List-Unsubscribe'].slice(1).split('>')[0]).searchParams.get('t');
  assert.deepEqual(await verifyToken(t, SECRET), { u: 'u-me', k: 'preview' });
});

test('test run for an unknown address sends nothing', async () => {
  const db = fakeDb();
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail, testTo: 'nobody@example.com' });
  assert.equal(sent.length, 0);
  assert.equal(r.sent, 0);
  assert.equal(r.failed, 1);
  assert.doesNotMatch(JSON.stringify(r.notes), /@/);
});

// ---------- AI wording ----------

// A stub AI caller: reads the batch's keys from the prompt's last line and
// answers each with `answer(key)` (undefined leaves that key out).
function stubAi(answer = (k) => ({ subject: `Chelsea flew for you, mate ${'ABCDEFGHIJKLMNOPQRSTUVWXYZ'[k]}`, intro: 'Chelsea had a cracking week. Nice one.' })) {
  const prompts = [];
  const call = async (prompt) => {
    prompts.push(prompt);
    const players = JSON.parse(prompt.trim().split('\n').pop());
    return JSON.stringify(players.map((p) => { const a = answer(p.key); return a && { key: p.key, ...a }; }).filter(Boolean));
  };
  return { prompts, call };
}
const templateSubject = 'Chelsea up 11.7% this week';

test('recap for 3 players: 3 sweeps before facts, one AI call, AI subjects sent, one fallback', async () => {
  const db = fakeDb({ recipients: people(3) });
  const { sent, sendEmail } = fakeSender();
  const ai = stubAi((k) => (k === 1
    ? { subject: 'Chelsea flew, mate', intro: 'Up a cool 99%.' } // a made-up figure
    : { subject: `Chelsea flew for you, mate ${'AC'[k / 2]}`, intro: 'Chelsea had a cracking week. Nice one.' }));
  const r = await run({ db, sendEmail, ai: ai.call });
  assert.equal(db.calls.sweep.length, 3);
  assert.deepEqual(db.calls.sweep.map((c) => c[0]), ['u1', 'u2', 'u3']);
  assert.equal(db.calls.sweep[0][1], NOW);
  assert.deepEqual(db.calls.order, ['sweep u1', 'facts u1', 'sweep u2', 'facts u2', 'sweep u3', 'facts u3']);
  assert.equal(ai.prompts.length, 1);
  assert.equal(sent.length, 3);
  assert.deepEqual(sent.map((m) => m.subject), ['Chelsea flew for you, mate A', templateSubject, 'Chelsea flew for you, mate C']);
  assert.ok(sent[0].text.includes('Chelsea had a cracking week.'));
  assert.ok(!sent[1].text.includes('99%'));
  assert.equal(r.sent, 3);
  assert.equal(r.notes.ai_written, 2);
  assert.equal(r.notes.ai_fallback, 1);
  assert.deepEqual(r.notes.ai_fallback_reasons, { number: 1 });
  assert.equal(r.notes.achievements_refresh_failed, 0);
});

test('the AI gets batch-local keys only: no player ids or email addresses', async () => {
  const db = fakeDb({ recipients: people(3) });
  const { sendEmail } = fakeSender();
  const ai = stubAi();
  await run({ db, sendEmail, ai: ai.call });
  const players = JSON.parse(ai.prompts[0].trim().split('\n').pop());
  assert.deepEqual(players.map((p) => p.key), [0, 1, 2]);
  assert.doesNotMatch(ai.prompts[0], /@|\bu\d\b/);
});

test('a sweep that throws for one player still sends all 3, counted in the notes', async () => {
  const db = fakeDb({ recipients: people(3), sweep: (u) => { if (u === 'u2') throw new Error('sweep_achievements_one: timeout'); return 1; } });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail, ai: stubAi().call });
  assert.equal(sent.length, 3);
  assert.equal(r.sent, 3);
  assert.equal(r.failed, 0);
  assert.equal(r.notes.achievements_refresh_failed, 1);
});

test('a missing sweep function is ignored silently', async () => {
  for (const code of ['PGRST202', '42883']) {
    const db = fakeDb({ recipients: people(2), sweep: () => { throw Object.assign(new Error('sweep_achievements_one: Could not find the function'), { code }); } });
    const { sent, sendEmail } = fakeSender();
    const lines = [];
    const r = await run({ db, sendEmail, log: (l) => lines.push(l) });
    assert.equal(sent.length, 2);
    assert.equal(r.notes.achievements_refresh_failed, 0);
    assert.doesNotMatch(lines.join('\n'), /achievement/i);
  }
});

test('no AI caller: all sent with template wording, reason ai_off', async () => {
  const db = fakeDb({ recipients: people(3) });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail, ai: null });
  assert.equal(sent.length, 3);
  assert.ok(sent.every((m) => m.subject === templateSubject));
  assert.equal(r.notes.ai_written, 0);
  assert.equal(r.notes.ai_fallback, 3);
  assert.deepEqual(r.notes.ai_fallback_reasons, { ai_off: 3 });
});

test('--no-ai never calls the AI', async () => {
  const db = fakeDb({ recipients: people(3) });
  const { sent, sendEmail } = fakeSender();
  const ai = stubAi();
  const r = await run({ db, sendEmail, ai: ai.call, noAi: true });
  assert.equal(ai.prompts.length, 0);
  assert.equal(sent.length, 3);
  assert.deepEqual(r.notes.ai_fallback_reasons, { ai_off: 3 });
});

test('the AI down or replying junk: every email still sends, the notes say why', async () => {
  const db = fakeDb({ recipients: people(3) });
  const { sent, sendEmail } = fakeSender();
  const r = await run({ db, sendEmail, ai: async () => 'Sorry, I cannot help with that.' });
  assert.equal(sent.length, 3);
  assert.ok(sent.every((m) => m.subject === templateSubject));
  assert.equal(r.notes.ai_written, 0);
  assert.equal(r.notes.ai_fallback, 3);
  assert.deepEqual(r.notes.ai_fallback_reasons, { bad_json: 3 });
  assert.equal(r.notes.ai_errors.length, 1);

  const down = await run({ db: fakeDb({ recipients: people(2) }), sendEmail: fakeSender().sendEmail, ai: async () => { throw new Error('Gemini HTTP 503'); } });
  assert.equal(down.sent, 2);
  assert.deepEqual(down.notes.ai_fallback_reasons, { ai_down: 2 });
  assert.match(down.notes.ai_errors[0], /503/);
});

test('the AI down for one batch: later batches use the template without calling it', async () => {
  const db = fakeDb({ recipients: people(20) });
  const { sent, sendEmail } = fakeSender();
  let calls = 0;
  const waits = [];
  const r = await run({ db, sendEmail, ai: async () => { calls++; throw new Error('network error reaching Gemini: timeout'); }, wait: async (ms) => waits.push(ms) });
  assert.equal(calls, 1);
  assert.deepEqual(waits, []);
  assert.equal(sent.length, 20);
  assert.ok(sent.every((m) => m.subject === templateSubject));
  assert.deepEqual(r.notes.ai_fallback_reasons, { ai_down: 20 });
  assert.equal(r.notes.ai_errors.length, 1);
});

test('a bad reply does not switch the AI off for later batches', async () => {
  const db = fakeDb({ recipients: people(20) });
  const { sendEmail } = fakeSender();
  let calls = 0;
  const good = stubAi();
  const r = await run({ db, sendEmail, ai: async (p) => (calls++ === 0 ? 'not json' : good.call(p)) });
  assert.equal(calls, 2);
  assert.deepEqual(r.notes.ai_fallback_reasons, { bad_json: 15 });
  assert.equal(r.notes.ai_written, 5);
});

test('AI counts never exceed sent: an email logged by another run is not counted', async () => {
  const db = fakeDb({ recipients: people(3), logSent: (u) => u !== 'u2' });
  const { sendEmail } = fakeSender();
  const r = await run({ db, sendEmail, ai: stubAi().call });
  assert.equal(r.sent, 2);
  assert.equal(r.notes.ai_written + r.notes.ai_fallback, 2);
});

test('timedFetch gives each AI request its own 45 s timeout signal', async () => {
  const asked = [];
  const seen = [];
  const signal = new AbortController().signal;
  const f = timedFetch(async (url, init) => { seen.push([url, init]); return 'ok'; }, undefined, (ms) => { asked.push(ms); return signal; });
  assert.equal(await f('https://ai.example/x', { method: 'POST', body: '{}' }), 'ok');
  await f('https://ai.example/y', {});
  assert.deepEqual(asked, [45000, 45000]);
  assert.equal(seen[0][1].signal, signal);
  assert.equal(seen[0][1].method, 'POST');
  assert.equal(seen[0][1].body, '{}');
});

test('players with nothing to say or over the limit never go to the AI', async () => {
  const db = fakeDb({ recipients: people(5), facts: { u2: quietFacts() }, sentToday: 78 });
  const { sent, sendEmail } = fakeSender();
  const ai = stubAi();
  const r = await run({ db, sendEmail, ai: ai.call });
  assert.equal(ai.prompts.length, 1);
  assert.equal(JSON.parse(ai.prompts[0].trim().split('\n').pop()).length, 2);
  assert.deepEqual(sent.map((m) => m.to), ['p1@example.com', 'p3@example.com']);
  assert.equal(r.notes.nothing, 1);
  assert.equal(r.notes.limit, 2);
  assert.deepEqual(db.calls.facts.map((c) => c[0]), ['u1', 'u2', 'u3']);
});

test('batches of 15, at least 4 s apart', async () => {
  const db = fakeDb({ recipients: people(32) });
  const { sent, sendEmail } = fakeSender();
  const ai = stubAi();
  const waits = [];
  const r = await run({ db, sendEmail, ai: ai.call, wait: async (ms) => waits.push(ms) });
  assert.equal(sent.length, 32);
  assert.deepEqual(ai.prompts.map((p) => JSON.parse(p.trim().split('\n').pop()).length), [15, 15, 2]);
  assert.deepEqual(waits, [4000, 4000]);
  assert.equal(r.notes.ai_written, 32);
  assert.equal(sent[15].subject, 'Chelsea flew for you, mate A');
});

test('logSent failing mid-batch stops the run and counts the rest of the batch and the list', async () => {
  const db = fakeDb({ recipients: people(20), logSent: (u) => { if (u === 'u3') throw new Error('timeout'); return true; } });
  const { sent, sendEmail } = fakeSender();
  const ai = stubAi();
  const r = await run({ db, sendEmail, ai: ai.call });
  assert.equal(sent.length, 3);
  assert.equal(ai.prompts.length, 1);
  assert.equal(r.sent, 2);
  assert.equal(r.failed, 1);
  assert.equal(r.notes.stopped, 17);
  assert.equal(r.skipped, 17);
});

test('a preview run does not refresh achievements', async () => {
  const db = fakeDb({ recipients: people(2) });
  const { sendEmail } = fakeSender();
  await run({ db, sendEmail, kind: 'preview', ai: stubAi().call });
  assert.equal(db.calls.sweep.length, 0);
});

test('test run uses the AI and keeps the [Test] prefix', async () => {
  const db = fakeDb({ enabled: false });
  const { sent, sendEmail } = fakeSender();
  const ai = stubAi();
  const r = await run({ db, sendEmail, testTo: 'me@example.com', ai: ai.call });
  assert.equal(ai.prompts.length, 1);
  assert.equal(sent[0].subject, '[Test] Chelsea flew for you, mate A');
  assert.equal(r.notes.ai_written, 1);
});

test('workflow: AI keys from secrets, and a no_ai switch for manual runs', () => {
  const yml = readFileSync(new URL('../.github/workflows/send-emails.yml', import.meta.url), 'utf8');
  assert.match(yml, /GEMINI_API_KEY: \$\{\{ secrets\.GEMINI_API_KEY \}\}/);
  assert.match(yml, /GEMINI_MODEL: \$\{\{ vars\.GEMINI_MODEL \}\}/);
  assert.match(yml, /AI_PROVIDER: /);
  assert.match(yml, /# ANTHROPIC_API_KEY: \$\{\{ secrets\.ANTHROPIC_API_KEY \}\}/);
  assert.match(yml, /no_ai:\s*\n\s*description: [^\n]+\n\s*type: boolean/);
  assert.match(yml, /--no-ai/);
});

// ---------- Resend sender ----------

function fakeFetch(responses) {
  const calls = [];
  const fetch = async (url, init) => {
    calls.push({ url, init });
    const r = responses.shift();
    return {
      ok: r.status >= 200 && r.status < 300,
      status: r.status,
      headers: { get: (h) => (r.headers || {})[h.toLowerCase()] ?? null },
      json: async () => r.body,
      text: async () => JSON.stringify(r.body),
    };
  };
  return { calls, fetch };
}

const message = { from: 'PitchMarket <no-reply@pitchmarketgame.com>', reply_to: 'support@pitchmarketgame.com', to: 'a@example.com', subject: 'Hi', html: '<p>Hi</p>', text: 'Hi', headers: { 'List-Unsubscribe': '<x>' } };

test('resendSender posts to Resend and returns the id', async () => {
  const { calls, fetch } = fakeFetch([{ status: 200, body: { id: 're_1' } }]);
  const send = resendSender({ apiKey: 'key', fetch, wait: async () => {} });
  assert.deepEqual(await send(message), { id: 're_1' });
  assert.equal(calls[0].url, 'https://api.resend.com/emails');
  assert.equal(calls[0].init.method, 'POST');
  assert.equal(calls[0].init.headers.Authorization, 'Bearer key');
  const body = JSON.parse(calls[0].init.body);
  assert.deepEqual(body.to, ['a@example.com']);
  assert.equal(body.reply_to, 'support@pitchmarketgame.com');
  assert.deepEqual(body.headers, { 'List-Unsubscribe': '<x>' });
});

test('resendSender: non-2xx throws; 429 waits and retries once', async () => {
  const bad = fakeFetch([{ status: 422, body: { message: 'Invalid to' } }]);
  await assert.rejects(resendSender({ apiKey: 'k', fetch: bad.fetch, wait: async () => {} })(message), /422/);

  const waits = [];
  const limited = fakeFetch([{ status: 429, body: { message: 'Too many' } }, { status: 200, body: { id: 're_2' } }]);
  const send = resendSender({ apiKey: 'k', fetch: limited.fetch, wait: async (ms) => waits.push(ms) });
  assert.deepEqual(await send(message), { id: 're_2' });
  assert.equal(limited.calls.length, 2);
  assert.ok(waits.some((ms) => ms >= 1000));

  const twice = fakeFetch([{ status: 429, body: {} }, { status: 429, body: {} }]);
  await assert.rejects(resendSender({ apiKey: 'k', fetch: twice.fetch, wait: async () => {} })(message), /429/);
  assert.equal(twice.calls.length, 2);
});

test('resendSender: each request has a 20 s timeout, and a timeout throws', async () => {
  const { calls, fetch } = fakeFetch([{ status: 200, body: { id: 're_1' } }]);
  await resendSender({ apiKey: 'k', fetch, wait: async () => {} })(message);
  assert.ok(calls[0].init.signal instanceof AbortSignal, 'fetch gets a signal');

  const realTimeout = AbortSignal.timeout;
  const asked = [];
  AbortSignal.timeout = (ms) => { asked.push(ms); return realTimeout.call(AbortSignal, 1); };
  try {
    // AbortSignal.timeout's timer doesn't keep Node running, so hold a
    // timer of our own until the abort, or the test can end unfinished.
    const hang = (url, init) => new Promise((resolve, reject) => {
      const keepAlive = setTimeout(() => {}, 5000);
      init.signal.addEventListener('abort', () => { clearTimeout(keepAlive); reject(init.signal.reason); });
    });
    await assert.rejects(resendSender({ apiKey: 'k', fetch: hang, wait: async () => {} })(message), /timed? ?out|timeout/i);
  } finally { AbortSignal.timeout = realTimeout; }
  assert.deepEqual(asked, [20000]);
});

test('a Resend timeout counts as failed and the run carries on', async () => {
  const db = fakeDb({ recipients: people(2) });
  let n = 0;
  const sendEmail = async () => {
    if (n++ === 0) throw new DOMException('The operation was aborted due to timeout', 'TimeoutError');
    return { id: 're_x' };
  };
  const r = await run({ db, sendEmail });
  assert.equal(r.failed, 1);
  assert.equal(r.sent, 1);
  assert.match(r.notes.failures[0].reason, /timeout/i);
});

test('resendSender spaces requests at least 600 ms apart', async () => {
  const { fetch } = fakeFetch([{ status: 200, body: { id: 'a' } }, { status: 200, body: { id: 'b' } }]);
  let clock = 1000;
  const waits = [];
  const send = resendSender({ apiKey: 'k', fetch, now: () => clock, wait: async (ms) => { waits.push(ms); clock += ms; } });
  await send(message);
  clock += 100;
  await send(message);
  assert.deepEqual(waits, [500]);
});
