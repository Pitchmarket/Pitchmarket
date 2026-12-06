# Achievements Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An Achievements section with weekly (personal, balanced), monthly and season challenges (shared) and permanent badges, each paying a few real coins, all checked and paid by the database from records it already keeps.

**Architecture:** A catalogue table lists every achievement (code, kind, tier, title, target, reward). One internal function, `achievement_progress`, works out a player's progress for one code over one period from existing tables. `check_achievements(user)` draws any missing weekly/monthly sets, computes progress for everything current, and records + pays each newly completed item exactly once (unique row, same transaction). The site calls it through `my_achievements()` and after the player's own actions. The nightly job calls `sweep_achievements()` after closing weeks. The season reset hands out season trophies; a one-off file wipes everything for the Christmas fresh start.

**Tech Stack:** Supabase Postgres (plpgsql), vanilla JS in index.html, Node (backup-data.js), Playwright browser tests.

**Spec:** `docs/superpowers/specs/2026-12-05-achievements-design.md` (the challenge list, amounts and the "Decided after the builder check" section are binding).

## Global Constraints
- **Periods (UK time, Europe/London):**
  - Week: Monday 00:00 to Sunday 23:59, keyed by its Sunday (`week_end`), the same as `matchweeks`.
  - Month: from the 1st, keyed `'YYYY-MM'`.
  - Season: from `season_start()`.
  - Badge: for ever.
- **No backdating:** every rule counts only from the later of the launch time and the period start. The launch time is site_settings key `achievements_launch`, set to `now()` the first time `supabase-achievements-1.sql` runs, and never overwritten by a re-run.
- **Rewards:**
  - Weekly: easy 10, medium 20, hard 35.
  - Monthly: 50.
  - Season and badge amounts are as the spec's tables give them.
  - Paid into `profiles.coin_balance`.
  - Season trophies pay 0.
  - No cap.
  - Identical for every plan.
- **"Trade"** means a `trades` row or a placed `bets` row. **"Trade with levels"** means a bet with target and stop. **"Trade in a league"** means that action was on a club in that `teams.league`.
- **Kickabout:**
  - A play day is a day with at least one finished `game_plays` row.
  - A win day is a day with at least one row where `won` is true.
  - Streaks are consecutive UK days.
- **"Clubs"** for "Trade in all 9 club leagues" are the nine keys `epl, laliga, seriea, bundesliga, ligue1, championship, portugal, eredivisie, brazil`.
- **Value** means `player_value(user)` (coins + holdings + open bets).
- **Never pay twice:**
  - A unique key on `(user_id, code, period_key)`.
  - The insert and the balance update happen in one statement block.
  - A conflict means already paid.
- **Containment:** a failing check never undoes a trade, bet or Kickabout play (the site calls the check separately), and never stops `close_matchweeks` (separate nightly call).
- **Before a season** (`season_start()` is null):
  - Codes marked `needs_season` are left out of draws.
  - Season challenges show as not started.
- **Hidden accounts can earn.** Everyone plays from the same catalogue.
- SQL goes in `supabase-achievements-1.sql` (safe to run twice) and identically in `supabase-schema.sql`.
- Security: security definer functions, `set search_path = public`, revoke from public/anon/authenticated then grant. Sequences are revoked too.
- The site works before the SQL is run: the Achievements link stays hidden, with no errors.
- Escape all text. Works at 390 px with no sideways scroll.
- Commit trailers: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`, `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`.

## Review Focus
1. **Two checks at the same moment** (the site after a trade, plus the nightly sweep) pay once.
2. **Week boundary at UK midnight in summer time:** a trade at Sunday 23:30 UK counts for that week, not the next.
3. **The weekly draw is fixed once made:** re-checking never re-draws or changes it.
   - A player who joins an H2H league midweek keeps their draw.
   - Every draw has exactly one easy, one medium and one hard.
4. **Season reset:**
   - Badges and earned rows survive.
   - Season challenges restart, keyed by the new season start.
   - Trophies go to the right people.
   - The fresh-start file clears everything, including the launch time, which is reset to now.
5. **Before launch:** a trade made before `achievements_launch` never counts, even inside the current week.

---

### Task 1: Database: catalogue, earned records, launch time, draws
**Files:** Create `supabase-achievements-1.sql`; Modify `supabase-schema.sql`; Test `tests/sql/achievements-draw.test.sql`

**Produces:**
- **`achievements` catalogue:**
  - Columns:
    - `code text pk`
    - `kind text check in ('weekly','monthly','season','start','milestone','trophy')`
    - `ladder text null`: for milestones, the ladder name (e.g. `net_worth`); each level is its own row with `target` = the level
    - `tier text null check in ('easy','medium','hard')`
    - `title text not null`, `description text not null`
    - `target int not null default 1`, `reward int not null`
    - `needs_season boolean not null default false`
    - `needs_h2h boolean not null default false`
    - `sort int not null`
  - Filled from the spec's lists with `insert … on conflict (code) do update`, so it's safe to run twice. Codes are short snake_case, e.g. `w_trades_3`, `w_called_it`, `m_up_5`, `s_double_up`, `b_first_trade`, `ms_net_worth_100k`, `t_top10`.
  - Week-score items are `needs_season`: the weekly beat-average, up 3%, H2H win and league top 3, plus the monthly H2H and Player of the week ones.
- **`achievements_earned`:** `(id bigserial pk, user_id uuid not null → auth.users on delete cascade, code text not null → achievements, period_key text not null, reward int not null, earned_at timestamptz not null default now(), unique (user_id, code, period_key))`.
  - Period keys: `'W'||week_end`, `'M'||YYYY-MM`, `'S'||season_start iso`, `'B'` for badges, `'T'||season_start iso` for trophies.
  - RLS on with a select-own policy; no write grants.
- **`achievement_week_draws`:** `(user_id, week_end date, code, primary key (user_id, week_end, code))`.
- **`achievement_month_draws`:** `(month text, code, primary key (month, code))`.
  - Both tables: RLS on, no policies, revoked.
- **Helpers:**
  - `achievements_launch() returns timestamptz` (stable, internal). Inserts the site_settings row only when it is absent.
  - `ach_week_end(p_at timestamptz) returns date`: the UK Sunday.
  - `ach_month(p_at timestamptz) returns text`.
- **`ach_draw_week(p_user uuid, p_week_end date) returns void` (internal):**
  - If the player has no rows for that week, insert one random code per tier from weekly codes.
  - Leave out `needs_season` codes when `season_start()` is null.
  - Leave out `needs_h2h` codes unless the player has an open stint in an H2H league at that moment.
  - Prefer codes not drawn the previous week, when another is available.
  - Lock with an advisory lock on (user, week), so two calls can't both draw.
- **`ach_draw_month(p_month text) returns void` (internal):** if the month has no rows, insert 3 random monthly codes, leaving out `needs_season` codes when there's no season. Advisory-locked.

- [ ] **Test:**
  - The catalogue matches the spec:
    - 6 easy, 6 medium, 6 hard weekly
    - 8 monthly
    - 6 season
    - 7 getting-started badges
    - 31 milestone levels across 9 ladders
    - 3 trophies
    - rewards as in the spec, e.g. `w_called_it` 35, `s_double_up` 250, `ms_net_worth_1m` 250
  - A week draw gives exactly one per tier, and calling it again changes nothing (Review Focus 3).
  - No `needs_season` codes are drawn while `season_start()` is null.
  - No `needs_h2h` codes are drawn without an H2H stint.
  - Over 50 seeded draws, the previous week's codes repeat only when forced.
  - A month draw gives 3 codes, shared (the same for two calls).
  - `achievements_launch()` keeps its first value after the file is run again.
  - anon and authenticated can't select the draws tables or the earned rows of others, and can't execute the internal functions.
  - The file runs twice.
- [ ] Run (fail), implement, run all SQL tests (pass), commit.

### Task 2: Database: the progress rules
**Files:** Modify `supabase-achievements-1.sql`, `supabase-schema.sql`; Test `tests/sql/achievements-rules.test.sql`

**Consumes:** the catalogue and helpers (Task 1).

**Produces:**
- **`achievement_progress(p_user uuid, p_code text, p_from timestamptz, p_to timestamptz) returns integer` (internal):** the progress count for one code between two instants (`p_from` already includes the launch floor). Compare it with `target`.
  - Week-score codes return 0 until that week's `matchweeks` row exists. For them, `p_to` is the week's end.
  - Season `s_double_up`: 1 when `player_value` ≥ 4000.
  - **Milestones:** return the ladder's metric (the same for every level of a ladder); a level is done when the metric ≥ its `target`:
    - net worth = floor(`player_value`)
    - login streak = the best run of consecutive UK days with a signed-in `site_visits` row
    - Kickabout streak = the best run of play days
    - the counts are as the spec's table says (season or all time)
  - Also `ach_ladder_metric(p_user uuid, p_ladder text) returns bigint`, used by `my_achievements` to show progress to the next level.
  - Streak codes: the longest run of consecutive UK play days in the window.
- **`ach_period(p_code text, p_now timestamptz) returns table(period_key text, starts timestamptz, ends timestamptz)` (internal):** the code's current period, with `starts` already the later of the period start and the launch. It returns no row for a season code when there's no season.

- [ ] **Test** (one case per code at least, with fixtures inserted directly; season start set as existing tests do):
  - `w_trades_3`: 2 trades plus 1 bet gives 3.
  - A trade made before launch doesn't count (Review Focus 5).
  - A trade at Sunday 23:30 UK in BST counts for that week; Monday 00:10 UK counts for the next (Review Focus 2).
  - Kickabout play days versus win days:
    - Winning 2 games on one day is 1 win day.
    - A 7-day streak, then a gap, gives 7.
  - `w_hit_target`: a bet closed with `closed_how='target'` in the window.
  - `w_called_it`: an Under bet closed with payout > stake, whether target or cashed out ahead; a stop loss doesn't count.
  - `w_sell_profit`: a sell price above the average buy price of that club.
  - `w_hold_5`: 5 holdings rows now.
  - Week-score codes:
    - 0 before the week closes.
    - Beat-average, up 3%, H2H win and top 3 in a league after it closes.
  - The monthly up 5% from the month's first and last snapshots.
  - `s_all_leagues` needs all 9 keys.
  - Every getting-started badge, e.g. `b_first_practice` from `practice_games`, `b_join_h2h` from an H2H stint, `b_watchlist` from `watchlist.created_at`.
  - Every ladder metric: login streak (a gap resets the run, but the best is kept), net worth at 10k/100k, a season count restarting after a new season start.
  - `ach_period` for weekly, monthly, season (none without a season) and badge.
- [ ] Run (fail), implement, run all SQL tests (pass), commit.

### Task 3: Database: checking, paying, reading, nightly, reset
**Files:** Modify `supabase-achievements-1.sql`, `supabase-schema.sql`, `supabase-season-reset.sql`, `backup-data.js`; Create `supabase-achievements-fresh-start.sql`; Test `tests/sql/achievements-pay.test.sql`, `tests/sql/achievements-upgrade.test.sql`, `tests/backup-achievements.test.mjs` (if backup-data.js has Node tests, follow them)

**Consumes:** `achievement_progress`, `ach_period`, the draws (Tasks 1–2).

**Produces:**
- **`check_achievements(p_user uuid, p_now timestamptz default now()) returns jsonb` (internal):**
  - Draws this week and this month if missing.
  - For each current weekly draw, monthly draw, season code (when a season exists) and unearned badge, computes progress.
  - Inserts into `achievements_earned` `on conflict do nothing`. Only when a row was actually inserted, it adds the reward to `coin_balance` and inserts a notification: `kind 'achievement'`, `threshold` = reward, `price` = 0, `team_name` = title, `team_id` null.
  - Also settles last week's week-score draws when that week has just closed.
  - Returns `{"earned": [{code, title, reward}]}` for newly earned items.
  - Adds `'achievement'` to `notifications_kind_check`, using the drop/add pattern from supabase-bets-1.sql.
- **`my_achievements() returns jsonb` (authenticated):** `'Sign in required'` when signed out. Runs the check for `auth.uid()`, then returns:

```json
{"earned_now": [...],
 "weekly":  {"week_end": "YYYY-MM-DD", "items": [{code, title, description, tier, reward, progress, target, done, earned_at, decided_monday}]},
 "monthly": {"month": "YYYY-MM", "ends": "YYYY-MM-DD", "items": [...]},
 "season":  {"started": bool, "items": [...]},
 "badges":  [{code, title, description, reward, earned_at|null}],
 "milestones": [{ladder, title, value, levels: [{code, target, reward, earned_at|null}], next_target|null}],
 "trophies": [{code, title, season_start, earned_at}]}
```

  - `decided_monday` is true for week-score codes not yet decided.
- **`check_my_achievements() returns jsonb` (authenticated):** the check for `auth.uid()` only. Returns `earned`.
- **`sweep_achievements(p_now timestamptz default now()) returns integer` (service_role only):**
  - Runs `check_achievements` for every player active in the last 8 days (`site_visits`, `trades`, `bets` or `game_plays`).
  - Each player is checked inside its own `begin … exception when others then raise warning` block.
  - Returns the number of items earned.
- **`backup-data.js`:** after `closeMatchweeks`, call `sweep_achievements` in its own try/catch with a `::warning::` on failure. This also runs when tonight's snapshots failed, because the check works without them.
- **`supabase-season-reset.sql`:** before the deletes, when `achievements_earned` exists:
  - Award trophies with reward 0 under the old season's key:
    - `t_top10`: the top 10 by `player_value` among non-hidden players.
    - `t_league`: rank 1 in any Classic league table.
    - `t_h2h`: rank 1 in any H2H league table.
  - Skip quietly when the table is missing.
  - Earned rows and badges are kept.
- **`supabase-achievements-fresh-start.sql`:** a one-off with a big comment saying run it once, with the Christmas reset, never again. It deletes all `achievements_earned`, the week and month draws and the `notifications` of kind `achievement`, then sets `achievements_launch` to now.

- [ ] **Test `achievements-pay.test.sql`:**
  - Completing `w_trades_3` pays 10 once. Calling the check three times gives the same balance and one earned row and one notification (Review Focus 1).
  - Two sessions racing: simulate by running the check twice in one transaction, then by calling the insert conflict path directly.
  - Week-score items pay after the week closes.
  - `my_achievements` returns the shape above with progress and the draws.
  - Season items show `started:false` without a season.
  - Badges that were earned show `earned_at`.
  - `check_my_achievements` refuses anon.
  - The sweep skips inactive players, and one player's failing check doesn't stop the others (force it with a test-only bad row or a temporarily replaced function inside the transaction).
  - The reset awards the trophies, keeps badges, and season codes restart under the new key (Review Focus 4).
  - The fresh-start file clears everything and resets the launch time.
- [ ] **Test `achievements-upgrade.test.sql`:**
  - The file runs twice on the installed schema.
  - The launch time is unchanged by the second run.
  - The reset script runs on a database without the achievements tables.
- [ ] Run (fail), implement, run all SQL and Node tests (pass), commit.

### Task 4: Site: the Achievements section
**Files:** Modify `index.html`, `README.md`; Test `tests/browser/achievements.mjs`

**Consumes:** `my_achievements`, `check_my_achievements` (Task 3).

- **Menu:** an **Achievements** link (`#achievements`) next to Portfolio.
  - It's hidden when `my_achievements` is missing (an RPC error with code PGRST202 or 404).
  - Signed out, the section shows a teaser instead: "Sign in to earn coins and badges: weekly, monthly and season challenges." with a Sign in button.
  - The spec's signed-out badge list is dropped; the badge list needs the signed-in RPC.
- **Section:**
  - Four tabs: Weekly · Monthly · Season · Badges.
  - Each challenge shows its title, description, reward (`+35`), a progress bar with `2 / 3`, and when it ends ("Ends Sunday", "Ends 31 Dec").
  - When done, it shows ✓ and the date.
  - Undecided week-score items show "Decided Monday morning".
  - Without a season, Season shows "Starts with the new season".
  - The Badges tab has getting-started badges as a grid (earned in colour with the date, unearned grey with how to get them), then the milestones as a list. Each milestone shows its level badges (earned in colour) and a progress bar to the next level, e.g. `Net worth 64,200 / 100,000`; with all levels done it shows `All levels done`. Trophies are listed under Badges by season.
- **After the player's own actions** (trade confirmed, bet placed, cash-out, Kickabout game finished, practice started): call `check_my_achievements` quietly. For each earned item:
  - show a pop-up `🏅 <title>! +<reward> coins` for about 4 seconds, one after another when there are several
  - refresh the wallet
- **Bell:** `achievement` shows `🏅 <title>: +<threshold> coins`.
- **Opening the section** calls `my_achievements`, and pops anything in `earned_now`.
- **README:** an "Achievements" section, covering:
  - the rules in plain words
  - the SQL file to run
  - the one-off fresh-start file for Christmas
- [ ] **Test** (routes stub the RPCs):
  - The link shows for a signed-in player and stays hidden when the RPC is missing.
  - The signed-out teaser and its Sign in button.
  - All four tabs render items with progress `2 / 3`, the reward, the end text and done ✓.
  - The "Decided Monday morning" and "Starts with the new season" states.
  - The badge grid shows earned versus grey; a milestone shows `64,200 / 100,000` and its earned levels.
  - A trade confirmation calls `check_my_achievements` once and shows the pop-up text with `+35`.
  - The bell text for `achievement`.
  - Titles are escaped (`<b>`).
  - At 390 px there's no sideways scroll.
  - No page errors.
  - Existing tests still pass.
- [ ] Run (fail), implement, run all browser tests (ok), commit.
