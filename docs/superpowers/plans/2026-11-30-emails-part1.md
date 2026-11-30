# Emails, part 1: weekly recap and preview — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Players who say yes get a Monday recap (≈07:00 UK) and a Thursday preview (≈18:00 UK), each built from their own "moments" with plain template wording, a preview of their shares, lock times, one-click unsubscribe and email settings on the site.

**Architecture:** The database stores consent (`email_prefs`), a send log and run reports, and builds each player's facts as JSON (`email_facts`). A Node script run by GitHub Actions turns facts into moments (`email-moments.js`), renders them (`email-render.js`) and sends through Resend's API. A Supabase Edge Function (`email-link`) handles unsubscribe links, verifying an HMAC token made by the shared `email-token.js`. The site asks for consent and has email settings; admin gets an Emails tab.

**Tech Stack:** Supabase Postgres (plpgsql), Node 22 (`node:test`, global `fetch`, WebCrypto), Deno Edge Function, GitHub Actions, Resend REST API, vanilla JS in `index.html` / `admin.html`, Playwright browser tests.

**Spec:** `docs/superpowers/specs/2026-11-28-emails-design.md`. This plan is **part 1** of the spec's suggested split ("setup doc, consent, settings, sending, unsubscribe and the two weekly emails with templates"). Part 2 (AI writing, learning, click tracking) and part 3 (win chances, price alerts, last chance, plan extras, bounces) are separate plans.

## Global Constraints

- Two weekly emails only: **Monday recap** ("around 07:00 UK time") and **Thursday preview** ("around 18:00 UK time"). All times UK (`Europe/London`), across clock changes.
- Weekly emails need a **yes**: a one-time banner for existing players ("Get your Monday recap and Thursday preview by email?" Yes / No thanks; no answer = no emails) and an **unticked** checkbox on sign-up. Toggles per type in email settings. Every email has a one-click unsubscribe link plus `List-Unsubscribe` and `List-Unsubscribe-Post: List-Unsubscribe=One-Click` headers.
- **Every number in an email comes from the database.** Part 1 has no AI.
- A player with no moments worth sending gets **no email** that week.
- Resend free plan: **100 a day**. Keep **20 a day in reserve** for password resets; skipped recaps are **dropped, not carried over**; admin warns when opted-in players pass **80**. Limits are settings.
- Admin **kill switch** (`site_settings` key `emails`) stops all of these emails at once. It starts **off**.
- Sender: `PitchMarket <no-reply@pitchmarketgame.com>`; replies go to `support@pitchmarketgame.com`. Site URL `https://pitchmarketgame.com`.
- Email addresses never leave the database except to Resend. Unsubscribe links carry a signed token, never a plain user id.
- SQL in a new `supabase-emails-1.sql` (safe to run twice, one transaction) **and** identically in `supabase-schema.sql`. Every new function: `security definer`, `set search_path = public`, `revoke execute … from public, anon, authenticated`, then grants only where stated. Admin checks use `is_admin()`.
- The site and admin must keep working if this is merged before `supabase-emails-1.sql` is run (missing RPCs/columns → the email UI hides itself quietly).
- Escape all player text (display names, league names) in emails and pages.
- Commit messages end with:
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`
  `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`
- Tests: `PGHOST=/var/tmp/pmpg PGPORT=5433 tests/run-sql-tests.sh`; `node --test tests/*.test.mjs`; browser tests with `python3 -m http.server 8765 --bind 127.0.0.1` then `node tests/browser/<name>.mjs` (prints `ok`).

## Review Focus

1. **Sent twice:** both cron runs pass the UK-time gate, or a run is re-run → each player gets at most one recap per week and one preview per week. Pinned in Tasks 1 and 3.
2. **Clock change:** in summer (BST) the 06:00 UTC run is 07:00 UK and must send; in winter the 07:00 UTC run must. A run outside the window sends nothing. Pinned in Task 3.
3. **Forged unsubscribe:** a tampered or made-up token must not change anyone's settings. Pinned in Task 2 (token) and Task 4 (function).
4. **Before the season starts** (no snapshots, no closed matchweeks), the recap still works from holdings and price history, with no league section and no crash. Pinned in Task 1 (facts) and Task 2 (moments).
5. **Daily limit:** with 100/day and 20 reserved, a run that would pass 80 sends to the most recently active players first and records the rest as skipped. Pinned in Task 3.

---

### Task 1: Database: consent, facts, send log

**Files:**
- Create: `supabase-emails-1.sql`
- Modify: `supabase-schema.sql` (fold in identically; extend `handle_new_user` ~line 835)
- Test: `tests/sql/emails.test.sql`, `tests/sql/emails-upgrade.test.sql`

**Interfaces — produces:**
- Table `email_prefs(user_id uuid pk → auth.users on delete cascade, recap boolean not null default false, preview boolean not null default false, answered_at timestamptz, updated_at timestamptz not null default now())`. RLS on, no policies.
- `profiles.last_seen_at timestamptz` (new column).
- Table `email_log(id bigserial pk, user_id uuid → auth.users on delete cascade, kind text check in ('recap','preview'), week_start date not null, sent_at timestamptz not null default now(), resend_id text, unique (user_id, kind, week_start))`. `week_start` = the UK Monday of the send's week.
- Table `email_runs(id bigserial pk, kind text, started_at timestamptz default now(), finished_at timestamptz, sent int default 0, skipped int default 0, failed int default 0, notes jsonb default '{}')`.
- `site_settings` row `emails` inserted only if missing: `{"enabled": false, "daily_limit": 100, "reserve": 20, "news": ""}`.
- Player functions (granted to `authenticated`):
  - `my_email_prefs() returns jsonb` → `{"recap": bool, "preview": bool, "answered": bool}` (defaults false/false/false with no row).
  - `set_email_prefs(p_recap boolean, p_preview boolean) returns void` → upsert, `answered_at = coalesce(answered_at, now())`, `updated_at = now()`. Raises `'Sign in required'` when `auth.uid()` is null.
  - `touch_last_seen() returns void` → sets `profiles.last_seen_at = now()` only if null or older than 1 hour.
- `handle_new_user()`: when `new.raw_user_meta_data ? 'weekly_emails'`, also inserts `email_prefs` with recap = preview = `(raw_user_meta_data->>'weekly_emails')::boolean`, `answered_at = now()`.
- Service-role functions (granted to `service_role` only):
  - `email_recipients(p_kind text, p_week_start date) returns table(user_id uuid, email text, display_name text, last_seen_at timestamptz)` — players whose pref for `p_kind` is true, with an email, with no `email_log` row for `(user, p_kind, p_week_start)`, ordered by `last_seen_at desc nulls last`.
  - `email_facts(p_user uuid, p_kind text) returns jsonb` — exact shape below.
  - `email_log_sent(p_user uuid, p_kind text, p_week_start date, p_resend_id text) returns boolean` — inserts; returns false (no error) on the unique conflict.
  - `email_sent_today() returns integer` — `email_log` rows with `sent_at` on today's UK date.
  - `email_unsubscribe(p_user uuid, p_kind text) returns void` — `p_kind` in `('recap','preview','all')`; sets those prefs false (creating the row, answered).
- Admin function (granted to `authenticated`, `is_admin()` check, `'Not authorized'`): `admin_email_overview() returns jsonb` → `{"recap_yes": int, "preview_yes": int, "answered": int, "players": int, "sent_today": int, "runs": [last 10 email_runs rows, newest first]}`.

`email_facts` shape (times are ISO strings; money and prices rounded to 2 decimals; percentages rounded to 1):

```json
{
  "display_name": "Jake",
  "last_seen_at": "2026-11-20T10:00:00Z",
  "value_now": 2310.40,
  "holdings": [
    { "team": "Chelsea", "league": "epl", "shares": 10, "price": 12.40,
      "price_week_ago": 11.10, "chg_week_pct": 11.7, "closed": false }
  ],
  "fixtures": [
    { "team": "Chelsea", "opponent": "Brighton", "home": true,
      "kickoff": "2026-12-05T15:00:00Z", "competition": "PL" }
  ],
  "leagues": [
    { "name": "Sunday League Legends", "members": 6, "week_end": "2026-11-29",
      "void": false, "my_rank": 2, "my_pct": 3.4,
      "above": { "name": "Jake", "pct": 3.8 }, "below": { "name": "Sam", "pct": 1.2 },
      "potw": ["Jake"] }
  ],
  "kickabout_won_today": 1,
  "best_value_before": 2150.00
}
```

- `price_week_ago`: the club's price at `now() - 7 days` from `price_history` (latest row at or before then), else the current price; `chg_week_pct` from those two (0 when `price_week_ago` is 0).
- `fixtures`: `fixtures` rows for held clubs, not postponed/cancelled, with kickoff from now to now + 7 days for `recap`, and to the coming Sunday 23:59 UK for `preview`; ordered by kickoff; opponent is the other side's feed name.
- `leagues`: only the player's current leagues, using the latest `matchweeks` row (scored or void); omit the `week_end…potw` details (keep name and members) when no matchweek exists. Ranks from `player_week_scores` among that week's current members; `above`/`below` are the neighbours by pct; `potw` = top pct names (ties share).
- `kickabout_won_today`: wins in `game_plays` on today's UK puzzle day.
- `best_value_before`: highest `portfolio_snapshots.value` older than 7 days, else 2000.

- [ ] **Step 1: Write the failing test `tests/sql/emails.test.sql`** (transaction + rollback, like `tests/sql/pro-tiers.test.sql`). Assertions:
  - A new `auth.users` row with `raw_user_meta_data = '{"weekly_emails": true}'` gets prefs recap/preview true and answered; with `false`, both false and answered; with no key, no prefs row.
  - As a player: `my_email_prefs()` → `{"recap":false,"preview":false,"answered":false}`; after `set_email_prefs(true,false)` → `{"recap":true,"preview":false,"answered":true}`; as anon (`'{}'` claims) `set_email_prefs` raises `'Sign in required'`.
  - `touch_last_seen()` sets `last_seen_at`; called again within the hour it leaves it unchanged (set it to `now() - interval '30 minutes'` first and compare).
  - `email_recipients('recap', d)` returns the opted-in player, ordered by `last_seen_at desc`, excludes a player opted out and excludes one already in `email_log` for `(recap, d)`.
  - `email_log_sent` twice for the same `(user, 'recap', d)` → `true` then `false`, and one row (Review Focus 1).
  - `email_facts` for a player holding 10 Chelsea at 12.40, with a `price_history` row of 11.10 eight days ago → that holding has `price_week_ago 11.10`, `chg_week_pct 11.7`; a fixture 3 days ahead appears for `recap`; with no matchweeks, the league entry has only `name` and `members` (Review Focus 4); `best_value_before` is 2000 with no snapshots.
  - `email_facts` with a closed matchweek and `player_week_scores` for three members (3.8, 3.4, 1.2) → `my_rank 2`, `above.pct 3.8`, `below.pct 1.2`, `potw` the 3.8 player.
  - `email_unsubscribe(u, 'all')` → both false.
  - `admin_email_overview()` as a non-admin raises `'Not authorized'`; as admin returns `recap_yes` matching.
  - `has_function_privilege('anon', …, 'execute')` is false for every service-role function, and `authenticated` cannot execute `email_facts`.
- [ ] **Step 2: Write `tests/sql/emails-upgrade.test.sql`**: `\ir ../../supabase-emails-1.sql` twice on the installed schema; the `emails` setting exists once and a hand-edited `enabled: true` survives the second run; clean up rows it made.
- [ ] **Step 3: Run the SQL tests; expect both new files to FAIL and all others PASS.**
- [ ] **Step 4: Write `supabase-emails-1.sql`** (header comment in the style of `supabase-ucl-stages.sql`: what changes, run after `supabase-ucl-stages.sql`, safe to run twice) and fold the same definitions into `supabase-schema.sql`.
- [ ] **Step 5: Run the SQL tests; expect all PASS.**
- [ ] **Step 6: Commit** ("Emails: consent, facts and send log in the database").

### Task 2: Moments, rendering and tokens (pure modules)

**Files:**
- Create: `supabase/functions/email-link/email-token.js`, `email-moments.js`, `email-render.js`
- Test: `tests/email-token.test.mjs`, `tests/email-moments.test.mjs`, `tests/email-render.test.mjs`

**Interfaces — produces:**
- `email-token.js` (no imports; WebCrypto `crypto.subtle`, works in Node 22 and Deno):
  - `async signToken(payload: { u: string, k: 'recap'|'preview'|'all' }, secret: string) -> string` — `base64url(JSON) + '.' + base64url(HMAC-SHA256)`.
  - `async verifyToken(token: string, secret: string) -> { u, k } | null` — null for bad format, bad signature, unknown `k`, or empty secret.
- `email-moments.js` (no imports):
  - `buildMoments(facts, kind: 'recap'|'preview', now: Date) -> Moment[]`, sorted by `priority` desc, where `Moment = { kind: string, priority: number, ...fields }`.
  - `worthSending(moments) -> boolean` — true if any moment other than `kickabout` exists.
  - Kinds, priorities and when they appear (thresholds are exported constants `BIG_MOVE_PCT = 10`, `AWAY_DAYS = 7`, `MILESTONES = [3000, 5000, 10000, 20000, 50000]`, `SHAKY_DROP_PCT = 5`):

| kind | priority | recap | preview | when | fields |
|---|---|---|---|---|---|
| `potw` | 95 | ✓ | | player is in a league's `potw` | `league`, `pct` |
| `away` | 85 | ✓ | ✓ | `last_seen_at` null or ≥ 7 days before `now` | `days` (null if never), `chg_pct` (portfolio, from holdings week change, may be null) |
| `league_finish` | 90 | ✓ | | league with `my_rank`, not void | `league`, `rank`, `of`, `pct` |
| `rival` | 80 | ✓ | ✓ | league with `above` | `league`, `name`, `gap` (above.pct − my_pct, 1 dp) |
| `milestone` | 75 | ✓ | | highest `MILESTONES` m with `value_now ≥ m > best_value_before` | `amount` |
| `big_mover` | 70 | ✓ | ✓ | each holding with abs(`chg_week_pct`) ≥ 10 (max 2, biggest first) | `team`, `pct` |
| `shaky` | 65 | | ✓ | a league with `my_rank` ≤ 3 and a holding with `chg_week_pct` ≤ −5 | `league`, `team`, `pct` |
| `fixtures` | 60 | ✓ | ✓ | any fixture | `games: [{team, opponent, home, kickoff}]` |
| `best_worst` | 50 | ✓ | | ≥ 2 holdings | `best: {team, pct}`, `worst: {team, pct}` |
| `kickabout` | 30 | | ✓ | `kickabout_won_today` < 4 | `left` (4 − won) |

- `email-render.js` (no imports):
  - `renderEmail({ kind, facts, moments, news, links: { site, settings, unsubscribe } }) -> { subject: string, html: string, text: string }`.
  - Subject from the top moment (exact wording below); every player-supplied string HTML-escaped; times shown in UK time as e.g. `8pm Tue` / `3:30pm Sat` (`Intl.DateTimeFormat` with `timeZone: 'Europe/London'`).
  - Body order: greeting (`Hi <name>,`), moments as short lines, "Your shares" table (team, shares, price, week change), lock-time lines for each fixture (`Trading on Chelsea locks at kickoff, 3pm Sat.`), `news` (recap only, when non-empty), a button `Open PitchMarket` → `links.site`, footer: `You're getting this because you asked for the Monday recap` (or `Thursday preview`), `Unsubscribe` → `links.unsubscribe`, `Email settings` → `links.settings`.
  - Subject wording (first matching top moment; `{}` filled from fields):
    - `potw`: `You were Player of the Week in {league} 🏆`
    - `league_finish`: `You finished {rank}{ordinal} of {of} in {league}`
    - `away`: `Here's what happened while you were away`
    - `rival`: `{gap}% behind {name} in {league}`
    - `milestone`: `You passed {amount} coins 🎉`
    - `big_mover`: `{team} {up|down} {abs pct}% this week`
    - `shaky`: `{team} down {abs pct}% — keep or sell?`
    - `fixtures`: recap `Your clubs this week`, preview `Your clubs this weekend`
    - fallback: recap `Your PitchMarket week`, preview `Your PitchMarket weekend`

- [ ] **Step 1: Write the failing tests:**
  - token: sign then verify round-trips `{u,k}`; a token with one character of the payload changed → null; wrong secret → null; `k: 'other'` signed with the right secret → null; empty secret → null; `'garbage'` → null (Review Focus 3).
  - moments (`now = 2026-12-07T07:00:00Z`): facts with no leagues, no fixtures, one holding at +2% and `last_seen_at` yesterday → recap moments empty, `worthSending` false; a holding at +11.7% → `big_mover {team, pct: 11.7}`; `last_seen_at` 9 days ago → `away {days: 9}` first; league `potw` containing the player → `potw` first; `value_now 3100, best_value_before 2900` → `milestone {amount: 3000}`; `value_now 3100, best_value_before 3050` → no milestone; preview with `my_rank 2` and a −6% holding → `shaky`; preview with `kickabout_won_today 1` → `kickabout {left: 3}`, and `worthSending([kickabout])` false; facts with `leagues: [{name, members}]` only (before the season) → no league moments, no crash (Review Focus 4).
  - render: subject for each kind matches the wording above (one assertion each); a display name `<b>x</b>` appears escaped in html; a kickoff `2026-12-05T15:00:00Z` renders `3pm Sat`, and `2026-07-04T14:30:00Z` renders `3:30pm Sat` (BST); html contains `links.unsubscribe` and the footer reason text; `text` contains no `<`; news appears in a recap and not in a preview.
- [ ] **Step 2: Run `node --test tests/email-*.test.mjs`; expect failures (modules missing).**
- [ ] **Step 3: Implement the three modules.** HTML: simple table layout, inline styles, max-width 560px, readable in light and dark mail clients (dark text on a light card; no images).
- [ ] **Step 4: Run `node --test tests/*.test.mjs`; expect all pass.**
- [ ] **Step 5: Commit** ("Emails: moments, rendering and unsubscribe tokens").

### Task 3: The sender script and its workflow

**Files:**
- Create: `send-emails.js`, `.github/workflows/send-emails.yml`
- Test: `tests/send-emails.test.mjs`

**Interfaces:**
- Consumes: Task 1's service functions and `site_settings.emails`; Task 2's `signToken`, `buildMoments`, `worthSending`, `renderEmail`.
- Produces (exports; `main` runs only when executed directly, like `update-prices.js`):
  - `inSendWindow(kind, now: Date) -> boolean` — UK local time: recap Monday 07:00–11:59; preview Thursday 18:00–22:59.
  - `ukWeekStart(now: Date) -> 'YYYY-MM-DD'` — the UK Monday of `now`'s week.
  - `sendBudget({ dailyLimit, reserve, sentToday }) -> number` — `max(0, dailyLimit − reserve − sentToday)`.
  - `async runSend({ kind, now, db, sendEmail, secret, testTo, log }) -> { sent, skipped, failed, notes }` — `db` wraps the Supabase RPCs (`settings()`, `recipients(kind, weekStart)`, `facts(userId, kind)`, `logSent(userId, kind, weekStart, resendId)`, `sentToday()`, `startRun(kind)`, `finishRun(id, summary)`, `userByEmail(email)`); `sendEmail({to, subject, html, text, headers}) -> {id}`.

Behaviour of `runSend`:
- Stops with a note (sends nothing) when `settings().enabled` is false, unless `testTo` is set.
- Normal run: recipients in the returned order; for each, facts → moments; if not `worthSending`, count `skipped` (`notes.nothing`); stop sending once `sendBudget` is used up and count the rest as `skipped` (`notes.limit`); after each successful send call `logSent`, and if it returns false (already sent) don't count it as sent.
- Test run (`testTo`): looks up that user by email, sends one email with subject prefixed `[Test] `, doesn't touch `email_log`, ignores `enabled` and opt-in.
- Each email: `from: 'PitchMarket <no-reply@pitchmarketgame.com>'`, `reply_to: 'support@pitchmarketgame.com'`, unsubscribe link `${SUPABASE_URL}/functions/v1/email-link?t=<signToken({u, k: kind})>`, settings link `https://pitchmarketgame.com/#email-settings`, headers `List-Unsubscribe: <unsubscribe link>, <mailto:support@pitchmarketgame.com?subject=unsubscribe>` and `List-Unsubscribe-Post: List-Unsubscribe=One-Click`.
- A failed send counts `failed` with the reason in notes and the run carries on; the run summary is saved with `finishRun`.
- `main`: args `recap|preview`, optional `--test <email>`, `--force` (skip the window check). Without `--force`/`--test`, exits quietly (code 0, "Outside the send window") when `inSendWindow` is false. Reads env `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, `RESEND_API_KEY`, `EMAIL_LINK_SECRET`; sends via `POST https://api.resend.com/emails` with one request every 600 ms; logs a plain summary.
- Workflow: cron `0 6 * * 1`, `0 7 * * 1` (recap) and `0 17 * * 4`, `0 18 * * 4` (preview), plus `workflow_dispatch` with inputs `kind` (recap|preview) and `test_to` (optional). Concurrency group `send-emails`, no cancel. Node 22, `npm install`, secrets as env.

- [ ] **Step 1: Write the failing tests `tests/send-emails.test.mjs`** with a fake `db` and `sendEmail`:
  - `inSendWindow('recap', 2026-07-06T06:00Z)` true (07:00 BST) and `2026-07-06T07:00Z` true (08:00, still in the window); `2026-12-07T06:00Z` false (06:00 GMT); `2026-12-07T07:00Z` true; a Tuesday false; `inSendWindow('preview', 2026-12-10T18:00Z)` true, `2026-12-10T17:00Z` false (Review Focus 2).
  - `ukWeekStart(2026-12-10T18:00Z)` → `'2026-12-07'`; `ukWeekStart(2026-12-06T23:30Z)` (Sunday 23:30 GMT) → `'2026-11-30'`.
  - `sendBudget({dailyLimit:100, reserve:20, sentToday:75})` → 5.
  - Disabled setting → 0 sent, note says disabled, `sendEmail` never called.
  - 7 recipients, budget 5, one with nothing worth sending → 5 sent, 2 skipped, sent in recipient order (Review Focus 5).
  - `logSent` returning false → not counted as sent (Review Focus 1).
  - `sendEmail` throwing for one recipient → `failed 1`, the rest still sent.
  - Each sent email has the two `List-Unsubscribe` headers, the `from` and `reply_to` above, and an unsubscribe URL whose token verifies to `{u: <user>, k: 'recap'}`.
  - Test run → subject starts `[Test] `, `logSent` never called, sends while disabled.
- [ ] **Step 2: Run `node --test tests/send-emails.test.mjs`; expect failure.**
- [ ] **Step 3: Implement `send-emails.js` and the workflow.**
- [ ] **Step 4: Run `node --test tests/*.test.mjs` and `node --check send-emails.js`; expect all pass.**
- [ ] **Step 5: Commit** ("Emails: sender script and schedule").

### Task 4: Unsubscribe Edge Function

**Files:**
- Create: `supabase/functions/email-link/index.ts`, `supabase/functions/email-link/handler.js`
- Test: `tests/email-link.test.mjs`

**Interfaces:**
- Consumes: `verifyToken` (Task 2), `email_unsubscribe(p_user, p_kind)` (Task 1).
- Produces: `handler.js` export `async handleEmailLink(request: Request, { secret, unsubscribe }) -> Response` where `unsubscribe(userId, kind) -> Promise<void>`. `index.ts` is a thin `Deno.serve` wrapper creating a service-role Supabase client lazily (like `supabase/functions/stripe-webhook/index.ts`) and passing `secret = Deno.env.get('EMAIL_LINK_SECRET')`.

Behaviour:
- `GET ?t=<token>` and `POST ?t=<token>` (one-click from mail apps): valid token → `unsubscribe(u, k)` → 200 HTML page: "You're unsubscribed from the Monday recap." (`Thursday preview` / `PitchMarket emails` for `all`) with a link "Change your email settings" → `https://pitchmarketgame.com/#email-settings`.
- Invalid or missing token → 400 HTML "This link isn't valid." and `unsubscribe` not called (Review Focus 3).
- `unsubscribe` throwing → 500 HTML "Something went wrong. Try again, or email support@pitchmarketgame.com."
- Pages: small inline-styled HTML, `content-type: text/html; charset=utf-8`.

- [ ] **Step 1: Write the failing tests** for the four cases above (valid GET, valid POST, tampered token, unsubscribe throwing), asserting status, the page text, and the `unsubscribe` calls.
- [ ] **Step 2: Run them; expect failure.**
- [ ] **Step 3: Implement `handler.js` and `index.ts`.** The function must be deployed with JWT verification off (it's opened from emails).
- [ ] **Step 4: Run `node --test tests/*.test.mjs`; expect all pass.**
- [ ] **Step 5: Commit** ("Emails: one-click unsubscribe").

### Task 5: Site: sign-up checkbox, consent banner, email settings, last seen

**Files:**
- Modify: `index.html`
- Test: `tests/browser/emails-site.mjs`

**Interfaces:**
- Consumes: `my_email_prefs`, `set_email_prefs`, `touch_last_seen` (Task 1).

Behaviour:
- **Sign-up form:** an unticked checkbox `Email me a Monday recap and a Thursday preview` (shown only in sign-up mode), sent as `options.data.weekly_emails` (true/false) in `sb.auth.signUp`.
- **Banner:** for a signed-in player whose `my_email_prefs().answered` is false, a dismissable bar: "Get your Monday recap and Thursday preview by email?" with **Yes** (`set_email_prefs(true,true)`) and **No thanks** (`set_email_prefs(false,false)`); it disappears after either. Not shown when the RPC errors (migration not run).
- **Email settings:** reachable from the account/name modal (opened from the wallet) as an "Email settings" section with two toggles (Monday recap, Thursday preview) saved with `set_email_prefs`, and by the address `#email-settings` (opens the modal at that section; if signed out, opens sign-in first).
- **Last seen:** call `touch_last_seen()` once per page load when signed in; ignore errors.
- Works at 390px with no sideways scroll; text escaped.

- [ ] **Step 1: Write the failing browser test** (signed-in session; routes for the three RPCs recording calls): banner shows when `answered` false, Yes calls `set_email_prefs` with `{p_recap:true, p_preview:true}` and the banner goes; banner hidden when `answered` true; `#email-settings` opens the settings with toggles reflecting prefs, toggling Thursday off calls `set_email_prefs` with `p_preview:false`; `touch_last_seen` called once; sign-up mode shows the checkbox unticked and the `signup` request body carries `weekly_emails:false` (then `true` when ticked); an RPC 404 (migration missing) → no banner, no page errors; phone width no overflow.
- [ ] **Step 2: Run it; expect FAIL.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run every browser test; expect each prints `ok`.**
- [ ] **Step 5: Commit** ("Emails: consent and email settings on the site").

### Task 6: Admin Emails tab, setup guide, docs

**Files:**
- Modify: `admin.html`, `README.md`
- Create: `docs/email-setup.md`
- Test: `tests/browser/admin-emails.mjs`

**Interfaces:**
- Consumes: `admin_email_overview()` (Task 1), `site_settings.emails` (upsert as admin, like other settings).

Behaviour:
- New **Emails** tab: on/off switch (`enabled`), "Site news for the next Monday recap" text box (`news`), daily limit and reserve numbers, Save (writes the whole `emails` setting).
- Overview: opted in to recap / preview, answered of all players, sent today, and a table of the last 10 runs (kind, time, sent, skipped, failed, notes summary).
- Warning when `recap_yes` > 80: "More than 80 players get the Monday recap. Resend's free plan sends 100 a day; upgrade before the next recap." (Wording may be tightened, the threshold may not.)
- "How to send a test" note: Actions → **Send PitchMarket emails** → Run workflow, kind, your email in `test_to`.
- If `admin_email_overview` errors (migration not run), the tab shows "Run supabase-emails-1.sql to turn on emails." and nothing breaks.
- `docs/email-setup.md` (plain steps, like `docs/stripe-setup.md`): Resend is already set up; create a Resend API key named `github` (Sending access); make a long random `EMAIL_LINK_SECRET` (e.g. from a password manager, 40+ characters); add GitHub Actions secrets `RESEND_API_KEY` and `EMAIL_LINK_SECRET`; deploy the `email-link` function in Supabase (Edge Functions → Deploy a new function → Via Editor, name `email-link`, paste `index.ts`, `handler.js` and `email-token.js`, turn off "Verify JWT"), add the function secret `EMAIL_LINK_SECRET` (same value); run `supabase-emails-1.sql`; send a test from Actions; switch emails on in admin.
- README: an "Emails" section (what they are, when they go, consent, limits, kill switch, setup link) and the new tests in the Tests section.

- [ ] **Step 1: Write the failing browser test** (admin session): the tab shows the overview numbers; Save sends an upsert of `emails` with `enabled` and `news`; the 80 warning shows at 81 and not at 80; an overview RPC error shows the "Run supabase-emails-1.sql" note with no page errors.
- [ ] **Step 2: Run it; expect FAIL.**
- [ ] **Step 3: Implement the tab, the guide and the README section.**
- [ ] **Step 4: Run every browser test, the Node tests and the SQL tests; expect all pass.**
- [ ] **Step 5: Commit** ("Emails: admin tab and setup guide").
