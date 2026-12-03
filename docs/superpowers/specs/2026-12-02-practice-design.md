# Practice games (paper trading): design

_2 Dec 2026. Agreed with the organiser (idea from a friend who day-trades); calls the builder made are marked "(builder's call)"._

## Why
New players learn by doing. After the "How PitchMarket works" box, a player can **start playing** or **practise first**: a short pretend season where they try Buy, Sell, Under and Over with levels using pretend coins. No hand-holding ("thrown to the wolves"). A little practice is free; more comes with Pro and Ultimate, which gives the paid plans something new.

## Goals
- On the welcome box: **Start playing** and **Practise first**. Practice can also be started later from the account box and from the Go Pro section (builder's call on exact spots).
- A **practice game**: one AI-written mini-season, about 5 matchdays, with pretend coins (2,000), played at the player's own pace in the browser. Each matchday: see the fixtures, trade (Buy, Sell, Under, Over with levels: the real rules, including one bet per club, no Under on a club you own, the bonus and the early-exit fee), then **Play matchday** to reveal results and move prices; levels settle as in the real game. At the end, a summary: final value and % change, best call, how many bets hit their target; then **Play again** (uses another game) or **Start playing**.
- **Limits (per UK week, Monday to Sunday):** signed out 1 taster (tracked in the browser), Free 1, Pro 5, Ultimate 10. Enforced by the database for signed-in players.
- Go Pro cards list it: Pro "5 practice games a week", Ultimate "10 practice games a week".

## Non-goals
- Practice touching real coins, holdings, bets, the leaderboard or leagues.
- Live AI per game; scenarios generated on demand.
- Guided step-by-step tutorials.

## Anti-goals
- Any way for practice to change a real balance or value.
- Signed-in players getting more practice games than their plan allows by clearing browser data.
- A scenario with impossible numbers (prices at or below 0, moves bigger than the real game ever makes).

## Approaches
- **A. AI-written scenarios shipped with the site, played in the browser, limit in the database (chosen).** Free to run, instant, checked before release; more scenarios can be added any time.
- B. A fresh AI scenario per game: new every time, but costs an AI call per game, slow to start, needs a server function and key, can't be checked. Rejected for now.
- C. Practice inside the real database with a separate wallet: heavy and risks mixing pretend and real coins. Rejected.

## How (decided)
- **Scenarios:** about 20 JSON files in `practice/scenarios/`, written with AI once and reviewed. Each has a title, 8 made-up clubs in one made-up league (fictional names, so nobody confuses them with real prices) with starting prices, and about 5 matchdays of fixtures with scores and each club's % price move, using the real game's style (wins up, losses down, bigger moves for upsets, draws small). A Node test checks every file: shape, every move between −25% and +25%, prices never reaching 0.01 or below, each club plays at most once per matchday (builder's call on exact bounds).
- **Engine:** a small pure JS module for the practice game's state and maths (`practice.js`), reusing the same formulas as the real trade box (value, bonus, fee, levels settling at the new price), tested with Node.
- **Limits:** a `practice_games` table (player, scenario, started at) and a `start_practice()` function: signed in only; counts the player's games this UK week against their plan (`user_tier`: free 1, pro 5, ultimate 10); if one is left, records it and returns the scenario id to play (one the player hasn't played recently) and how many are left; otherwise returns that none are left and when the week resets. A `my_practice()` function returns games left this week, for the buttons. The browser loads the scenario file by id.
- **Signed out:** one taster game, remembered in the browser; afterwards "Sign up to practise more".
- **The page:** a full-screen practice view (works on phones) styled like the site, clearly labelled **PRACTICE · pretend coins**, with an Exit button. When the player has no games left: "You've used your practice game this week. Pro gets 5 a week, Ultimate 10." with a link to Go Pro.
- SQL in `supabase-practice-1.sql` (safe to run twice), folded into `supabase-schema.sql`; before it's run, signed-in players see practice as unavailable, not an error.

## Left to the builder
Scenario titles and club names, exact layout of the practice view, wording, where the extra Practice entry points go, how "recently played" is chosen.

## Builder's calls (from the review before planning)
1. **Down-bets are live** (merged), so `practice.js` holds the shared pure formulas (value, bonus, fee, level checks) and the real trade box's preview uses the same functions, so they can't drift.
2. **Practice has no match locks and no gap between trades** (matchdays are simulated). All 8 made-up clubs allow Buy, Sell, Under and Over; the one-bet-per-club and no-Under-on-a-club-you-own rules, the stake minimum, the 25% bonus cap and the early-exit fee all apply as in the real game. Bets and shares carry across matchdays until cashed out, settled or the season ends (open positions are valued at the final prices).
3. **A game counts when it starts**, and progress is saved in the browser so the player can **resume** it (Continue practice) after closing the tab; only starting a new one uses a game.
4. **The signed-out taster** is tracked in the browser only and doesn't count against the first week after signing up; clearing browser data gives another taster, which is acceptable for pretend coins.
5. **Scenarios** are written with AI as part of the build and checked by the Node test plus a read-through before the pull request. They're fetched from the site like any file (not cached by the service worker's page rule).
6. **Scenario choice:** the one this player has played least recently (never-played first, random among ties); repeats are fine once all have been seen.
7. **Go Pro wording** follows the existing feature lines ("5 practice games a week", "10 practice games a week"); Free's card says "1 practice game a week".

## Change (3 Dec 2026, organiser): random every game
Pre-written storylines would make results guessable. Instead **every practice game is generated at random in the browser** when it starts, so nobody (not even the builder) knows what's coming and no two games are the same:
- 8 clubs drawn at random from a pool of about 60 made-up club names (AI-written, `practice/clubs.json`), with random starting prices; a club's price reflects its strength.
- 5 matchdays, every club once per matchday, no repeated pairing.
- Results drawn at random from the two clubs' strengths (the stronger club and the home side are more likely to win, upsets happen, about a quarter of games are draws), with realistic scores.
- Price moves follow the real game's style: wins up, losses down, bigger moves for upsets, draws small (within ±2%), all within ±25%, plus a little randomness.
- The generated season is saved with the game in the browser, so **Continue practice** resumes the exact same season.
- The database only records that a game was started (for the weekly limit); there are no scenario files to choose from.
This replaces the "Scenarios" bullet and builder's calls 5 and 6 above.
