# Achievements design

_5 Dec 2026. Agreed in conversation and approved by the owner. Calls the builder (Claude) made are marked "(builder's call)". The challenge list and amounts are proposals the owner reviews with this doc._

## Why
Reward players who keep coming back and put in effort: a few coins and a badge for doing things in the game. Weekly challenges give a reason to return each week, and badges are something to collect and show friends.

## Goals
- An **Achievements** section with four kinds:
  - **Weekly:** different for each player but equally hard.
  - **Monthly:** the same for everyone.
  - **Season:** the same for everyone.
  - **Badges:** permanent.
- Each completed challenge, badge or milestone level pays **real coins** into the player's balance, so they count on the leaderboard. Only badges and milestone levels give a badge; challenges give a ✓.
- Progress is shown, e.g. "2 / 3 trades", and completing something is celebrated on the site and in the bell.
- A large pool of challenges, about 50 in all, so weeks rarely repeat.

## Non-goals
- No changes to real prizes. The owner will revisit them separately.
- No AI-chosen challenges yet; that can come with emails part 2.
- No editing the challenge list or amounts in admin. They're kept in one place in the SQL so they're easy to change later.
- Other players can't see your badges yet: no badges on the leaderboard or league tables.
- The Monday recap email won't mention achievements in this build. It's a small follow-up.

## Anti-goals: a failure even if it works
- **Faking progress for free coins.** All checks and payments happen in the database, from records the player can't write directly.
- **Paying twice** for the same challenge or badge, even when two checks run at the same moment.
- **Pro or Ultimate earning more,** or getting easier challenges. Every plan has exactly the same challenges and amounts.
- **A weekly hand that's easier for some players,** e.g. one player getting three easy ones.
- **A broken achievements check stopping trading or the nightly job.**

## Decided in conversation
- Rewards are small real coins with **no cap**. The owner's view: effort deserves the reward, and the amounts are small enough that good traders still lead.
- **Weekly:** each player gets their own set, drawn at random but balanced: **1 easy, 1 medium, 1 hard** each week (Monday to Sunday, UK time, the same weeks as the leagues).
- **Monthly and season challenges** are the same for everyone.
- **Badges** are permanent, earned once and kept through season resets.
- **How it's built: Approach A** (below).

## Approaches
- **A. Check from existing records (chosen).** Whenever the player opens the site or makes a trade, bet or Kickabout play, and also in the nightly job, the database works out progress from the tables it already keeps: trades, bets, game_plays, portfolio_snapshots, player_week_scores, h2h_fixtures, site_visits and practice_games. It pays the reward when something is done. This can't be cheated, doesn't change trading code, and a new challenge is just a new rule.
- **B. Count as things happen.** Counters would go up inside trade, bet and Kickabout functions. It's slightly more instant, but it touches the riskiest code in the game. Rejected.
- **C. Track it in the browser.** Easy to fake, so not acceptable for real coins. Rejected.

## The challenges (proposed; the owner can change them)

The amounts are a builder's call, kept as easy-to-change constants:
- weekly: easy 10, medium 20, hard 35
- monthly: 50
- season: 100–250
- badges: 10–50

### Weekly: one from each tier per player, each Monday
| Tier | Challenge |
|---|---|
| Easy (10) | Make 3 trades · Play Kickabout on 3 days · Visit on 4 different days · Trade in 2 different leagues · Play a practice game · Add 2 clubs to your watchlist |
| Medium (20) | Win Kickabout on 3 days · Place a trade with levels · Make 8 trades · Hold 5 different clubs at once · Sell a club for more than you paid · Beat the average week score of all players |
| Hard (35) | Kickabout every day this week (7-day streak) · Hit a target on a trade with levels · **Called it:** close an Under bet in profit · Finish the week up 3% or more · Win your H2H match · Top 3 week score in one of your leagues |

- **Draw rules (builder's call):**
  - A player's weekly set is drawn the first time they're checked that week, and then fixed.
  - Challenges that can't apply to that player are left out of the draw, e.g. "Win your H2H match" for someone who isn't in an H2H league.
  - A challenge drawn last week isn't drawn again this week when another one is free.
- **Week-score challenges** (beat the average, up 3%, H2H win, top 3 in a league) are decided when the week closes on Monday morning. Until then they show "Decided Monday morning".

### Monthly: the same 3 for everyone, drawn from this list on the 1st (50 each)
- Finish the month up 5%
- Make 25 trades
- Play Kickabout on 20 days
- Hit 3 targets with levels
- Win 3 H2H matches
- Be Player of the week in any league
- Close 3 Under bets in profit
- Trade in 5 different leagues

### Season: the same for everyone, counted from the season start
**Paid when reached:**
- Double up: total value reaches 4,000 coins (250)
- Trade in all 9 club leagues (100)
- 30-day Kickabout streak (150)
- Hit 10 targets with levels (150)
- Win 10 H2H matches (150)
- Player of the week 3 times (150)

**Trophies (badges, shown with the Badges), given at the season reset:** top 10 overall, a private league won, an H2H league won.
- These pay no coins, because the reset puts every balance back to 2,000 (builder's call).

### Badges: kept for ever, through every reset (owner's decision, 5 Dec)
Challenges pay coins and a ✓ only, with **no badge**. Badges are separate: small "getting started" ones and long-term **milestones** with a progress bar towards the next level. Every badge and every milestone level pays a few coins once.

**Getting started** (one-off, 10 coins each):
- First trade
- First Kickabout game
- First trade with levels
- First practice game
- Join a league
- Join an H2H league
- Add a club to your watchlist

**Milestones.** Each level is its own badge. The site shows progress to the next level, e.g. "Net worth 64,200 / 100,000".

| Milestone | Levels | Coins per level | Counts |
|---|---|---|---|
| Login streak (days in a row on the site) | 7 · 30 · 100 · 365 | 20 · 50 · 100 · 200 | all time; best streak |
| Net worth (total value) | 10k · 100k · 1M | 50 · 100 · 250 | current value, which resets each season |
| Trades made | 10 · 100 · 1,000 | 20 · 50 · 100 | this season (trades are deleted at the reset) |
| Kickabout wins (days won) | 10 · 50 · 250 | 20 · 50 · 100 | all time |
| Kickabout streak | 7 · 30 · 100 | 20 · 50 · 100 | all time; best streak |
| Targets hit with levels | 1 · 10 · 50 | 20 · 50 · 100 | this season |
| Called it (Under bets in profit) | 1 · 10 · 50 | 20 · 50 · 100 | this season |
| H2H wins | 1 · 10 · 50 | 20 · 50 · 100 | all time (results are kept) |
| Player of the week | 1 · 5 · 20 | 30 · 75 · 150 | all time |

- Levels already earned are kept, even when a season count starts again.
- "All time" counts start from launch, or from the Christmas fresh start (no backdating).

## How it behaves
- **Where:** a new **Achievements** link in the menu for signed-in players, like Portfolio. It opens a section with four tabs, Weekly · Monthly · Season · Badges. Each challenge shows:
  - its name
  - its reward
  - a progress bar with "2 / 3"
  - when it ends, e.g. "ends Sunday", "ends 31 Dec"
  - whether it's done (✓ and the date)

  Badges show as a grid: earned ones in colour, the rest greyed out with how to get them.

  Signed-out visitors see a short teaser ("Sign in to earn coins and badges") with the list of badges (builder's call).
- **When it checks:**
  - when the section opens
  - after the player's own trade, bet, cash-out, Kickabout play or practice start (the site asks the database to re-check)
  - for everyone in the nightly job, after the week closes
- **When something completes:**
  - the coins go into the balance at once
  - a bell notification (new kind `achievement`)
  - a short celebration pop-up on the site, e.g. "🏅 Called it! +35 coins"
- **Season reset:** badges and the record of what was earned stay. Weekly, monthly and season challenges for the new season start fresh. Coins earned earlier go with the balance reset, like everything else.
- **No backdating (owner's decision):** only things done after achievements go live count; nothing before launch earns badges or coins. Every rule counts from the later of the launch time (stored when `supabase-achievements-1.sql` is first run) and the start of the challenge's period.
- **Fresh start at Christmas (owner's decision):** right now only the owner is playing, so at the Christmas reset everything earned before it is cleared too. That includes badges, completed challenges and the weekly draws. This is a separate one-off file, `supabase-achievements-fresh-start.sql`, run once with the Christmas reset. The normal season reset keeps badges, as described above, for every later season.
- **Before the reset:** weekly and monthly challenges work as soon as this is live, apart from the ones that need a season, listed below.
- **Hidden accounts** (admin, organisers) can earn, but nothing changes on the leaderboard because they're hidden there anyway (builder's call).

## Decided after the builder check (builder's calls)
- **"Trade" means any trading action:** a buy, a sell, or placing a bet (`trades` rows plus `bets` placed). "Trade with levels" means a bet with a target and stop. This applies to the counts (3/8/25 trades, 100 in a season) and to "trade in N leagues".
- **Nothing only paying plans can do:** the price-alert challenge and the "Create a league" badge are replaced (above). Free, Pro and Ultimate face exactly the same list.
- **A Kickabout win is a day** on which you won at least one of the daily games, so "Win Kickabout on 3 days" can't be done in one sitting. A Kickabout play is a day with at least one finished game.
- **Counts the reset wipes are per season:** trades and bets are deleted at the reset, so "100 trades" means in one season. Kickabout plays are kept, so Kickabout badges count all time. The badge itself is kept for ever.
- **Before a season has started:**
  - Week-score challenges are left out of the weekly draw: beat the average, up 3%, H2H win, top 3 in a league.
  - The H2H and Player of the week monthly ones are left out of the monthly draw.
  - Season challenges show "Starts with the new season".

  They all join once `season_start()` is set, i.e. after the Christmas reset.

## Decided after the final review
- **H2H wins need real competition.** A win against your own last week (when you have no opponent that week) counts towards H2H achievements only in an H2H league with at least 3 members who count that week. This covers the weekly H2H win, the monthly hat-trick, the season's 10 wins and the H2H wins ladder. So nobody can farm wins in a league of one or two, and Pro or Ultimate players can't earn more by owning several. The weekly H2H win is only drawn for someone in an H2H league of 3 or more, joined before the Monday.
- **Minimums against easy harvesting.**
  - A bet counts for Targets hit and Called it only with a stake of at least 25 coins and a target (if it has one) at least 5% away from the entry price.
  - Called it also needs a real gain: a payout of at least 5% more than the stake, with or without a target.
  - A sale counts for "Sold high" only when it brings in at least 25 coins at a price at least 2% above the average cost.
  - The numbers are easy to change in one place.
- **Draws only offer what can be done.**
  - "Top 3 in a league" is only drawn for someone in a league of 4 or more, joined before the Monday.
  - Week-score challenges, and the monthly H2H and Player of the week ones, wait for the season's first matchweek (the first Sunday at least 7 days after the season start, the same rule the weekly scoring uses). So the reset week, which is never scored, never offers them, and a month only offers the monthly two once a matchweek is decided in it.
- **The nightly check goes player by player.** The nightly job draws the month first, then checks each active player in a short call of its own, so the site's checks and trades never wait behind the whole run, and one player's failure is only a warning. The one-call version stays for running by hand.
- **The Top 10 trophy needs play.** Only players who made at least one trade or bet in the season that's ending can get it, so players who never played and sit at 2,000 don't share 10th place.

## Constraints
- Follow the project's database rules:
  - security definer functions with `set search_path = public`
  - revoke from public, anon and authenticated, then grant only what's needed
  - a new `supabase-achievements-1.sql`, safe to run twice, folded identically into `supabase-schema.sql`
- The site must work before that file is run: the section hides or shows "coming soon", with no errors.
- **Never pay twice:**
  - each completed challenge is stored once (unique per player and challenge period)
  - payment happens in the same transaction as that row
- **Failures stay contained:**
  - a failure in the achievements check never undoes a trade, bet or Kickabout play
  - in the nightly job, the achievements sweep runs in its own step, so a failure there doesn't stop week closing or pairings
- UK time for weeks and months, the same as the leagues.
- Escape all text. Works at 390 px with no sideways scroll.

## Left to the builder
- Table layout and how the rules are written: one function per rule, or one set-based check.
- The exact pop-up look within the site's existing styles.
- Wording of challenge names and descriptions.
- How the draw is made random but fair, as long as it keeps the tiers and the "can't apply" exclusions.
