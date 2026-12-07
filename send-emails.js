// send-emails.js
//
// Run by GitHub Actions (.github/workflows/send-emails.yml). Sends the
// weekly emails through Resend:
//   recap    Monday 07:00-21:00 UK time
//   preview  Thursday 18:00-midnight UK time, with a catch-up on Friday
//            07:00-14:00
// The workflow runs it every hour; runs outside those windows do nothing.
//
// Each run asks the database who opted in and hasn't had this week's email
// yet (most recent visitors first), works out each player's moments from
// their facts, and sends only to players with something worth saying. It
// keeps `reserve` of Resend's daily limit free for password resets; anyone
// past the limit is skipped for the day: a later run that day has no more
// room, so a missed recap waits for next week, while a missed Thursday
// preview goes in the Friday catch-up. Every send is recorded in email_log,
// and each run's counts in email_runs (shown in admin), except a run with
// nothing to do, which keeps no row. The admin kill switch (site_settings
// `emails`.enabled) stops everything except test sends.
//
// Usage:
//   node send-emails.js recap|preview            only inside the send window
//   node send-emails.js recap --force            ignore the send window
//   node send-emails.js recap --test you@x.com   one "[Test]" email to that
//       player, whatever the time or the kill switch; not logged as sent
//   node send-emails.js recap --no-ai            template wording only
//
// The subject and opening lines are written by an AI (email-ai.js), checked,
// and replaced by the template's wording whenever the AI is off, down or
// its answer fails a check. Players go to the AI in batches of up to 15,
// keyed by their place in the batch: never an id or an email address.
// Before each recap, the player's achievements are brought up to date.
//
// Required environment variables (GitHub Secrets):
//   SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY  same as the price updater
//   RESEND_API_KEY     Resend API key with sending access
//   EMAIL_LINK_SECRET  signs unsubscribe links; must match the email-link
//                      Edge Function's secret
// Optional, as update-prices.js: AI_PROVIDER (gemini, the default, or
// claude), GEMINI_API_KEY, GEMINI_MODEL, ANTHROPIC_API_KEY. Without the
// chosen provider's key every email uses the template wording.
//
// The log (public on GitHub Actions) shows counts only: no email addresses
// and no player ids. Per-player details go in email_runs.notes, which only
// admin can read.

import { createClient } from '@supabase/supabase-js';
import { buildMoments, worthSending } from './email-moments.js';
import { renderEmail } from './email-render.js';
import { writeEmails, aiCaller } from './email-ai.js';
import { signToken } from './supabase/functions/email-link/email-token.js';

const FROM = 'PitchMarket <no-reply@pitchmarketgame.com>';
const REPLY_TO = 'support@pitchmarketgame.com';
const SITE_URL = 'https://pitchmarketgame.com';
const SETTINGS_URL = `${SITE_URL}/#email-settings`;
const RESEND_URL = 'https://api.resend.com/emails';
const RESEND_TIMEOUT_MS = 20000;
const RESEND_GAP_MS = 600;
const RETRY_429_MS = 2000;
const AI_BATCH = 15;
const AI_GAP_MS = 4000;
const AI_TIMEOUT_MS = 45000;
const DEFAULT_SETTINGS = { enabled: false, daily_limit: 100, reserve: 20, news: '' };

// UK weekday + hours (from-to, both included) for each kind. Recap: Monday
// 07:00-20:59. Preview: Thursday 18:00-23:59 and Friday 07:00-13:59.
const WINDOWS = {
  recap: [{ weekday: 'Mon', from: 7, to: 20 }],
  preview: [{ weekday: 'Thu', from: 18, to: 23 }, { weekday: 'Fri', from: 7, to: 13 }],
};
const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

const ukFormat = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/London', weekday: 'short', hour: 'numeric', hourCycle: 'h23',
  year: 'numeric', month: 'numeric', day: 'numeric',
});

function ukParts(now) {
  const p = Object.fromEntries(ukFormat.formatToParts(now).map((x) => [x.type, x.value]));
  return { weekday: p.weekday, hour: Number(p.hour), year: Number(p.year), month: Number(p.month), day: Number(p.day) };
}

export function inSendWindow(kind, now) {
  const w = WINDOWS[kind];
  if (!w) return false;
  const { weekday, hour } = ukParts(now);
  return w.some((r) => weekday === r.weekday && hour >= r.from && hour <= r.to);
}

// The UK Monday of now's week, as 'YYYY-MM-DD'.
export function ukWeekStart(now) {
  const { weekday, year, month, day } = ukParts(now);
  const monday = new Date(Date.UTC(year, month - 1, day - WEEKDAYS.indexOf(weekday)));
  return monday.toISOString().slice(0, 10);
}

// A whole number from an admin setting, or the default if it isn't one.
function wholeNumber(value, fallback) {
  const n = value === null || value === '' ? NaN : Number(value);
  return Number.isFinite(n) ? Math.trunc(n) : fallback;
}

export function sendBudget({ dailyLimit, reserve, sentToday }) {
  const limit = wholeNumber(dailyLimit, DEFAULT_SETTINGS.daily_limit);
  const keep = wholeNumber(reserve, DEFAULT_SETTINGS.reserve);
  return Math.max(0, limit - keep - (Number(sentToday) || 0));
}

// A short reason for the notes and the log, with any email address removed.
function reasonOf(err) {
  const text = String(err?.message ?? err ?? 'Unknown error').replace(/[^\s<>"'(),;:]+@[^\s<>"'(),;:]+/g, '[address]');
  return text.length > 200 ? `${text.slice(0, 197)}...` : text;
}

async function buildMessage({ kind, user, facts, moments, news, ai, secret, supabaseUrl, test }) {
  const token = await signToken({ u: user.user_id, k: kind }, secret);
  // The link in the email opens a box on the site, which POSTs to the
  // email-link function. The header goes straight to the function: mail
  // apps' one-click unsubscribe POSTs to it.
  const oneClick = `${supabaseUrl.replace(/\/+$/, '')}/functions/v1/email-link?t=${token}`;
  const unsubscribe = `${SITE_URL}/#unsubscribe=${token}`;
  const { subject, html, text } = renderEmail({
    kind, facts, moments, news, ai,
    links: { site: SITE_URL, unsubscribe, settings: SETTINGS_URL },
  });
  return {
    from: FROM,
    reply_to: REPLY_TO,
    to: user.email,
    subject: test ? `[Test] ${subject}` : subject,
    html,
    text,
    headers: {
      'List-Unsubscribe': `<${oneClick}>, <mailto:${REPLY_TO}?subject=unsubscribe>`,
      'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
    },
  };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const LOG_TRIES = 3;
const LOG_BACKOFF_MS = 1000;

// db.logSent, tried up to 3 times (waiting 1 s, then 2 s) before giving up.
async function logSentWithRetry(db, wait, args) {
  for (let attempt = 1; ; attempt++) {
    try {
      return await db.logSent(...args);
    } catch (err) {
      if (attempt >= LOG_TRIES) throw err;
      await wait(LOG_BACKOFF_MS * attempt);
    }
  }
}

// A missing function (the SQL not run yet): PostgREST's PGRST202, or
// Postgres's 42883.
const isMissingFunction = (err) => err?.code === 'PGRST202' || err?.code === '42883';

// One run of the job. db wraps the database (see makeDb), sendEmail sends
// one message and returns { id }, ai is the AI caller (see aiCaller) or null
// for template wording, as is noAi. Returns { sent, skipped, failed, notes },
// also saved with db.finishRun, except when switched off (no run row) or
// when a scheduled run had nothing to do (its row is dropped).
export async function runSend({ kind, now = new Date(), db, sendEmail, secret, testTo, ai = null, noAi = false, log = console.log, supabaseUrl = process.env.SUPABASE_URL, wait = sleep }) {
  const summary = { sent: 0, skipped: 0, failed: 0, notes: {} };
  const { notes } = summary;
  const fail = (userId, err) => {
    summary.failed++;
    const reason = reasonOf(err);
    (notes.failures ||= []).push({ user: userId, reason });
    log(`Failed (${summary.failed} so far): ${reason.replace(/[0-9a-f]{8}-[0-9a-f-]{27}/gi, '[id]')}`);
  };

  const settings = { ...DEFAULT_SETTINGS, ...(await db.settings() || {}) };
  // Switched off: nothing sent and no run recorded (the default until the
  // organiser turns emails on). Test sends ignore the switch.
  if (!testTo && settings.enabled !== true) {
    notes.disabled = 'Emails are switched off in admin';
    log('Emails are switched off in admin.');
    return summary;
  }
  const runId = await db.startRun(kind);
  const news = typeof settings.news === 'string' ? settings.news : '';
  const weekStart = ukWeekStart(now);
  // Set to null for the rest of the run once the AI is down, so one outage
  // costs one batch's retries, not every batch's.
  let call = noAi ? null : ai;
  let offReason = 'ai_off';
  notes.ai_written = 0;
  notes.ai_fallback = 0;
  notes.ai_fallback_reasons = {};
  notes.achievements_refresh_failed = 0;

  // A recap player's achievements, brought up to date before their facts.
  // A failure only costs the box its newest entries: count it and go on.
  const refresh = async (userId) => {
    if (kind !== 'recap') return;
    try {
      await db.sweep(userId, now);
    } catch (err) {
      if (!isMissingFunction(err)) notes.achievements_refresh_failed++;
    }
  };
  // The player's facts and moments, or null when there's nothing to say.
  const prepare = async (user) => {
    await refresh(user.user_id);
    const facts = await db.facts(user.user_id, kind);
    const moments = buildMoments(facts, kind, now);
    return worthSending(moments) ? { user, facts, moments } : null;
  };
  // The AI's wording for each player, in order: { subject, intro }, or
  // { fallback: reason } for the template's wording. Waits AI_GAP_MS between calls to stay under the
  // provider's per-minute limit.
  let aiCalls = 0;
  const wordingFor = async (batch) => {
    let results;
    if (!call) {
      results = new Map(batch.map((_, key) => [key, { fallback: offReason }]));
    } else {
      if (aiCalls++ > 0) await wait(AI_GAP_MS);
      const items = batch.map(({ facts, moments }, key) => ({ key, facts, moments }));
      try {
        results = await writeEmails(kind, items, call);
      } catch (err) {
        results = new Map(items.map(({ key }) => [key, { fallback: 'ai_down' }]));
        results.error = err?.message || String(err);
      }
      if (results.error) {
        const reason = results.get(0)?.fallback;
        (notes.ai_errors ||= []).push(reasonOf(results.error));
        log(`AI wording unavailable for a batch of ${batch.length} (${reason}); using the template.`);
        if (reason === 'ai_down') {
          call = null;
          offReason = 'ai_down';
          log('The AI is down: the rest of this run uses the template.');
        }
      }
    }
    return batch.map((_, key) => {
      const r = results.get(key);
      return r?.subject ? r : { fallback: r?.fallback || 'missing' };
    });
  };
  // Counts an email that has gone, by how its words were written.
  const countWording = (wording) => {
    if (wording.subject) {
      notes.ai_written++;
    } else {
      notes.ai_fallback++;
      notes.ai_fallback_reasons[wording.fallback] = (notes.ai_fallback_reasons[wording.fallback] || 0) + 1;
    }
  };
  const aiOf = (wording) => (wording.subject ? { subject: wording.subject, intro: wording.intro } : null);

  if (testTo) {
    notes.test = true;
    const user = await db.userByEmail(testTo);
    if (!user) {
      fail(null, new Error('No player has that email address'));
    } else {
      try {
        await refresh(user.user_id);
        const facts = await db.facts(user.user_id, kind);
        const moments = buildMoments(facts, kind, now);
        const [wording] = await wordingFor([{ user, facts, moments }]);
        const msg = await buildMessage({ kind, user, facts, moments, news, ai: aiOf(wording), secret, supabaseUrl, test: true });
        await sendEmail(msg);
        summary.sent++;
        countWording(wording);
        log('Test sent.');
      } catch (err) {
        fail(user.user_id, err);
      }
    }
  } else {
    const sentToday = await db.sentToday();
    let budget = sendBudget({ dailyLimit: settings.daily_limit, reserve: settings.reserve, sentToday });
    const recipients = await db.recipients(kind, weekStart);
    log(`${recipients.length} player(s) to consider for the ${kind} of ${weekStart}; room for ${budget} today (${sentToday} already sent).`);
    if (recipients.length === 0) log(`Nothing to send: no player is left to email for the ${kind} of ${weekStart}.`);
    notes.nothing = 0;
    notes.limit = 0;
    let next = 0;
    sending: while (next < recipients.length) {
      if (budget <= 0) {
        const rest = recipients.length - next;
        summary.skipped += rest;
        notes.limit += rest;
        break;
      }
      // Gather up to AI_BATCH players worth sending, no more than the
      // budget has room for, so the AI only writes emails that will go.
      const batch = [];
      while (next < recipients.length && batch.length < Math.min(AI_BATCH, budget)) {
        const user = recipients[next++];
        try {
          const ready = await prepare(user);
          if (ready) batch.push(ready);
          else { summary.skipped++; notes.nothing++; }
        } catch (err) {
          fail(user.user_id, err);
        }
      }
      if (!batch.length) continue;
      const wordings = await wordingFor(batch);

      for (const [i, { user, facts, moments }] of batch.entries()) {
        let resendId;
        try {
          const msg = await buildMessage({ kind, user, facts, moments, news, ai: aiOf(wordings[i]), secret, supabaseUrl });
          ({ id: resendId } = await sendEmail(msg));
          budget--;
        } catch (err) {
          fail(user.user_id, err);
          continue;
        }
        // The email has gone. Without its log row the next run in the window
        // would send it again, so if logging keeps failing, stop sending.
        let logged;
        try {
          logged = await logSentWithRetry(db, wait, [user.user_id, kind, weekStart, resendId ?? null]);
        } catch (err) {
          fail(user.user_id, new Error(`Sent but not logged: ${reasonOf(err)}`));
          const rest = (batch.length - i - 1) + (recipients.length - next);
          summary.skipped += rest;
          notes.stopped = rest;
          log(`Stopped: could not record a sent email, so ${rest} player(s) left unsent to avoid sending twice.`);
          break sending;
        }
        if (logged) {
          summary.sent++;
          countWording(wordings[i]);
        } else {
          // Another run logged it first: it isn't this run's send.
          notes.already_sent = (notes.already_sent || 0) + 1;
          log('Already logged by another run; not counted.');
        }
      }
    }
    if (recipients.length && !summary.sent && !summary.failed && !notes.limit && !notes.already_sent) {
      log('Nothing new to send: everyone due has had it or has nothing to say.');
    }
  }

  // A scheduled run where nothing happened (everyone due has had it or has
  // nothing to say) keeps no row, so the hourly runs don't push the real
  // sends out of admin's last 10. A crash leaves its row unfinished.
  const quiet = !testTo && summary.sent === 0 && summary.failed === 0 && !notes.limit
    && !notes.already_sent && !notes.achievements_refresh_failed;
  if (quiet) {
    await db.dropRun(runId);
    return summary;
  }
  await db.finishRun(runId, summary);
  return summary;
}

// sendEmail for runSend: POST to Resend, at most one request every 600 ms,
// each given 20 s (a timeout throws, so it counts as failed). A non-2xx
// answer throws; a 429 waits (Retry-After, else 2 s) and tries once more.
export function resendSender({ apiKey, fetch = globalThis.fetch, wait = sleep, now = Date.now, gapMs = RESEND_GAP_MS }) {
  let last = -Infinity;
  const post = async (body) => {
    const due = last + gapMs - now();
    if (due > 0) await wait(due);
    last = now();
    return fetch(RESEND_URL, {
      method: 'POST',
      headers: { Authorization: `Bearer ${apiKey}`, 'Content-Type': 'application/json' },
      body,
      signal: AbortSignal.timeout(RESEND_TIMEOUT_MS),
    });
  };
  const errorOf = async (res) => {
    let detail = '';
    try { const j = await res.json(); detail = j?.message || j?.name || ''; } catch { /* no body */ }
    return new Error(`Resend ${res.status}${detail ? `: ${detail}` : ''}`);
  };
  return async ({ from, reply_to, to, subject, html, text, headers }) => {
    const body = JSON.stringify({ from, reply_to, to: [to], subject, html, text, headers });
    let res = await post(body);
    if (res.status === 429) {
      const after = Number(res.headers?.get?.('retry-after'));
      await wait(Number.isFinite(after) && after > 0 ? after * 1000 : RETRY_429_MS);
      res = await post(body);
    }
    if (!res.ok) throw await errorOf(res);
    const data = await res.json();
    return { id: data?.id ?? null };
  };
}

// fetch for aiCaller with a timeout on every request, so an AI that never
// answers counts as down instead of hanging the run. A timeout throws,
// which aiCaller treats as a network error. `timeout` is for tests.
export function timedFetch(fetch, ms = AI_TIMEOUT_MS, timeout = (t) => AbortSignal.timeout(t)) {
  return (url, init = {}) => fetch(url, { ...init, signal: timeout(ms) });
}

// The database calls runSend needs, on a service-role client.
function makeDb(supabase) {
  const rpc = async (name, args) => {
    const { data, error } = await supabase.rpc(name, args);
    if (error) throw Object.assign(new Error(`${name}: ${error.message}`), { code: error.code });
    return data;
  };
  return {
    async settings() {
      const { data, error } = await supabase.from('site_settings').select('value').eq('key', 'emails').maybeSingle();
      if (error) throw new Error(`site_settings: ${error.message}`);
      return data?.value ?? null;
    },
    recipients: async (kind, weekStart) => (await rpc('email_recipients', { p_kind: kind, p_week_start: weekStart })) || [],
    sweep: (userId, now) => rpc('sweep_achievements_one', { p_user: userId, p_now: now.toISOString() }),
    facts: (userId, kind) => rpc('email_facts', { p_user: userId, p_kind: kind }),
    logSent: async (userId, kind, weekStart, resendId) =>
      (await rpc('email_log_sent', { p_user: userId, p_kind: kind, p_week_start: weekStart, p_resend_id: resendId })) === true,
    sentToday: async () => Number(await rpc('email_sent_today')) || 0,
    userByEmail: async (email) => ((await rpc('email_user_by_email', { p_email: email })) || [])[0] ?? null,
    async startRun(kind) {
      const { data, error } = await supabase.from('email_runs').insert({ kind }).select('id').single();
      if (error) throw new Error(`email_runs: ${error.message}`);
      return data.id;
    },
    async dropRun(id) {
      const { error } = await supabase.from('email_runs').delete().eq('id', id);
      if (error) throw new Error(`email_runs: ${error.message}`);
    },
    async finishRun(id, { sent, skipped, failed, notes }) {
      const { error } = await supabase.from('email_runs')
        .update({ finished_at: new Date().toISOString(), sent, skipped, failed, notes })
        .eq('id', id);
      if (error) throw new Error(`email_runs: ${error.message}`);
    },
  };
}

function parseArgs(argv) {
  const args = { kind: null, test: null, force: false, noAi: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--force') args.force = true;
    else if (a === '--no-ai') args.noAi = true;
    else if (a === '--test') args.test = argv[++i] || '';
    else if (!args.kind) args.kind = a;
    else return null;
  }
  return args;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (!args || !WINDOWS[args.kind] || args.test === '') {
    console.error('Usage: node send-emails.js recap|preview [--force] [--no-ai] [--test <email>]');
    process.exit(1);
  }
  const { kind, test, force, noAi } = args;
  const now = new Date();
  if (!test && !force && !inSendWindow(kind, now)) {
    console.log(`Outside the send window for the ${kind}. Nothing to do.`);
    return;
  }

  const { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, RESEND_API_KEY, EMAIL_LINK_SECRET } = process.env;
  const requireEnv = (vars) => {
    const missing = Object.entries(vars).filter(([, v]) => !v).map(([k]) => k);
    if (!missing.length) return;
    console.error(`Missing ${missing.join(', ')} (GitHub Secrets). Nothing sent.`);
    if (missing.includes('EMAIL_LINK_SECRET')) {
      console.error('EMAIL_LINK_SECRET signs the unsubscribe links: use the same value as the email-link function. See docs/email-setup.md.');
    }
    process.exit(1);
  };
  // A test send needs everything up front. A scheduled run first checks the
  // kill switch, so it stays quiet (no error, no run row) while emails are
  // off and before the Resend key and link secret have been added.
  requireEnv(test
    ? { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, RESEND_API_KEY, EMAIL_LINK_SECRET }
    : { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY });
  const db = makeDb(createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY));
  if (!test && (await db.settings())?.enabled !== true) {
    console.log('Emails are switched off in admin.');
    return;
  }
  requireEnv({ RESEND_API_KEY, EMAIL_LINK_SECRET });

  const summary = await runSend({
    kind, now, db,
    sendEmail: resendSender({ apiKey: RESEND_API_KEY }),
    secret: EMAIL_LINK_SECRET, testTo: test, supabaseUrl: SUPABASE_URL,
    ai: noAi ? null : aiCaller(process.env, timedFetch(fetch)), noAi,
  });
  const { sent, skipped, failed, notes } = summary;
  const extra = [
    notes.nothing ? `${notes.nothing} with nothing to say` : '',
    notes.limit ? `${notes.limit} over the daily limit` : '',
    notes.already_sent ? `${notes.already_sent} already logged` : '',
    notes.achievements_refresh_failed ? `${notes.achievements_refresh_failed} achievement refresh(es) failed` : '',
  ].filter(Boolean).join(', ');
  const reasons = Object.entries(notes.ai_fallback_reasons || {}).map(([r, n]) => `${r} ${n}`).join(', ');
  const wording = `${notes.ai_written || 0} with AI wording, ${notes.ai_fallback || 0} plain${reasons ? ` (${reasons})` : ''}`;
  console.log(`Done (${test ? 'test ' : ''}${kind}): ${sent} sent, ${skipped} skipped, ${failed} failed${extra ? ` (${extra})` : ''}; ${wording}.`);
  if (test && sent === 0) process.exit(1);
}

// Only run when called directly, so tests can import the functions above.
if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((err) => { console.error('Sending failed:', reasonOf(err)); process.exit(1); });
}
