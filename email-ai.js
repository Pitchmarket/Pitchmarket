// The AI writer for the weekly emails: a subject line and a short intro per
// player, in a "matey banter" voice. Every answer is checked before it is
// used. Any number the AI made up, any link or markup, anything too long or
// any blocked word sends that one player back to the template wording.
//
// No I/O except through the injected `call` (and aiCaller's injected fetch).

import { formatUkTime } from './email-render.js';

export const STYLE_SAMPLE = "Arsenal turned up and so did your portfolio, up 5.8%. You're 2nd in Office now, breathing down Sam's neck. One good weekend and that top spot's yours.";

export const SUBJECT_MAX = 70;
export const INTRO_MAX = 400;
export const INTRO_SENTENCES = 3;

// ---- Allowed figures ----

// The template's number formats (see email-render.js).
function ordinal(n) {
  const tens = n % 100;
  if (tens >= 11 && tens <= 13) return `${n}th`;
  return n + ({ 1: 'st', 2: 'nd', 3: 'rd' }[n % 10] || 'th');
}
const isNum = (n) => typeof n === 'number' && Number.isFinite(n);
const RANK_KEYS = new Set(['rank', 'my_rank']);
// Fields the template prints as a percent (pct, my_pct, chg_week_pct,
// chg_pct, gap). Only these allow a figure with a %.
const isPctKey = (k) => /pct|^gap$|^chg_/.test(k);

// A figure in text: an optional sign, digits with optional thousands commas,
// decimals, a clock's minutes, then a %, an ordinal suffix or am/pm.
const FIGURE = /[+\-−]?\d+(?:,\d{3})*(?:\.\d+)?(?::\d{2})?(?:%|st\b|nd\b|rd\b|th\b|am\b|pm\b)?/gi;

// One form for comparing: no sign, no thousands commas, lower case. A %
// stays, so a bare count never allows the same number as a percent.
function normalise(token) {
  return token.toLowerCase().replace(/^[+\-−]/, '').replace(/,/g, '');
}
const figuresIn = (s) => String(s).match(FIGURE) || [];

// Fields never sent to the AI and never a source of figures.
const isIdKey = (k) => /^(id|user_id|email)$|_id$|email/i.test(k);
const isTimestamp = (s) => /^\d{4}-\d{2}-\d{2}T/.test(s);

// Every figure that could legitimately appear in an email for these facts
// and moments, normalised: each number raw and as the template prints it,
// ordinals for ranks, kick-off times, and figures inside supplied names.
export function allowedFigures(facts, moments) {
  const allowed = new Set();
  const addText = (s) => { for (const t of figuresIn(s)) allowed.add(normalise(t)); };
  const addNumber = (n, key) => {
    const abs = Math.abs(n);
    const forms = [String(abs), abs.toFixed(1), abs.toFixed(2), abs.toLocaleString('en-GB')];
    for (const f of forms) {
      addText(f);
      if (isPctKey(key)) addText(`${f}%`);
    }
    if (RANK_KEYS.has(key) && Number.isInteger(n)) allowed.add(ordinal(n));
  };
  const walk = (value, key) => {
    if (isNum(value)) addNumber(value, key);
    else if (typeof value === 'string') {
      if (key === 'kickoff') {
        const when = formatUkTime(value);
        addText(when);
        addText(when.replace(/(:\d{2})?[ap]m.*/, '')); // the bare hour
      } else if (!isTimestamp(value) && !value.includes('@')) addText(value);
    } else if (Array.isArray(value)) value.forEach((v) => walk(v, key));
    else if (value && typeof value === 'object') {
      for (const [k, v] of Object.entries(value)) if (!isIdKey(k)) walk(v, k);
    }
  };
  walk(facts, '');
  walk(moments, '');
  // The template's own "over the last 7 days" in the away line.
  if ((moments || []).some((m) => m?.kind === 'away')) allowed.add('7');
  return allowed;
}

// ---- Checking one piece of text ----

// Spelled-out numbers. Allowed casual words (one, a couple, first, top,
// double, half) are simply not on this list.
const NUMBER_WORDS = /\b(zero|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|billion|dozen|twice|thrice|triple|treble|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|twentieth)\b/i;

// Swearing, pressure tactics and real money. "bet" alone is a game feature.
const BLOCKED = [
  /\b(fuck\w*|shit\w*|bollocks|bastard\w*|crap|piss\w*|arse|wanker\w*|bloody|damn\w*|bitch\w*|twat\w*)\b/i,
  /\b(sell now|buy now|act fast|act now|hurry|don'?t miss out|last chance)\b/i,
  /\b(cash|real money|quid|pounds|dollars|bet your house)\b/i,
  /[£$€]/,
];

const MARKUP = [
  /[<>]/, // HTML tags (and anything that could open one)
  /https?:|www\.|\b[a-z0-9-]+\.(com|co\.uk|uk|org|net|io)\b/i,
  /\*\*|__|`|\[[^\]]*\]\(|^\s*#{1,6}\s|^\s*[-*]\s/m,
];

// Sentences: groups of . ! ? that end the text or are followed by a space,
// so the point in 5.8 never counts; trailing words without one count once.
function sentenceCount(text) {
  const ends = text.match(/[.!?…]+(?=\s|$)/g) || [];
  const tail = text.replace(/^[\s\S]*[.!?…](?=\s|$)/, '').trim();
  return ends.length + (tail ? 1 : 0);
}

// null when the text can be used, else the reason it can't. `field` is
// 'subject' (one line, 70 characters) or 'intro' (3 sentences, 400).
export function checkText(text, allowed, field = 'intro') {
  const s = String(text);
  if (field === 'subject' ? s.length > SUBJECT_MAX : s.length > INTRO_MAX || sentenceCount(s) > INTRO_SENTENCES) return 'too_long';
  if (MARKUP.some((re) => re.test(s))) return 'markup';
  if (BLOCKED.some((re) => re.test(s))) return 'blocked_word';
  if (NUMBER_WORDS.test(s)) return 'number';
  for (const t of figuresIn(s)) if (!allowed.has(normalise(t))) return 'number';
  return null;
}

// ---- The prompt ----

// Other players' names in the facts (league neighbours, Player of the Week).
// Names reach the AI only through the moments that carry them.
const PERSON_KEYS = new Set(['above', 'below', 'potw']);

// A copy fit to send: no ids, no emails, no timestamps, no own display
// name; kick-offs in the template's own words ('3pm Sat'). With
// `dropPeople`, other players' names are left out too (used for facts).
function forAi(value, key = '', dropPeople = false) {
  if (Array.isArray(value)) return value.map((v) => forAi(v, key, dropPeople)).filter((v) => v !== undefined);
  if (value && typeof value === 'object') {
    const out = {};
    for (const [k, v] of Object.entries(value)) {
      if (isIdKey(k) || k === 'display_name' || k === 'last_seen_at') continue;
      if (dropPeople && PERSON_KEYS.has(k)) continue;
      const clean = forAi(v, k, dropPeople);
      if (clean !== undefined) out[k] = clean;
    }
    return out;
  }
  if (typeof value === 'string') {
    if (value.includes('@')) return undefined;
    if (key === 'kickoff') return formatUkTime(value);
    if (isTimestamp(value)) return undefined;
  }
  return value;
}

export function buildPrompt(kind, items) {
  const preview = kind === 'preview';
  const players = items.map((it) => ({ key: it.key, moments: forAi(it.moments || []), facts: forAi(it.facts || {}, '', true) }));
  return [
    `You write the subject line and a short opening for PitchMarket's ${preview ? 'Thursday preview email (the weekend ahead)' : 'Monday recap email (the week just gone)'}.`,
    'PitchMarket is a free football trading game played with virtual coins. Players buy and sell shares in clubs and compete in leagues with friends.',
    '',
    'Voice: matey banter. Fun, with light rivalry, like a mate in the group chat. Never mocking, and kind to a player who is losing. No swearing. No pressure to buy or sell, no urgency. Nothing about real money: it is a game with virtual coins.',
    'Style sample, for tone only:',
    STYLE_SAMPLE,
    '',
    'Rules for every player:',
    `- "subject": at most ${SUBJECT_MAX} characters, one line.`,
    `- "intro": at most ${INTRO_SENTENCES} sentences and ${INTRO_MAX} characters.`,
    '- Right under your intro, the email lists every item in "moments" as its own line, with its figures. So do not repeat that list. Pick the one most interesting thing and react to it (what it means, a joke, a bit of rivalry), using at most one figure. Leave the rest to the list.',
    '- The subject and the intro must not say the same thing. The subject is a short hook; the intro starts from a different angle.',
    '- Kickabout (the daily mini-game) is a side feature: only mention it when it is the player\'s only news.',
    '- Plain text only: no links, no HTML, no markdown, no emoji.',
    '- Use only the figures given below, written exactly as given (e.g. 5.8%, 2nd, 1,234, 3pm). Never round, add up or work out a new figure. Do not spell numbers out; "one", "a couple", "first", "top", "double" and "half" are fine.',
    '- Only mention clubs, leagues and people named in that player\'s data. Do not greet the player by name.',
    '',
    'Reply with only a JSON array, one object per player, using each player\'s "key" as given:',
    '[{"key": 0, "subject": "...", "intro": "..."}]',
    '',
    'Players:',
    JSON.stringify(players),
  ].join('\n');
}

// ---- Writing a batch ----

// The JSON array in a reply, tolerating code fences and chatter around it.
function parseReply(raw) {
  if (typeof raw !== 'string') return null;
  const fenced = /```(?:json)?\s*([\s\S]*?)```/i.exec(raw);
  const body = fenced ? fenced[1] : raw;
  const start = body.indexOf('[');
  const end = body.lastIndexOf(']');
  if (start < 0 || end <= start) return null;
  try {
    const parsed = JSON.parse(body.slice(start, end + 1));
    return Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

// items: [{key, facts, moments}], keys small and unique within the batch.
// Resolves to a Map from each key to {subject, intro} or {fallback: reason}.
// When the whole batch falls back, the Map's `error` says why.
export async function writeEmails(kind, items, call) {
  const results = new Map();
  if (!items.length) return results;
  const all = (reason, error) => {
    for (const it of items) results.set(it.key, { fallback: reason });
    results.error = error;
    return results;
  };

  let raw;
  try {
    raw = await call(buildPrompt(kind, items));
  } catch (e) {
    return all('ai_down', e?.message || String(e));
  }
  const replies = parseReply(raw);
  if (!replies) return all('bad_json', 'the AI reply was not a JSON array');

  const byKey = new Map();
  for (const r of replies) {
    if (r && typeof r === 'object' && r.key != null && !byKey.has(String(r.key))) byKey.set(String(r.key), r);
  }
  for (const it of items) {
    const r = byKey.get(String(it.key));
    const subject = typeof r?.subject === 'string' ? r.subject.replace(/\s+/g, ' ').trim() : '';
    const intro = typeof r?.intro === 'string' ? r.intro.trim() : '';
    if (!subject || !intro) { results.set(it.key, { fallback: 'missing' }); continue; }
    const allowed = allowedFigures(it.facts, it.moments);
    const reason = checkText(subject, allowed, 'subject') || checkText(intro, allowed, 'intro');
    results.set(it.key, reason ? { fallback: reason } : { subject, intro });
  }
  return results;
}

// ---- The AI call ----
// Endpoints, model defaults, env names and retry rules as update-prices.js.

const isRetryable = (status) => status === 429 || status === 408 || (status >= 500 && status < 600);

function backoffMs(attempt, status, hintedSeconds) {
  if (hintedSeconds) return (hintedSeconds + 1) * 1000;
  const base = (status >= 500 && status < 600) ? 8000 : 5000;
  const grown = Math.min(60000, base * Math.pow(2, attempt));
  return Math.round(grown * (0.75 + Math.random() * 0.5));
}

// A thinking model can put its reasoning first: take the non-thought parts.
function geminiText(data) {
  const parts = data?.candidates?.[0]?.content?.parts || [];
  const textOf = (list) => list.filter((p) => typeof p?.text === 'string').map((p) => p.text).join('');
  return (textOf(parts.filter((p) => !p?.thought)) || textOf(parts)).trim();
}

// (prompt) => Promise<reply text>, throwing when the provider can't answer;
// null when the chosen provider has no key. opts.sleep is for tests.
export function aiCaller(env, fetch, opts = {}) {
  const sleep = opts.sleep || ((ms) => new Promise((r) => setTimeout(r, ms)));
  const provider = String(env.AI_PROVIDER || 'gemini').toLowerCase();
  const retries = parseInt(env.AI_MAX_RETRIES || '4', 10);
  const maxOutput = parseInt(env.AI_MAX_OUTPUT || '0', 10) || 8192;
  const claude = provider === 'claude';
  const key = claude ? env.ANTHROPIC_API_KEY : env.GEMINI_API_KEY;
  if (!key) return null;
  const name = claude ? 'Claude' : 'Gemini';
  const url = claude
    ? 'https://api.anthropic.com/v1/messages'
    : `https://generativelanguage.googleapis.com/v1beta/models/${env.GEMINI_MODEL || 'gemini-3.6-flash'}:generateContent`;
  const headers = claude
    ? { 'content-type': 'application/json', 'x-api-key': key, 'anthropic-version': '2023-06-01' }
    : { 'Content-Type': 'application/json', 'x-goog-api-key': key };
  const body = (prompt, strict) => JSON.stringify(claude
    ? { model: env.CLAUDE_MODEL || 'claude-haiku-4-5-20251001', max_tokens: maxOutput, messages: [{ role: 'user', content: prompt }] }
    : {
      contents: [{ parts: [{ text: prompt }] }],
      generationConfig: {
        maxOutputTokens: maxOutput,
        temperature: 0.8,
        ...(strict ? { responseMimeType: 'application/json', thinkingConfig: { thinkingBudget: 0 } } : {}),
      },
    });

  return async (prompt) => {
    // Gemini first asks for JSON with no thinking; a model that rejects
    // those options (400) gets one plain retry.
    let strict = !claude;
    for (let attempt = 0; attempt <= retries; attempt++) {
      let res;
      try {
        res = await fetch(url, { method: 'POST', headers, body: body(prompt, strict) });
      } catch (e) {
        if (attempt < retries) { await sleep(backoffMs(attempt, 0)); continue; }
        throw new Error(`network error reaching ${name}: ${e.message}`);
      }
      if (res.ok) {
        const data = await res.json();
        const text = claude ? String(data?.content?.find?.((c) => c?.type === 'text')?.text || '').trim() : geminiText(data);
        if (!text) throw new Error(`${name} returned an empty response`);
        return text;
      }
      const errText = (await res.text()).slice(0, 500);
      if (res.status === 400 && strict) { strict = false; continue; }
      if (isRetryable(res.status) && attempt < retries) {
        const hinted = /"retryDelay"\s*:\s*"(\d+)s"/.exec(errText);
        await sleep(backoffMs(attempt, res.status, hinted ? parseInt(hinted[1], 10) : 0));
        continue;
      }
      throw new Error(`${name} HTTP ${res.status}`);
    }
    throw new Error(`${name} failed after all retries`);
  };
}
