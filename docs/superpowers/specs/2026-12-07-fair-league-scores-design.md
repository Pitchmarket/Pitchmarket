# Fair league scores: smaller Kickabout coins, leagues ranked on trading

_7 Dec 2026. The owner picked option A ("yeah lets do a"). Anything marked "(builder's call)" was decided by the builder (Claude)._

## Why
Six reviewers looked at the site. Two of them found that bonus coins, not trading, decide who wins:
- Kickabout pays 25 per win, up to 100 a day. That is 700 a week, or 35% of a 2,000 starting portfolio.
- A full set of weekly achievements is worth about 3% more.

So a weekly league goes to whoever plays the most puzzles. The owner wants the coins to keep counting, but much smaller, and wants the league results to be fair.

## Decided
- **Kickabout pays 5 Fan Coins per win** instead of 25, so at most 20 a day. All the wording that says 25 or 100 changes to match.
- **League results are worked out from trading alone.** Coins from Kickabout wins and from achievement rewards still go into your balance, and still count on the overall leaderboard. They are left out of:
  - the weekly score (`player_week_scores`), which drives the Classic weekly table, Player of the week, H2H results, the weekly chat posts and the email lines that use it;
  - the Classic league table's "% since joined" (builder's call). It is a league standing too, so it follows the same rule. Without this, someone could top the table on puzzle coins alone.
- **The formula.** Bonus coins are the Kickabout coins plus the achievement rewards earned in the period:
  - weekly score % = (week-end value − bonus coins earned that week) ÷ week-start value − 1
  - Classic % = (value now − bonus coins earned since joining this season) ÷ join value − 1
- **Earlier weeks are not recalculated** (builder's call). Scores already saved stay as they are. The Christmas reset starts everyone fresh anyway.

## Non-goals
- Prize terms (the owner said to forget them for now).
- Changing achievement reward sizes.
- Changing the overall leaderboard, which still ranks by total value.

## Anti-goals
- A weekly score that counts a coin in the wrong week. The bonus window has to match the snapshot window exactly. If a coin can't be placed in a week with certainty, it counts in neither week, never in both (builder's call).
- Breaking nightly week-closing.

## Approaches
- **A. Take the bonus coins off the end value when scores are worked out (chosen).** The coins are already recorded: `game_plays.coins` by UK day, and `achievements_earned.reward` with `earned_at`. Nothing new has to be stored.
- **B. Keep a separate "bonus wallet" that the leaderboard adds in.** Rejected: it means a lot of changes to trading and balances.
- **C. Only cut the coins to 2 a win.** This was the owner's option B. Rejected, because the owner picked A.

## Constraints
- Changes ship in a new `supabase-fair-1.sql`, safe to run twice, folded into `supabase-schema.sql` using the usual pattern.
- The page wording changes in `index.html`: the Kickabout section, help, Rules of trading, and the win messages.
- README is updated too.
- Tests use the existing SQL and browser tests.
