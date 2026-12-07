import { test } from 'node:test';
import assert from 'node:assert/strict';
import { allowedFigures, checkText, buildPrompt, writeEmails, aiCaller, STYLE_SAMPLE } from '../email-ai.js';
import { buildMoments } from '../email-moments.js';

// No test here talks to a real AI: every `call` and `fetch` is a stub.

const NOW = new Date('2026-12-07T07:00:00Z');

function facts(over = {}) {
  return {
    user_id: 'u-7f3a9c',
    email: 'sam@example.com',
    display_name: 'Sam',
    last_seen_at: '2026-12-06T10:00:00Z',
    value_now: 2100,
    best_value_before: 2000,
    holdings: [
      { team: 'Arsenal', league: 'Premier League', shares: 10, price: 12.4, price_week_ago: 11.1, chg_week_pct: 11.7, closed: false },
      { team: 'Spurs', league: 'Premier League', shares: 5, price: 8, price_week_ago: 8.5, chg_week_pct: -5.9, closed: false },
    ],
    fixtures: [{ team: 'Arsenal', opponent: 'Chelsea', home: true, kickoff: '2026-12-12T15:00:00Z', competition: 'PL', match_id: 'm-991' }],
    leagues: [{ id: 'lg-55', name: 'Office', members: 6, my_rank: 2, my_pct: 5.8,
      above: { name: 'Sam', pct: 6.4 }, below: { name: 'Ali', pct: 1 }, potw: ['Sam'] }],
    kickabout_won_today: 4,
    ...over,
  };
}

function item(key, over = {}) {
  const f = facts(over);
  return { key, facts: f, moments: buildMoments(f, 'recap', NOW) };
}

const good = (key, extra = {}) => ({
  key,
  subject: 'Arsenal turned up and so did you',
  intro: STYLE_SAMPLE,
  ...extra,
});

test('the style sample passes when 5.8% and 2nd are supplied', () => {
  const it = item(0);
  assert.equal(checkText(STYLE_SAMPLE, allowedFigures(it.facts, it.moments)), null);
});

test('allowedFigures has the template forms and the bare numbers', () => {
  const it = item(0);
  const a = allowedFigures(it.facts, it.moments);
  for (const ok of ['5.8%', '+5.8%', '2nd', '2', '6', '11.7%', '-5.9%', '5.9', '0.6%', '3pm', '2,100', '2100', '12.40']) {
    assert.equal(checkText(`Look: ${ok}.`, a), null, ok);
  }
  for (const bad of ['9%', '3rd', '7.3%', '4pm', '2026', '1st']) {
    assert.equal(checkText(`Look: ${bad}.`, a), 'number', bad);
  }
});

test('no rounding: 5.83 allows 5.83 and 5.8 but not 6', () => {
  const it = item(0, { leagues: [{ name: 'Office', members: 4, my_rank: 3, my_pct: 5.83, above: null, potw: [] }] });
  const a = allowedFigures(it.facts, it.moments);
  assert.equal(checkText('Up 5.83%.', a), null);
  assert.equal(checkText('Up 5.8%.', a), null);
  assert.equal(checkText('Up 6%.', a), 'number');
});

test('spelled-out numbers: "seven" fails, the casual words pass', () => {
  const a = new Set();
  assert.equal(checkText('Seven days of glory.', a), 'number');
  assert.equal(checkText('You came second.', a), 'number');
  assert.equal(checkText('A couple of good results and one big win.', a), null);
  assert.equal(checkText('First place, top spot, double trouble, half the battle.', a), null);
});

test('figures inside supplied names count as supplied', () => {
  const it = item(0, {
    leagues: [{ name: 'Top 5', members: 8, my_rank: 4, my_pct: 1.2, above: { name: 'Sam99', pct: 2 }, potw: [] }],
    achievements: { badges: [{ title: 'Trades: 10', reward: 250 }], weekly_done: 2, weekly_of: 3, coins: 250 },
  });
  const a = allowedFigures(it.facts, it.moments);
  assert.equal(checkText("You're 4th in Top 5, chasing Sam99.", a), null);
  assert.equal(checkText('Nice one on Trades: 10, worth 250 coins.', a), null);
  assert.equal(checkText('Up 9%.', a), 'number');
});

test('limits: subject over 70 characters, intro over 3 sentences or 400 characters', () => {
  const a = new Set();
  assert.equal(checkText('x'.repeat(70), a, 'subject'), null);
  assert.equal(checkText('x'.repeat(71), a, 'subject'), 'too_long');
  assert.equal(checkText('Yes. No? Maybe!', a), null);
  assert.equal(checkText('Yes. No? Maybe! Fine.', a), 'too_long');
  assert.equal(checkText('Wow!!! Really?! Yes...', a), null);
  assert.equal(checkText('y'.repeat(401), a), 'too_long');
});

test('a decimal point is not a sentence end', () => {
  const a = new Set(['5.8%', '6.4%', '1.2%']);
  assert.equal(checkText('Up 5.8%. Sam 6.4%. Ali 1.2%.', a), null);
});

test('markup: HTML, links and markdown', () => {
  const a = new Set();
  for (const t of ['A <b>big</b> week.', 'See http://x.y.', 'See https://x.y.', 'Go to www.example.com now.', 'A **big** week.', 'A [link](x).', '# Big week']) {
    assert.equal(checkText(t, a), 'markup', t);
  }
});

test('blocked words: swearing, pressure, real money; "bet" itself is fine', () => {
  const a = new Set();
  for (const t of ['Sell now before it drops.', 'Hurry up!', 'Act fast.', 'Buy now.', 'Cash in.', 'Real money talk.', 'Worth £5.', 'Worth $5.', "Don't bet your house on it.", 'What the shit.']) {
    assert.equal(checkText(t, a), 'blocked_word', t);
  }
  assert.equal(checkText('Your bet on Arsenal paid off.', a), null);
  assert.equal(checkText('Arsenal and Scunthorpe both scored.', a), null);
});

test('buildPrompt has the voice, sample and JSON shape, and no emails or ids', () => {
  const items = [item(0), item(1, { id: 99, owner_id: 'own-12', note: 'mail me at x@y.z' })];
  const prompt = buildPrompt('recap', items);
  assert.ok(prompt.includes(STYLE_SAMPLE));
  assert.match(prompt, /banter/i);
  assert.match(prompt, /"key"/);
  assert.match(prompt, /"subject"/);
  assert.match(prompt, /"intro"/);
  assert.ok(!prompt.includes('@'), 'no @');
  for (const s of ['u-7f3a9c', 'sam@example.com', 'm-991', 'lg-55', 'own-12', 'user_id', 'match_id', 'owner_id', '"id"', '"email"']) {
    assert.ok(!prompt.includes(s), s);
  }
  // Kick-off times go in the template's own words.
  assert.ok(prompt.includes('3pm Sat'));
  assert.ok(buildPrompt('preview', items).includes('preview'));
});

test('buildPrompt tells the AI not to repeat the list, the subject or Kickabout', () => {
  const prompt = buildPrompt('preview', [item(0)]);
  assert.match(prompt, /do not repeat that list/);
  assert.match(prompt, /subject and the intro must not say the same thing/);
  assert.match(prompt, /Kickabout .* only mention it when it is the player's only news/);
});

test('a good batch of 3 returns 3 results', async () => {
  const items = [item(0), item(1), item(2)];
  const call = async () => JSON.stringify([good(0), good(1), good(2)]);
  const out = await writeEmails('recap', items, call);
  assert.equal(out.size, 3);
  for (const k of [0, 1, 2]) assert.deepEqual(out.get(k), { subject: 'Arsenal turned up and so did you', intro: STYLE_SAMPLE });
});

test('an invented 7.3% sends only that player to the template', async () => {
  const items = [item(0), item(1), item(2)];
  const call = async () => JSON.stringify([good(0), good(1, { intro: 'Up 7.3% this week, nice.' }), good(2)]);
  const out = await writeEmails('recap', items, call);
  assert.deepEqual(out.get(1), { fallback: 'number' });
  assert.equal(out.get(0).intro, STYLE_SAMPLE);
  assert.equal(out.get(2).intro, STYLE_SAMPLE);
});

test('items out of order are matched by key; string keys match too', async () => {
  const items = [item(0), item(1, { leagues: [] }), item(2)];
  const call = async () => '```json\n' + JSON.stringify([
    good(2, { subject: 'Carol' }),
    { key: '1', subject: 'Bob', intro: 'A quiet week, but a couple of good games ahead.' },
    good(0, { subject: 'Alice' }),
  ]) + '\n```';
  const out = await writeEmails('recap', items, call);
  assert.equal(out.get(0).subject, 'Alice');
  assert.equal(out.get(1).subject, 'Bob');
  assert.equal(out.get(2).subject, 'Carol');
});

test('a missing item, or an empty or non-string field, gives missing', async () => {
  const items = [item(0), item(1), item(2), item(3)];
  const call = async () => JSON.stringify([good(0), good(2, { intro: '' }), good(3, { subject: 42 })]);
  const out = await writeEmails('recap', items, call);
  assert.equal(out.get(0).intro, STYLE_SAMPLE);
  assert.deepEqual(out.get(1), { fallback: 'missing' });
  assert.deepEqual(out.get(2), { fallback: 'missing' });
  assert.deepEqual(out.get(3), { fallback: 'missing' });
});

test('a 71-character subject or markup falls back for that player only', async () => {
  const items = [item(0), item(1), item(2)];
  const call = async () => JSON.stringify([good(0, { subject: 'x'.repeat(71) }), good(1, { intro: 'A <b>big</b> one.' }), good(2)]);
  const out = await writeEmails('recap', items, call);
  assert.deepEqual(out.get(0), { fallback: 'too_long' });
  assert.deepEqual(out.get(1), { fallback: 'markup' });
  assert.equal(out.get(2).intro, STYLE_SAMPLE);
});

test('malformed JSON sends the whole batch to the template with bad_json', async () => {
  const items = [item(0), item(1)];
  const out = await writeEmails('recap', items, async () => 'Sure! Here you go: [{"key": 0, "subject": ');
  assert.deepEqual([...out.values()], [{ fallback: 'bad_json' }, { fallback: 'bad_json' }]);
  const notArray = await writeEmails('recap', items, async () => '{"key": 0}');
  assert.deepEqual([...notArray.values()], [{ fallback: 'bad_json' }, { fallback: 'bad_json' }]);
});

test('call throwing gives ai_down for everyone, with the reason kept', async () => {
  const items = [item(0), item(1)];
  const out = await writeEmails('recap', items, async () => { throw new Error('Gemini HTTP 503'); });
  assert.deepEqual([...out.keys()], [0, 1]);
  assert.deepEqual([...out.values()], [{ fallback: 'ai_down' }, { fallback: 'ai_down' }]);
  assert.match(out.error, /503/);
});

test('an empty batch makes no call', async () => {
  let called = false;
  const out = await writeEmails('recap', [], async () => { called = true; return '[]'; });
  assert.equal(out.size, 0);
  assert.equal(called, false);
});

test('aiCaller returns null without a key for the chosen provider', () => {
  const fetch = async () => { throw new Error('should not be called'); };
  assert.equal(aiCaller({}, fetch), null);
  assert.equal(aiCaller({ AI_PROVIDER: 'gemini', ANTHROPIC_API_KEY: 'k' }, fetch), null);
  assert.equal(aiCaller({ AI_PROVIDER: 'claude', GEMINI_API_KEY: 'k' }, fetch), null);
  assert.equal(typeof aiCaller({ GEMINI_API_KEY: 'k' }, fetch), 'function');
  assert.equal(typeof aiCaller({ AI_PROVIDER: 'Claude', ANTHROPIC_API_KEY: 'k' }, fetch), 'function');
});

const response = (status, body) => ({
  ok: status >= 200 && status < 300,
  status,
  json: async () => body,
  text: async () => JSON.stringify(body),
});

test('Gemini caller: retries a 503, skips thought parts, returns the text', async () => {
  const seen = [];
  const fetch = async (url, init) => {
    seen.push({ url, init });
    if (seen.length === 1) return response(503, { error: 'busy' });
    return response(200, { candidates: [{ content: { parts: [{ thought: true, text: 'thinking' }, { text: '[]' }] } }] });
  };
  const call = aiCaller({ GEMINI_API_KEY: 'gk', GEMINI_MODEL: 'some-model' }, fetch, { sleep: async () => {} });
  assert.equal(await call('hello'), '[]');
  assert.equal(seen.length, 2);
  assert.equal(seen[1].url, 'https://generativelanguage.googleapis.com/v1beta/models/some-model:generateContent');
  assert.equal(seen[1].init.headers['x-goog-api-key'], 'gk');
  assert.equal(JSON.parse(seen[1].init.body).contents[0].parts[0].text, 'hello');
});

test('Claude caller: posts the prompt and throws on a 401', async () => {
  const seen = [];
  const ok = async (url, init) => { seen.push({ url, init }); return response(200, { content: [{ type: 'text', text: '[]' }] }); };
  const call = aiCaller({ AI_PROVIDER: 'claude', ANTHROPIC_API_KEY: 'ck' }, ok, { sleep: async () => {} });
  assert.equal(await call('hello'), '[]');
  assert.equal(seen[0].url, 'https://api.anthropic.com/v1/messages');
  assert.equal(seen[0].init.headers['x-api-key'], 'ck');
  assert.equal(JSON.parse(seen[0].init.body).messages[0].content, 'hello');

  const denied = aiCaller({ AI_PROVIDER: 'claude', ANTHROPIC_API_KEY: 'ck' }, async () => response(401, { error: 'no' }), { sleep: async () => {} });
  await assert.rejects(denied('hello'), /401/);
});

test('a caller that keeps getting 429 gives up after its retries', async () => {
  let n = 0;
  const call = aiCaller({ GEMINI_API_KEY: 'gk', AI_MAX_RETRIES: '2' }, async () => { n++; return response(429, {}); }, { sleep: async () => {} });
  await assert.rejects(call('hello'), /429/);
  assert.equal(n, 3);
});

test('a bare count never allows the same number as a percent', () => {
  // shares 10, kickabout 4, a 6-member league: none of them is a percent.
  const it = item(0, { kickabout_won_today: 4 });
  const a = allowedFigures(it.facts, it.moments);
  assert.equal(checkText('Spurs up 10%.', a), 'number');
  assert.equal(checkText('Up 4% this week.', a), 'number');
  assert.equal(checkText('Up 6% in Office.', a), 'number');
  // The bare counts themselves still pass, and so do real percents.
  assert.equal(checkText('10 shares, 6 players, 4 wins.', a), null);
  assert.equal(checkText('Up 5.8%, Spurs down 5.9%, 0.6% behind.', a), null);
});

test('other players named only in the facts never reach the AI', () => {
  // Tied with Zed above (no rival moment), Quentin below, Xavi Player of the Week.
  const f = facts({ leagues: [{ name: 'Office', members: 6, my_rank: 2, my_pct: 5.8,
    above: { name: 'Zed', pct: 5.8 }, below: { name: 'Quentin', pct: 1 }, potw: ['Xavi'] }] });
  const ms = buildMoments(f, 'recap', NOW);
  assert.ok(!ms.some((m) => m.kind === 'rival'));
  const prompt = buildPrompt('recap', [{ key: 0, facts: f, moments: ms }]);
  for (const name of ['Zed', 'Quentin', 'Xavi']) assert.ok(!prompt.includes(name), name);
  assert.ok(prompt.includes('Office'));
  // A name a moment carries still goes.
  const rival = item(1);
  assert.ok(rival.moments.some((m) => m.kind === 'rival' && m.name === 'Sam'));
  assert.ok(buildPrompt('recap', [rival]).includes('"name":"Sam"'));
});
