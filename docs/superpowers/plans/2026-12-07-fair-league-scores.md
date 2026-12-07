# Fair League Scores Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Kickabout pays 5 coins a win. League results (weekly scores and the Classic table) leave out Kickabout and achievement coins, while the overall leaderboard still counts them.

**Architecture:**
- A helper, `bonus_coins(user, from, to)`, adds up the bonus coins a player earned in a period.
- A BEFORE INSERT trigger on `player_week_scores` recomputes `pct` with that week's bonus removed. `close_matchweeks` is not redefined, because three upgrade files already redefine it and a fourth copy would make re-runs riskier.
- `league_classic_table` subtracts the bonus earned since the player joined.

**Tech Stack:** Supabase Postgres (plpgsql), vanilla JS `index.html`, the existing SQL and browser tests.

**Spec:** `docs/superpowers/specs/2026-12-07-fair-league-scores-design.md`

## Global Constraints
- A Kickabout win pays exactly **5** Fan Coins, so at most **20** a day. Copy everywhere must say 5 and 20, never 25 or 100 for Kickabout. Bet and sale minimums of 25 are unrelated: leave them alone.
- **Bonus coins** are `game_plays.coins` plus `achievements_earned.reward`. Nothing else counts as bonus: trades, bets and cash-outs are trading.
- **Weekly score:** `pct = (week-end snapshot value − bonus earned in that week) / week-start snapshot value − 1`, ×100, rounded to 2 dp. Keep the existing clamp and the existing `value = 0 → 0` rule.
- **Classic %:** `(player_value − bonus earned since the season join) / join value − 1`, ×100, rounded to 2 dp. The join is `league_season_join_value`'s stint, or the season start for a stint already running then.
- **The window must match the snapshots exactly.** Find out from `take_portfolio_snapshots` and `backup-data.js` when a day's snapshot is taken and what it includes. A bonus counts in week W only if it landed after the week-start snapshot and is included in the week-end snapshot. Where that is ambiguous, leave the coin out of both weeks; never count it twice. Write the rule down in a comment.
- Already-saved scores are not recalculated. The overall leaderboard (`player_value`) is unchanged.
- SQL goes in a new `supabase-fair-1.sql`. It must be safe to run twice, wrapped in begin/commit, and byte-identical in `supabase-schema.sql`, with functions redefined in place. Use security definer, `search_path = public` and revoke/grant. The `bonus_coins` helper is internal, with no grant.
- It must still work before `supabase-achievements-1.sql`: if `achievements_earned` is missing, the bonus is Kickabout only (`to_regclass` plus dynamic SQL).
- Commit trailers: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`.

## Review Focus
1. **Re-run order.** Running `supabase-chat-1.sql` or `supabase-leagues-2.sql` again later must not silently undo the weekly-score fix. The trigger approach exists for exactly this, so check it.
2. **A player who earns only bonus coins and doesn't trade** scores 0.00% for that week, not a gain.
3. **A coin won late on Sunday:** it lands in exactly one week or in none, never two.
4. **A player who joined a league midweek:** the Classic % leaves out only the bonus earned since they joined.
5. **A database without the achievements tables:** scoring still works.

---

### Task 1: SQL: 5-coin wins, the bonus helper, fair weekly scores and Classic table
**Files:**
- Create: `supabase-fair-1.sql` and `tests/sql/fair-scores.test.sql`.
- Modify: `supabase-schema.sql`.

**Produces:**
- The Kickabout payout (the function at about schema:2075) pays `5`.
- `bonus_coins(p_user uuid, p_from timestamptz, p_to timestamptz) returns numeric`. It covers Kickabout coins whose play falls in the window (decide how to place a `game_plays` row in time, by `day` or `updated_at`, to match the snapshot rule) plus achievement rewards with `earned_at` in the window.
- A trigger `player_week_scores_fair`, BEFORE INSERT on `player_week_scores`, that sets `new.pct` using the week's bonus. It recomputes from the same two snapshots `close_matchweeks` uses (`week_end` and `week_end − 7`).
- `league_classic_table` redefined in place with the Classic % formula. Same signature, same columns, same grants.

**Tests:**
- [ ] A player with two Kickabout wins (10 coins) and a 20-coin achievement in the week, and no trades, scores 0.00 for the week.
- [ ] A player who traded +100 on a 2,000 start and also won 10 Kickabout coins scores 5.00.
- [ ] A Kickabout win pays 5. A second win of the same game the same day pays nothing.
- [ ] The Classic % leaves out bonus coins earned since joining, but not those earned before a mid-week join.
- [ ] A boundary case for a late-Sunday coin, following your documented rule.
- [ ] The trigger still fires after `supabase-chat-1.sql` is run again (Review Focus 1). Run that file inside the test, then close a week.
- [ ] Without `achievements_earned` (rename it inside the test transaction), scoring still works.
- [ ] The file runs twice.
- [ ] Every existing SQL test still passes. Update any that asserted 25-coin payouts, or week percentages that now include bonus coins, and explain each change.

- [ ] Run the new test and see it fail. Implement. Run the full SQL suite and see it pass. Commit.

### Task 2: Wording, README, and tests on the site
**Files:**
- Modify: `index.html` (lines ~1868, ~2130, ~2730 "rules" and "about" text, ~6435–6447 win messages), `README.md` (~111, plus a short note in the leagues section), and any browser or Node test that asserts "25 Fan Coins" for Kickabout.

**Changes:**
- [ ] Kickabout text says 5 per win and up to 20 a day.
- [ ] Win messages say "+5 Fan Coins".
- [ ] The Rules page and the README say league results use trading only. Kickabout and achievement coins still count toward your total and the leaderboard.
- [ ] The README notes: run `supabase-fair-1.sql` once, after `supabase-chat-1.sql`. It is safe to run twice.
- [ ] Grep for any other "25 Fan Coins", "100 a day" or "+25" Kickabout copy (emails included) and fix it.
- [ ] Run all browser tests and the Node suite, and see them pass. Commit.
