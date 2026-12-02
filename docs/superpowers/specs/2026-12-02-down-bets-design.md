# Down-bets and levels: design

_2 Dec 2026. Approved by the organiser in conversation (idea from a friend who day-trades); calls the builder made are marked "(builder's call)"._

## Why
Today players can only make coins when a club goes **up**. A **down-bet** lets them back a club to fall, the way a trader "shorts" a stock. **Levels** (a target and a stop, set as prices) let a bet cash out by itself while the player is away, and reward calling the move in advance.

## Goals
- **Down-bets on league clubs.** A player puts coins on a club going down. Its value moves opposite to the price: if the price falls 11%, the bet is worth 111% of the stake; if it rises 11%, 89%.
- **Levels, optional, on down-bets and on up-bets.** A **target** price and a **stop** price, set when the bet is placed. Hitting either cashes the bet out automatically, at the moment the price changes.
- **Bonus for hitting the target:** normal winnings **plus** a bonus of the percentage move the player predicted.
- **Early-exit fee** for cashing out a bet with levels before either level is hit.
- Bets count in every portfolio value (leaderboard, leagues, snapshots, emails).

## Rules (agreed)
- **Where:** only **league clubs** (not Champions League clubs, not national teams). Those keep normal buy and sell only.
- **Value of a bet** with stake `S` placed at price `P0`, at price `P`:
  - Down-bet: `S × (2 − P/P0)`, never below 0. (Most you can lose: the stake. Most you can win: double, if the price went to 0.)
  - Up-bet (a buy with levels): `S × P/P0`.
- **Without levels:** a down-bet stays open until the player cashes out, at its current value, with **no fee** (like selling shares). Normal share buys and sells are unchanged and never have fees.
- **With levels** (target `T`, stop `X`, both prices, set when placing and **never editable**):
  - Down-bet: `T < P0 < X`. Up-bet: `X < P0 < T`.
  - **Target hit** (price reaches or passes `T`): cashes out at the new price's normal value **plus a bonus = stake × the predicted move** (`|T/P0 − 1|`), the bonus **capped at 25% of the stake**. The bonus uses the predicted move, not the actual one (a crash past the target pays the full normal winnings on the real price, plus only the predicted bonus).
  - **Stop hit** (price reaches or passes `X`): cashes out at the new price's normal value, no fee. Prices jump after matches, so a stop can fill beyond its level (stop at 85, price jumps to 92 → settles at 92); the site says so plainly.
  - **Cash out early** (neither hit): normal value **minus a fee of half the stop amount**, where the stop amount is the loss the bet would make at the stop price (`S × |X/P0 − 1|`). The fee applies whether the bet is winning or losing; the payout never goes below 0.
- **When levels are checked:** in the database, in the same step that changes the club's price (any path: auto-apply, admin approval, a price edit in admin), so nobody can race it. Each bet settles at the club's new price.
- **One bet per club; no Under on a club you own** (organiser's decision after the final review: "you can only place something on a club once, you can't bet both"). A player has at most one open bet on a club, Under or Over. No Under bet on a club the player owns shares in, and no buying shares in a club the player has an open Under bet on; selling is always allowed, and Over beside shares is fine (both gain together, no hedge). Without this, shares + Under (or Under + Over) with levels would earn a target bonus with no risk. Enforced in `place_bet` and `trade()`; the site shows the same message in place of the form.
- **Locks:** placing or cashing out a bet is refused while the club is locked for a match (the same rule as trading). Automatic cash-outs still happen when the price is applied.
- **The organiser's own accounts** follow the same rules (they're already hidden from the leaderboard).

## Non-goals
- Bets on Champions League clubs or national teams.
- Levels on normal share holdings (a buy with levels is an up-bet, measured in coins like a down-bet) (builder's call: shares are whole numbers and pooled per club, so levels can't attach to them cleanly).
- Editing or removing levels after placing.
- Borrowing, leverage or going below 0.

## Anti-goals
- **Racing a result:** nobody may place or cash out a bet between kickoff and the new price, or beat an automatic cash-out by hand.
- **Coins out of thin air** beyond the stated bonus: every payout is one of the formulas above, rounded to 2 decimal places, paid exactly once.
- **A bet vanishing from a player's value** anywhere values are shown or scored.
- **Bets surviving the season reset** (they're cleared with holdings).

## How (decided)
- **Approach A:** levels are checked inside the database, in the same step as the price change. Rejected: a scheduled job (delays let players act first), checking in the browser (only works while the page is open).
- Bets live in their own table (not mixed with share holdings) (builder's call), one row per bet: player, club, direction (`up`/`down`), stake, entry price, target, stop, opened and closed times, payout, how it closed (`cashed_out`, `target`, `stop`).
- Players open and close bets through database functions with the same checks as `trade()` (signed in, locks, the few-seconds gap between trades, enough coins, whole-coin stakes of at least 1, league clubs only) (builder's call on the stake minimum).
- Every portfolio value calculation (leaderboard, `player_value`, snapshots, league tables, email facts) adds open bets at their current value (no bonus, no fee).
- `supabase-season-reset.sql` also clears bets (closed and open), like holdings.
- A bell notification when a bet closes by itself ("Brentford hit your target: +28.6 coins").
- SQL in `supabase-bets-1.sql`, safe to run twice, folded into `supabase-schema.sql`; the site keeps working before it's run.

## The page
- **Trade box** (league clubs) has three options: **Buy**, **Sell** (both as now) and **Trade with levels** (agreed with the organiser). Trade with levels: pick **Under** (a down-bet) or **Over** (an up-bet), a stake in coins, and optional target and stop prices; a live preview shows where you'd land before confirming ("If Brentford reach 60: +28.6 (incl. +14.3 bonus). If they reach 85: −21.4. Cash out early: current value − 10.7 fee."). Under without levels is the plain down-bet; Over needs both levels (without levels it would just be a buy) (builder's call). Champions League clubs and national teams show only Buy and Sell.
- **Portfolio:** a **Your bets** list (club, up/down, stake, entry price, levels, current value, profit or loss) with **Cash out** (showing the fee, if any, and asking to confirm). Closed bets show briefly with how they closed.
- **Rules of trading** page and the help box: a short plain explanation (the organiser updates the Rules text in admin; the builder supplies suggested wording in the PR).
- Works on phones; all text escaped.

## Left to the builder
Table and function names, the exact trade-box layout and wording, notification text, how many closed bets the portfolio shows.

## Builder's calls (from the review before planning)
1. **League clubs** = `teams.league` in `epl, laliga, seriea, bundesliga, ligue1, championship, portugal, eredivisie, brazil` (the nine domestic leagues). Everything else (`championsleague`, `national`, any other key) can't take bets.
2. **One settlement point:** an `after update of price on teams` trigger settles bets whenever a league club's price changes, by any path (results, auto-apply, admin edits). Admin edits count the same as results.
3. **Prices near 0:** a down-bet at price 0 is worth 2× the stake. A target must be at least 0.01; the stop must be above the entry price for down-bets and below it (and at least 0.01) for up-bets.
4. **One shared value helper** for open bets, used by every value calculation (player value, leaderboard, snapshots, league join values, email facts), so they can't drift apart.
5. **Rounding:** value, bonus and fee are worked out exactly and the payout is rounded to 2 decimal places once.
6. **The few-seconds gap** covers trades and bets together (placing or cashing out a bet counts as a trade for the gap). Automatic cash-outs don't.
7. **Notifications:** new kinds for a bet hitting its target or stop, shown in the bell with the payout.
8. **Closed clubs** can't happen (bets are league-only; only Champions League clubs close).
