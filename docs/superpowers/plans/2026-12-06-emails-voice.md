# Emails part 2 (voice, badges, reliable sending) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Monday recap and Thursday preview actually go out, open with an AI-written subject line and intro in the owner's "matey banter" voice (numbers always checked against real data), and the recap shows last week's achievements.

**Architecture:**
- The workflow runs hourly at minute 17. `inSendWindow` accepts wider UK windows, and `email_log` keeps sends to one per player.
- A new pure module, `email-ai.js`, builds a batched prompt, calls an injected AI function, and validates each player's answer. Validation includes the number check; anything that fails falls back to the template.
- `email_facts` gains achievement fields, and the renderer adds an intro slot and an achievements box.
- `send-emails.js` refreshes each recap player's achievements, gathers the facts for a batch, asks the AI, then renders and sends.

**Tech Stack:** Node (ESM, `node:test`, global fetch), Supabase Postgres (plpgsql), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-06-emails-voice-design.md` (with `docs/superpowers/specs/2026-11-28-emails-design.md` "AI writing" rules).

## Global Constraints
- **Voice B, "matey banter":** fun, with light rivalry, never mocking, and fine for a player who is losing. No swearing, no pressure tactics, nothing implying real money.
  - The style sample, verbatim: "Arsenal turned up and so did your portfolio, up 5.8%. You're 2nd in Office now, breathing down Sam's neck. One good weekend and that top spot's yours."
- **Limits:** AI `subject` ≤ 70 characters; `intro` ≤ 3 sentences and ≤ 400 characters. Both plain text only: no URLs, HTML or markdown.
- **Number check:**
  - Every digit run or formatted figure in the AI text must equal a supplied figure after the template's formatting (`5.8%`, `+5.8%`, `2nd`, `1,234`, `3pm`).
  - Allowed casual words: one, a couple, first, top, double, half. Any other spelled-out number fails.
  - A failure means the template subject and no intro, never a dropped email.
- **Nothing identifying goes to the AI:** no email addresses, no user ids. Batch-local keys only, and display names only where the moments already carry them.
- **Tests never call a real AI.** The AI call is injected.
- No new npm dependencies.
- Every AI and player string is escaped in the HTML.
- **Send windows (UK time):**
  - Recap: Monday 07:00–20:59.
  - Preview: Thursday 18:00–23:59 and Friday 07:00–13:59.
  - Cron runs hourly at minute 17 over UTC hours that cover both GMT and BST.
- **AI provider env:** the same as `update-prices.js`: `AI_PROVIDER` (`gemini` default, or `claude`), `GEMINI_API_KEY`, `GEMINI_MODEL`, `ANTHROPIC_API_KEY`.
- SQL goes in `supabase-emails-2.sql` (safe to run twice, begin/commit) and identically in `supabase-schema.sql`. Use definer + `search_path = public` + revoke/grant.
- The script works before the SQL runs: no achievement fields means no box.
- Commit trailers: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`, `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`.

## Review Focus
1. **The 10th hourly run of a day** sends nothing new, and says "already sent" in its log line, never "outside the window".
2. **The AI returns fewer items, items out of order, or one malformed item:** only that player falls back; the rest of the batch keeps its AI text.
3. **A display name made of digits or a percent**, e.g. a league called "Top 5" or a player "Sam99": figures inside supplied names count as supplied. The check never fails on a name it was given.
4. **The AI is unreachable**, or its key is missing: every email still sends with template wording, and the run notes say why.
5. **A recap player whose achievement refresh fails** still gets their email, with whatever the facts show.

---

### Task 1: Hourly sending and wider windows
**Files:** Modify `send-emails.js` (WINDOWS/`inSendWindow`), `.github/workflows/send-emails.yml`; Test `tests/send-emails.test.mjs`
**Produces:** `inSendWindow(kind, now) -> boolean` with the windows above. WINDOWS becomes a list of `{weekday, from, to}` ranges per kind.
- [ ] **Test:** `inSendWindow` cases:

  | Kind | UK time (GMT unless stated) | Result |
  |---|---|---|
  | recap | Mon 07:00 | true |
  | recap | Mon 20:59 | true |
  | recap | Mon 21:00 | false |
  | recap | Mon 06:59 | false |
  | recap | Mon 07:17 in BST | true |
  | preview | Thu 18:17 | true |
  | preview | Thu 23:59 | true |
  | preview | Fri 00:17 | false |
  | preview | Fri 07:17 | true |
  | preview | Fri 13:59 | true |
  | preview | Fri 14:00 | false |
  | preview | Wed 18:00 | false |

  - The workflow file has `cron: '17 6-20 * * 1'` for the recap.
  - It has `cron: '17 17-23 * * 4'` and `cron: '17 6-13 * * 5'` for the preview.
  - The case statement maps each run to its kind: UTC Monday → recap; Thursday or Friday → preview.
  - Assert this by reading the YAML text.
- [ ] **Test (Review Focus 1):** a dry run inside the window where every recipient is already logged sends nothing. The log says "already sent to everyone", using the existing fake supabase helpers in the test file.
- [ ] Update the workflow comments to say why it runs hourly: GitHub delays scheduled runs.
- [ ] Run (fail), implement, run `node --test tests/*.test.mjs` (pass), commit.

### Task 2: Achievement facts and the recap's achievements box
**Files:** Create `supabase-emails-2.sql`; Modify `supabase-schema.sql`, `email-moments.js`, `email-render.js`; Test `tests/sql/emails-2.test.sql`, `tests/email-moments.test.mjs`, `tests/email-render.test.mjs`
**Produces:**
- **`email_facts(p_user, p_kind)`** is replaced, with the same signature and the same output plus, for `recap` only and only when `achievements_earned` exists (check with `to_regclass`):

  ```json
  "achievements": {"badges": [{"title": "Getting started: First trade", "reward": 10}, ...],
                   "weekly_done": 2, "weekly_of": 3, "coins": 85}
  ```

  - "Last week" is the UK Monday–Sunday before the current UK week.
  - `badges` are kinds `start` and `milestone` with `earned_at` in that week. Milestone titles include their level, as in the catalogue.
  - `weekly_done` counts last week's weekly draws that were earned (by period key `'W'||last Sunday`), out of `weekly_of` drawn.
  - `coins` is the sum of every reward with `earned_at` in last week.
  - The key is omitted when everything is empty or zero.
- **`buildMoments`** adds an `achievements` moment (recap) when `facts.achievements` exists, and `worthSending` counts it.
- **`renderEmail({kind, facts, moments, news, links, ai})`:**
  - New optional `ai: {subject, intro} | null`. When present, its subject replaces the template subject and its intro is the first paragraph.
  - Moment lines go under a heading, "This week" (recap) or "This weekend" (preview).
  - An achievements box: "Your achievements", the badge list as `🏅 <title> (+<reward>)`, "Weekly challenges: 2 of 3 done", "+85 coins from achievements this week".
  - A button-styled "Open PitchMarket" link.
  - The plain text mirrors all of it.
- [ ] **SQL test:**
  - A player with a start badge and a milestone level last week, 2 of 3 weekly draws earned, and a monthly reward last week gets `badges` (2 items), `weekly_done 2`, `weekly_of 3`, and `coins` = the sum.
  - Items earned this week are not counted.
  - A player with nothing gets no `achievements` key.
  - Preview facts never have the key.
  - On a database without the achievements tables, `email_facts` still works.
  - The file runs twice.
  - Permissions are unchanged (service_role only).
- [ ] **Node tests:**
  - An achievements-only recap is worth sending.
  - The box text matches exactly.
  - An AI intro appears first and is escaped (`<b>` becomes `&lt;b&gt;`).
  - The AI subject is used.
  - Without `ai`, the output is as before, plus the heading and button.
  - The plain text has the same pieces.
- [ ] Run (fail), implement, run SQL + Node tests (pass), commit.

### Task 3: The AI writer
**Files:** Create `email-ai.js`; Test `tests/email-ai.test.mjs`
**Produces (no I/O except through the injected `call`):**
- **`allowedFigures(facts, moments) -> Set<string>`:** every number that could legitimately appear, in each format the template uses:
  - every figure in facts and moments, and every number inside supplied names (Review Focus 3)
  - ordinals for ranks
- **`checkText(text, allowed) -> null | reason`.** Reasons: `'too_long'`, `'markup'`, `'number'`, `'blocked_word'`.
- **`buildPrompt(kind, items: [{key, facts, moments}]) -> string`:**
  - contains the voice rules and the style sample
  - asks for JSON `[{key, subject, intro}]`
  - leaves out emails and ids
- **`writeEmails(kind, items, call: (prompt) => Promise<string>) -> Promise<Map<key, {subject, intro} | {fallback: reason}>>`:**
  - parses the JSON, tolerating code fences
  - validates each item separately
  - missing keys become `{fallback: 'missing'}`
  - a throw from `call` makes everyone `{fallback: 'ai_down'}`
- **`aiCaller(env, fetch) -> ((prompt) => Promise<string>) | null`:**
  - a Gemini or Claude caller, using the same endpoints, model defaults and retry-on-429/5xx as `update-prices.js`, which you may import from or copy
  - returns null when the key for the chosen provider is missing
- [ ] **Test** (stubbed `call`):
  - A good batch of 3 returns 3 results.
  - A batch where item 2 has an invented "7.3%" gives item 2 `{fallback:'number'}` and keeps the others (Review Focus 2).
  - Items returned out of order are matched by key.
  - A missing item gives `missing`.
  - Malformed JSON makes the whole batch fall back with `bad_json`.
  - `call` throwing gives `ai_down`.
  - The style sample passes `checkText` when 5.8 and 2 are supplied.
  - "seven" fails.
  - "a couple" passes.
  - A league named "Top 5" with "5" in the text passes.
  - A 71-character subject is `too_long`.
  - `<b>` or `http` is `markup`.
  - The prompt contains no `@` and no id-looking strings when the facts include them.
  - `aiCaller` returns null without a key.
- [ ] Run (fail), implement, run Node tests (pass), commit.

### Task 4: Wire it into sending
**Files:** Modify `send-emails.js`, `.github/workflows/send-emails.yml`, `README.md`, `docs/email-setup.md`; Test `tests/send-emails.test.mjs`
**Consumes:** `writeEmails`, `aiCaller` (Task 3); `renderEmail` with `ai` (Task 2); `inSendWindow` (Task 1).
- **For a recap, before each recipient's facts:** call RPC `sweep_achievements_one(p_user, p_now)` (it exists once `supabase-achievements-1.sql` has run).
  - A failure is ignored with a warning count, never a stop (Review Focus 5).
  - A missing function is ignored silently.
- **Batching and sending:**
  - Gather the recipients worth sending into batches of up to 15.
  - Call `writeEmails` once per batch, then render and send each email as now, inside the existing budget and logging.
  - With `--no-ai`, or no caller, every email uses the template (Review Focus 4).
- **Run notes:** gain `ai_written`, `ai_fallback`, `ai_fallback_reasons: {reason: n}` and `achievements_refresh_failed`.
  - The final log line adds "N with AI wording, M plain".
- **Test emails** (`--test`) use the AI when available.
- **Workflow:**
  - Pass `GEMINI_API_KEY`, `GEMINI_MODEL`, `AI_PROVIDER` and a commented `ANTHROPIC_API_KEY`, as `update-prices.yml` does.
  - Add a `no_ai` boolean input for manual runs.
- **README and `docs/email-setup.md`:**
  - The voice.
  - Hourly sending.
  - Run `supabase-emails-2.sql`.
  - The emails workflow uses the existing `GEMINI_API_KEY` secret, with nothing new to add.
- [ ] **Test** (fake supabase, stub caller):
  - A recap run for 3 players calls `sweep_achievements_one` 3 times, then the caller once, and sends 3 emails whose subjects are the AI subjects.
  - One player's fallback gets the template subject.
  - The notes counts are right.
  - `sweep_achievements_one` throwing for one player still sends all 3.
  - With no caller, all are sent with template wording and the reason is `ai_off`.
  - `--no-ai` never calls the caller.
  - A preview run doesn't call the sweep.
- [ ] Run (fail), implement, run all Node tests and the SQL tests (pass), commit.
