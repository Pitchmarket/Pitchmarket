# PitchMarket

**Trade the table.** PitchMarket is a free-to-play simulated stock exchange for football clubs. Every player starts with 2,000 Fan Coins, buys and sells shares in clubs and national teams, and competes on a season-long leaderboard. Prices move after real match results.

Live at **https://pitchmarketgame.com** (GitHub Pages with a custom domain; the old `pitchmarket.github.io/Pitchmarket` address redirects there).

> PitchMarket is a simulation for entertainment. Prices are not real quotes and Fan Coins have no cash value.

## How it works

```
football-data.org ──► update-prices.js (GitHub Actions, every 6h)
                            │  asks an AI (Gemini / Claude) how far
                            │  each team's price should move
                            ▼
                     Supabase: match_events (pending)
                            │
          auto-apply (≤ 8%) │  or  admin approves in admin.html
                            ▼
                     Supabase: teams.price ──► index.html
```

| Part | What it is |
|---|---|
| `index.html` | The public site: markets, explorer, trading, portfolio, watchlist, price alerts, leaderboard, Pro tiers. One self-contained page (inline CSS and JS, Chart.js and supabase-js from a CDN). |
| `admin.html` | Admin dashboard: manage teams and leagues, edit site content (stored in `site_settings`), and approve or reject AI-proposed price moves. | The **About, Rules, Risk, Privacy, Terms & Refund pages** block edits the six pages the footer links open (`#about`, `#rules`, `#risk`, `#privacy`, `#terms`, `#refunds`).
| `sw.js` | Service worker. Pages are always fetched fresh when online, so an update shows on the next load; the last good copy is used only offline. Code libraries from the CDNs are kept after the first visit. Supabase data is never served from it. Bump `VERSION` in it to throw away old saved copies. |
| `update-prices.js` | Node script that fetches finished matches, prices them with an AI and writes proposed moves to `match_events`. |
| `.github/workflows/update-prices.yml` | Runs the updater every 6 hours (UTC) and on demand. |

There is no build step. The HTML files are deployed as-is.

## Backend (Supabase)

The site uses [Supabase](https://supabase.com) for auth and data. The browser uses the **public (anon/publishable) key** that is in both HTML files. That key is meant to be public, so all security comes from Row Level Security (RLS) and the database functions.

**Tables:** `teams`, `profiles`, `holdings`, `trades`, `watchlist`, `price_history`, `notifications`, `site_settings`, `match_events`

**Functions (RPC):** `trade`, `get_leaderboard`, `approve_match_event`, `auto_apply_match_event`, `clear_read_notifications`, and the Champions League admin functions `admin_ucl_knock_out`, `admin_ucl_crown`, `admin_ucl_close_refund`, `admin_ucl_reopen`, `admin_ucl_non_entrants`

**Schema:** [`supabase-schema.sql`](supabase-schema.sql) has every table, RLS policy, function and trigger. Browser errors players hit are reported to `client_errors` (at most 5 per visit, repeats counted) and listed in admin under **Errors**. Text edited in admin may use simple formatting (bold, italics, line breaks, links); anything else, including scripts and `javascript:` links, is stripped before it reaches the page. Run it in the SQL Editor of an empty Supabase project to set up your own copy of the backend. When you change the live database, update this file in the same pull request.

**Older migration files:** each `supabase-*.sql` file was run once on the live database when its feature shipped. Once `supabase-bets-1.sql` has run, don't re-run `supabase-ucl-stages.sql`, `supabase-pro-1.sql`, `supabase-names-and-leaderboard.sql`, `supabase-trade-cooldown.sql`, `supabase-price-lag-lock.sql`, `supabase-security-fixes.sql`, `supabase-leagues-1.sql`, `supabase-leagues-2.sql`, `supabase-daily-kickabout.sql`, `supabase-kickabout-2.sql` or `supabase-linkup-2.sql`, even though they say they're safe to run again: each would put back an older version of something a later file changed (notification kinds, `trade()` rules, the leaderboard). If you re-run `supabase-leagues-2.sql` by mistake, it removes the weekly chat posts and makes creating leagues Pro and Ultimate only again: run `supabase-chat-1.sql` again, then `supabase-leagues-3.sql`. If you re-run `supabase-daily-kickabout.sql`, `supabase-kickabout-2.sql` or `supabase-linkup-2.sql` by mistake, the 25-coin Kickabout payout comes back. Fix it by running the later Kickabout files again, in this order, starting from whichever file you re-ran and finishing with `supabase-fair-1.sql`: `supabase-daily-kickabout.sql`, then `supabase-kickabout-2.sql`, then `supabase-linkup-2.sql`, then `supabase-fair-1.sql`. (Running `supabase-fair-1.sql` on its own is not enough.) Re-running `supabase-leagues-1.sql` now stops with an error and changes nothing. `supabase-schema.sql` always has the current version.

## Running locally

Open `index.html` (or `admin.html`) in a browser, or serve the folder:

```bash
npx serve .
```

⚠️ Both pages are wired to the **production** Supabase project. Anything you do while signed in, such as trades or admin edits, changes live data. Use a separate test account, and never approve price moves or edit content in admin unless you mean to.

To point the site at a different Supabase project, change `SUPABASE_URL` and `SUPABASE_ANON_KEY` near the top of each HTML file.

### Running the price updater

```bash
npm install
export FOOTBALL_DATA_API_KEY=...
export SUPABASE_URL=...
export SUPABASE_SERVICE_ROLE_KEY=...   # bypasses RLS: never commit it or put it in HTML
export GEMINI_API_KEY=...
node update-prices.js
```

Requires Node 22, the same version the workflow uses.

## Configuration

The workflow reads these as **GitHub Actions secrets** (Settings → Secrets and variables → Actions):

| Secret | Required | Notes |
|---|---|---|
| `FOOTBALL_DATA_API_KEY` | yes | From [football-data.org](https://www.football-data.org) |
| `SUPABASE_URL` | yes | Same URL as in the HTML files |
| `SUPABASE_SERVICE_ROLE_KEY` | yes | Supabase → Settings → API. **Not** the anon key. |
| `GEMINI_API_KEY` | if `AI_PROVIDER=gemini` | From [aistudio.google.com](https://aistudio.google.com) (free tier) |
| `ANTHROPIC_API_KEY` | if `AI_PROVIDER=claude` | From [console.anthropic.com](https://console.anthropic.com) |

Optional settings (set in the workflow's `env:` block):

| Variable | Default | Purpose |
|---|---|---|
| `AI_PROVIDER` | `gemini` | `gemini` or `claude` |
| `GEMINI_MODEL` | `gemini-3.6-flash` | Gemini model name |
| `CLAUDE_MODEL` | see `update-prices.js` | Claude model name |
| `LOOKBACK_DAYS` | `3` | How far back to look for finished matches |
| `AI_BATCH_SIZE` | `10` | Matches priced per AI call (1–25) |
| `AI_MIN_GAP_MS` | `4500` | Minimum gap between AI calls. Raise it if you see HTTP 429. |
| `AI_MAX_RETRIES` | `4` | Retries per AI call |
| `AI_FAIL_STREAK_ABORT` | `4` | Stop the run after this many AI failures in a row |
| `AUTO_APPLY` | `false` (workflow sets `true`) | Apply small moves without admin approval |
| `AUTO_APPLY_MAX_PCT` | `8` | Moves bigger than this always wait for approval |

### Manual runs

Go to Actions → **Update PitchMarket prices** → **Run workflow**. You can override `lookback_days`, `ai_min_gap_ms` and `ai_batch_size` for that run. For example, use `lookback_days: 14` to catch up after fixing team names.

## Common tasks

**A club's matches are being skipped ("no team matched").**
The run summary at the end of the workflow log lists every unmatched name, already formatted as alias lines. Either rename the club in admin to match the feed, or add the line to `NAME_ALIASES` (or `UCL_ALIASES` for Champions League) in `update-prices.js`.

**Adding a league.**
Add the team rows in admin (with a new league key). If prices should update automatically, also map the football-data.org competition code to that key in `COMPETITIONS` in `update-prices.js`.

**Front page words not changing (hero, section headings, asset class cards).**
The plain-football wording is the built-in default. Anything saved in admin under **Hero**, **Section headings**, **Asset class cards** or **Brand, nav links & hero buttons** overrides it, so an older saved version keeps showing the old jargon. To update: open admin, then Hero: Eyebrow `FREE FOOTBALL TRADING GAME`, Lines `Back your clubs.` / `Beat your mates.` (leave the third blank), Subhead `Buy shares in clubs with 2,000 free coins. Prices move after every real match — win, and your clubs go up. Top the table with your mates in a private league.`, Stats `2,000` / `Free coins to start`, then `—` / `Clubs to back` (filled in live; a hero still saved with the old `Listed clubs & teams` / `Markets covered` stats shows these new stats automatically), then `Free` / `Leagues with your mates`. Section headings: Market indices eyebrow `THE LEAGUES`, Title `Pick a league`, Description `Every competition in one place. See how its clubs are doing, then back the ones you rate.`; Asset classes eyebrow `WHAT YOU CAN BACK`, Title `Two ways to play`. Asset class cards: two cards, **Club shares** and **Champions League runs** (keep the icon codes `EQ` and `CL` so the live figures fill in); delete the old Club equities, National team bonds and Continental campaigns cards. Brand, nav links & hero buttons: `Play free` and `How it works`. Press Save on each block. Or remove the saved `hero`, `classes`, `sections` and `brand` rows from `site_settings` to go back to the defaults.

## Transitions

- **Toggle squash and origin-aware menus:** switches squash as the knob slides; the theme menu and price alerts grow out of the button that opened them. **Tap pill glide:** the active-tab marker glides between tabs (`pillInit`).
- **Hold to confirm:** Cash out, Delete league, Leave league, Remove member and Delete chat message need a press-and-hold. Each hold time is the `ms` in its `bindHold` call.
- **Magnetic buttons** (`magnetize`): with a mouse, Play free, the Go Pro plan buttons and the trade box button drift towards the pointer. **Skeleton handoffs** (`skelSwap`): grey placeholders crossfade into the data once it loads.
- **Search expand:** the magnifier in the Market header widens into a club search (`searchClubs`). Choosing a club switches to its league tab, flashes its row and, signed in, opens its trade box.
- With reduced motion turned on in the device settings, every effect is off. A hold still needs holding, with a plain bar.

## Daily Kickabout

Four daily football games on the main page: **Scouted** (guess the player from league, team, nationality, age and position), **Journeyman** (guess the player from their career, one club at a time), **Link-Up** (connect two players through teammates using at most 6 players) and **Ball Knowledge** (four questions, win with 3 right). Everyone gets the same puzzles each day, and a new day starts at midnight UK time. Each win pays 5 Fan Coins, once per game per day, so 20 a day at most. League tables and weekly results count trading only. Kickabout and achievement coins still add to your total and the overall leaderboard.

- **Player data**: `import-players.js` runs every Monday from `.github/workflows/import-players.yml`. Current squads come from football-data.org (the same feed and key as the price updater), so every player is listed at their real club. Each squad player is matched to [Wikidata](https://www.wikidata.org) (CC0) by birth date and name, for fame, continent and club-by-club careers. Clubs are linked to Wikidata in `teams.wikidata_id`; if one is linked wrongly, set it by hand and the importer won't overwrite it. Every squad player in the nine leagues is kept, including players at clubs that aren't listed for trading (they show under the club's own name); the run log lists those clubs, and if one should be on the site, add an alias in `update-prices.js` (`NAME_ALIASES`). Senior national-team spells go to `player_intl`, so Link-Up counts international teammates as well as club teammates and current squad-mates. Wikidata lists national teams for only some players, so each player's English Wikipedia infobox (`national_team` / `national_years`) is read too; if Wikipedia can't be reached, the run carries on with Wikidata's.
- **Puzzles and coins** are handled in the database: `daily_puzzle()` makes each game's puzzle for the day (Ball Knowledge questions come from `make_question()`, Link-Up pairs from `teammates_of()`), `kickabout_guess()` checks guesses and pays out, and `kickabout_state()` returns what the page shows. Answers, careers and quiz answers can't be read from the page until a player has finished.

## Plans and payments

Pro ($1.99 a month or $20 a year) and Ultimate ($4.99 a month or $50 a year) are paid through Stripe. Nothing paid changes trading, coins or the leaderboard: the plans add things like more watchlist slots (2 Free, 5 Pro, 15 Ultimate), price alerts, Pro skins and a badge on the leaderboard.

- The site's buttons open Stripe **Payment Links**. After a purchase, Stripe tells the `stripe-webhook` Edge Function (`supabase/functions/stripe-webhook/`), which records the subscription in the database. Every limit is checked in the database, so a plan can't be faked from the browser.
- Admin → **Plans & Payments** sets payments to Off, Test or Live, holds the links and the customer portal link, lists who has a plan, and gives or takes away a free plan.
- The nightly backup also saves each player's portfolio value for Pro's portfolio history, once the Christmas reset has started the season.

**Setting it up:** follow [docs/stripe-setup.md](docs/stripe-setup.md), step by step. It starts in Stripe test mode (no real money) and ends with a checklist for going live. The database part is `supabase-pro-1.sql`, which has already been run on the live database: don't run it again (Part 1 of the guide only checks it).

Tests: the webhook's logic in `tests/stripe-plan.test.mjs`, the database side in the SQL tests, and the plan pages in `tests/browser/plans.mjs`, `admin-plans.mjs` and `skins.mjs`. How to run them is under Tests below.

## Private leagues

Anyone can create a private league: a player can own 1 on the free plan, 3 on Pro and 5 on Ultimate (leagues already owned above the limit after a downgrade are kept; only new ones are refused). Anyone can join with the league's link or code (up to 10 leagues each, 20 players per league). The owner's **Copy link** and **Share** buttons give a link like `https://pitchmarketgame.com/#join=CODE`: opening it signed in joins straight away; signed out, it shows the league's name and asks the player to sign up or sign in, then joins after their first sign-in (the code is kept in the browser for 7 days). The owner can kick a player, which also gives the league a new code, and Ultimate owners can brand their league. Everything is under the **My leagues** tab in the Leaderboard section.

- **Classic** leagues rank members by the percentage they have gained since joining. **Player of the week** is whoever gained the highest percentage that week. Weeks run Monday to Sunday, UK time. League tables and weekly results count trading only. Kickabout and achievement coins still add to your total and the overall leaderboard.
- Results are stored by the nightly backup job (03:23 UTC), after it has saved a good snapshot, so a week's result appears on Monday morning. A week with no Sunday snapshot (the job failed, or ran after 06:00 UK time on Monday) has no result.
- Scoring starts with the first full week after the Christmas reset records the season start. Don't record the next season's start by hand: doing so early stops the current season's remaining weeks closing. Only run the reset.
- **H2H** (head-to-head) leagues pair members up each week. Each player's week score is the % their portfolio gained that week; the higher score gets 3 points, an equal score (to 2 decimals) 1 point each, the lower 0. The table ranks by points, then total week score %. With an odd number of players, one plays their own previous week (0% if they had none). Everyone plays everyone once before anyone meets again, and nobody plays their own last week two weeks running if it can be avoided; otherwise the pairs are random.
- H2H pairings for a week are made on its Monday morning by the nightly job, for members who joined before that Monday and have a portfolio value saved for the Sunday before. Someone who joins midweek starts the next week. If a player leaves or is kicked midweek they get no result that week, and their opponent plays their own previous week instead. Rejoining in the same season keeps a player's record. A week with no result (no Sunday snapshot) gives no points, and the reset starts H2H tables afresh and cancels the week in progress.

**Setting it up:** run `supabase-leagues-1.sql` in the SQL Editor after `supabase-pro-1.sql` (and before the reset), then `supabase-leagues-2.sql` (after `supabase-practice-1.sql`) for H2H leagues. `supabase-schema.sql` includes them. Run `supabase-chat-1.sql` only after both; don't re-run either once it has run, because they would remove the weekly chat posts. Until `supabase-leagues-2.sql` has run, choosing H2H shows "Only Classic leagues can be created for now." and H2H goes back to "Coming soon".

**Fair scores:** run `supabase-fair-1.sql` once in the SQL Editor, after `supabase-chat-1.sql` (safe to run twice; `supabase-schema.sql` includes it). It makes a Kickabout win pay 5 and takes Kickabout and achievement coins out of weekly scores, Player of the week, H2H and the Classic table. Weeks already scored are not recalculated. The site update and the SQL can go live in either order; in the short gap between them the "+5" message may not match the payout, which is harmless. If the Rules page was ever saved in admin, the live copy is stored in the database and does not pick up the new text by itself: open admin, go to **About, Rules of trading & Risk disclosure pages**, find the sentence "Each Kickabout game won pays 25 Fan Coins, once per game per day, up to 100 Fan Coins a day." on the Rules page, replace it with "Each Kickabout game won pays 5 Fan Coins, once per game per day, up to 20 Fan Coins a day. League tables and weekly results count trading only. Kickabout and achievement coins still add to your total and the overall leaderboard.", then press Save.

**Free leagues and invite links:** run `supabase-leagues-3.sql` once in the SQL Editor, after `supabase-fair-1.sql` (safe to run twice; `supabase-schema.sql` includes it). It lets every player own leagues (1 free, 3 Pro, 5 Ultimate) and adds `league_invite_preview`, which shows a link's league name before sign-in. If you re-run `supabase-leagues-1.sql` or `supabase-leagues-2.sql` later, run `supabase-leagues-3.sql` again, or creating leagues goes back to Pro and Ultimate only. Until it has run, a signed-out invite link says "You've been invited to a league" without the name, and a free player who presses Create sees the server's Pro-only message. If the About or Rules page was ever saved in admin, the live copy does not pick up the new wording by itself: in admin's **About, Rules of trading & Risk disclosure pages**, on the About page replace "Pro and Ultimate members can create private leagues; anyone can join one with its invite code," with "Anyone can create a private league (1 on the free plan, 3 on Pro, 5 on Ultimate) and anyone can join one with its invite link or code,", and on the Rules page replace "price alerts, private leagues and visual themes" with "price alerts, more private leagues and visual themes", then press Save.

**Earned themes:** run `supabase-earned-themes-1.sql` once in the SQL Editor, after `supabase-fair-1.sql` (safe to run twice; `supabase-schema.sql` includes it). It makes the Gold theme something players earn by finishing a week in the top 10% of all players' week scores (the same trading-only score leagues use, above 0; ties share a place; with few players the week's best always qualifies). Weeks already scored count, and once earned Gold stays, across season resets too. Hidden accounts aren't counted, but can still earn it. The site asks `my_earned_themes()` on each visit; until the file has run, Gold stays a free Classic theme, so the site update and the SQL can go live in either order. A player who had Gold picked without earning it goes back to Auto; an earner who signs out gets Gold back when they sign in again on that device. The picker shows players how they did in their latest scored week.

**Privacy policy and age line:** the footer has a **Privacy** link (`#privacy`), and creating an account needs the "I'm 13 or over and I've read the Privacy policy" box ticked (saved on the account as `age_13_plus`). No SQL to run. The policy's text is edited in admin like the other pages; footer links and pages saved in admin before this get the Privacy link and page added automatically. If the Rules page was ever saved in admin, add this sentence to its end and press Save: "Players must be 13 or over, and players under 18 need a parent's or guardian's permission to buy a paid plan." The policy is a plain-English draft, not legal advice: keep it true to what the site does (update it before adding an ad network, a new email or AI provider, or a delete-account button). PitchMarket is run from New York, so no UK ICO fee is needed; the policy still explains UK and EU players' rights.

**Terms and refunds:** the footer has **Terms** (`#terms`) and **Refunds** (`#refunds`) links, the sign-up box reads "I'm 13 or over and I agree to the Terms and Privacy policy", and the Go Pro section says "Cancel any time. Changed your mind? Full refund within 14 days of your first payment." with links to both. No SQL to run; footer links and pages saved in admin earlier get them added automatically. The refund policy promises a full refund within 14 days of a first payment (or of a yearly renewal): to give one, open Stripe, **Customers**, the player, the subscription, **Cancel subscription**, choose **Immediately** and tick **Refund last payment** (full). A refund made only from **Payments** leaves the plan running, and it renews. The Terms also promise a reminder email before a yearly plan renews (turn on Stripe's upcoming-renewal emails, see docs/stripe-setup.md Part 5) and 30 days' notice of a price change (email every subscriber before changing a price). The Terms say PitchMarket is run from New York and governed by New York law. Before going live, it's good practice to add who runs it (a name or business name and a contact address, which can be a PO box), since UK and EU buyers expect a seller's identity. The Risk page now says season prizes are given for leaderboard places; if it was saved in admin, update it to match. Both pages are plain-English drafts, not legal advice: keep them true to how the game and Stripe are set up (for example the 3-day grace on failed payments, cancel at end of billing period).

Tests: the database side in `tests/sql/leagues*.test.sql` and `tests/sql/h2h*.test.sql`, and the pages in `tests/browser/leagues.mjs`, `tests/browser/league-link.mjs` and `tests/browser/h2h.mjs`.

## Champions League stages

Champions League clubs are traded on a run through the competition. When a match decides a stage, the price job works out who goes through and who is out, and the move for the deciding match changes:

- **Through to the next round:** the AI's move for that match is boosted, by more the further the club goes: last 16 ×1.2, quarters ×1.5, semis ×2, final ×2.5, winners ×3. Only rises are boosted; a fall stays as the AI suggested.
- **Out** (25th to 36th in the league phase, or losing a play-off, a knockout tie or the final): the price goes to 0 and trading closes. Holders keep shares worth nothing.
- **Winners:** the boosted move is applied, every holder is paid out at the new price, and the whole Champions League closes for the season.
- **9th to 24th** (the play-off) gets no boost, and the match is priced like any other.

If the feed can't settle a result for certain (missing extra-time or shootout numbers, say), no stage is proposed: the match is priced as a normal one, but it never applies on its own. It waits in **Price Approvals** with a note saying why ("Stage not worked out: …"); check the result and use **Knock out** or **Crown winners** on the Teams tab if needed. On the last league-phase matchday the job also waits until the league table has counted every match before it proposes anything.

Stage results never apply on their own under the 8% rule. They wait in admin → **Price Approvals** with a banner per club (e.g. "Arsenal (UCL) through to the semis: AI +10% ×2 = +20%"). **Approve** applies the stage. **Reject stage (apply as a normal match)** applies the AI's own moves with no boost, no 0, no close and no pay-out. Anything you haven't reviewed applies itself, as proposed, 12 hours after it was found, whether or not `AUTO_APPLY` is on.

On the Teams tab, Champions League clubs have buttons for when the feed gets it wrong or a new season starts:

- **Knock out** sets an open club to 0 and closes trading.
- **Crown winners** pays every holder of that club at its current price and closes the whole Champions League. Any other club still open then closes with no payout, and its holders keep frozen shares, so the confirm (and a winners card in Price Approvals) lists them: knock out the beaten finalist, and use **Close and refund** on any club that never entered, before you crown.
- **Reopen** puts a closed club back on sale at the price you enter, for the new competition. Any shares still held in it are removed.
- With the Champions League filter selected, **Not in this season's competition** lists open clubs with no fixture and no Champions League match since 1 July. **Close and refund** pays each holder back at the current price and closes the club.

Each button asks you to confirm first, in a plain sentence of what will happen.

**Setting it up:** run `supabase-ucl-stages.sql` in the SQL Editor after `supabase-leagues-1.sql`. Safe to run twice. The site and admin still load before it has run; the stage parts just don't show. It must be run before the last league-phase matchday (late January 2027): until then the matches that decide a stage can't be saved, so they stay out of Price Approvals.

Tests: the stage rules in `tests/ucl-stages.test.mjs` and `tests/ucl-updater.test.mjs`, the database side in the SQL tests, closed clubs on the site in `tests/browser/ucl-closed.mjs`, and the admin side in `tests/browser/admin-ucl.mjs`.

## Weekly emails

Two emails a week, sent through [Resend](https://resend.com) from `no-reply@pitchmarketgame.com` (replies go to `support@pitchmarketgame.com`):

- **Monday recap**, from 07:00 until 21:00 UK time: how the player's week went (their portfolio and the clubs they hold), plus any site news set in admin.
- **Thursday preview**, Thursday 18:00 to midnight UK time, with a catch-up on Friday 07:00–14:00: the coming games for the clubs the player holds.

- **Consent:** only players who said yes get them. New players can tick a box when signing up (unticked by default); signed-in players are asked once by a banner, and can change either email at any time in **Email settings** (`/#email-settings`). Every email has an unsubscribe link, which opens a small box on the site (`/#unsubscribe=<token>`) whose button POSTs to the `email-link` Edge Function (`supabase/functions/email-link/`); mail apps' one-click unsubscribe (the `List-Unsubscribe` header) POSTs to the function directly. Unconfirmed sign-ups are never emailed.
- **When:** `.github/workflows/send-emails.yml` runs `send-emails.js` every hour at 17 minutes past, through the send windows (UK time): the recap on Monday 07:00–20:59, the preview on Thursday 18:00–23:59 with a Friday 07:00–13:59 catch-up. GitHub often runs scheduled jobs late or skips them, so hourly runs make sure the email still goes out that day; runs outside the window do nothing. A player gets each email at most once a week, and only when there's something worth saying.
- **The voice:** an AI (the same Gemini as the price updater, using the existing `GEMINI_API_KEY` secret, so there's nothing new to add) writes each email's subject and opening lines in a friendly "matey banter" style: light rivalry, never mocking, no swearing, no pressure to buy or sell, nothing about real money. It only uses the numbers in the player's own data; if it makes one up, adds a link, runs long, or the AI is down, that email uses the plain template wording instead. The email always goes. Each run's log ends with how many used each, and why.
- **Achievements:** before each recap, the job brings the player's achievements up to date, so the recap's achievements box is current. If that fails for a player, their email still goes.
- **Limits:** Resend's free plan sends 100 emails a day, password resets included. The job keeps 20 of those free for password resets and skips anyone past the limit. A recap they miss isn't sent later; a preview they miss on Thursday goes in the Friday catch-up, if there's room then. Admin warns once more than 80 players get the recap: upgrade Resend then, and raise the daily limit in admin.
- **Kill switch:** admin → **Emails** → **Send the weekly emails**. It starts off; while it's off nothing is sent except tests. The same tab sets the site news, the daily limit and the number kept free, and shows who's opted in, how many went today and the last 10 runs.
- **Test:** Actions → **Send PitchMarket emails** → **Run workflow**, pick the email, and put a player's address in `test_to`. It goes to that address only, marked `[Test]`, with the AI wording.
- **Plain wording only:** tick `no_ai` when running the workflow by hand (or run `node send-emails.js recap --no-ai`) to skip the AI for that run.

**Setting it up:** follow [docs/email-setup.md](docs/email-setup.md), step by step. The database part is `supabase-emails-1.sql` (run after `supabase-ucl-stages.sql`), then `supabase-emails-2.sql` once, in the Supabase SQL Editor (it adds the achievements box and is safe to run twice). The workflow needs two more GitHub secrets, `RESEND_API_KEY` (a Resend key with sending access) and `EMAIL_LINK_SECRET` (a long random value, the same as the `email-link` function's secret), as well as `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`.

Tests: the email content in `tests/email-moments.test.mjs` and `tests/email-render.test.mjs`, the AI wording and its checks in `tests/email-ai.test.mjs` (with a stand-in AI, never a real one), the sender in `tests/send-emails.test.mjs`, the unsubscribe links in `tests/email-token.test.mjs` and `tests/email-link.test.mjs`, the database side in the SQL tests, and the pages in `tests/browser/emails-site.mjs` and `tests/browser/admin-emails.mjs`.

## Visitor stats

Admin → **Stats** shows how many people visit, where they come from and how often your players come back: visits today, this week and this month, a 30-day chart, the top countries, and each signed-in player's recent visits (**Regular**: 3 or more of the last 7 days; **Drifting**: no visit for a week).

- A visit is one browser tab in a 30-minute window. The country is worked out in the visitor's browser from its time zone. No IP address, cookie or identifier is stored, and signed-out visitors are only counted, never identified.
- Admin accounts and accounts hidden from the leaderboard aren't counted.
- **Setting it up:** run `supabase-stats-1.sql` in the SQL Editor. Safe to run twice.

## Down-bets and levels

Players can bet on a league club going **down** as well as up. In a league club's trade box, **Trade with levels** sits next to Buy and Sell (Champions League clubs and national teams have Buy and Sell only):

- **Under** backs the club to fall. A stake of S coins at price P0 is worth `S × (2 − P/P0)` at price P, never below 0: each 1% the price falls adds 1% to the bet, each 1% it rises takes 1% off.
- **Over** backs the club to rise: worth `S × P/P0`. It always needs levels (without them it would just be a buy).
- **Levels** are an optional target and stop, set as prices when the bet is placed and never changed (both or neither). Under: target below the price, stop above. Over: the other way round.
- **Target hit:** when a price change reaches or passes the target, the bet pays out by itself at the new price plus a bonus of `S × |T/P0 − 1|` (at most a quarter of the stake). **Stop hit:** it pays out at the new price, no bonus. Prices move after matches, so a level can be passed: it pays at the new price, not at the level. The player gets a bell notification either way.
- **Cash out** any time trading on the club is open. Without levels the bet pays its value; with levels it pays its value minus an early-exit fee of half the stop loss (`0.5 × S × |X/P0 − 1|`), never below 0. Payouts are rounded to 2 decimal places.
- **One bet per club, no hedging:** a player can have only one open bet on a club (Under or Over, not both). No Under bet on a club the player owns shares in, and no buying shares in a club the player has an open Under bet on. Selling shares is always allowed, and an Over bet can sit beside shares (both gain together). Otherwise shares plus an Under bet, or an Under plus an Over, would earn a target bonus with no risk. The database refuses each of these; the trade box shows the same message in place of the form.
- Stakes are whole coins, at least 1 and no more than the player's balance. Like trades, bets can't be placed on a closed club, can't be placed or cashed out from kickoff until the match's price change is applied, and share the few-seconds gap between trades.
- **Every price change settles bets**, not just results: a price edited in admin, or a backup's `restore.sql` putting old prices back, pays out every open bet whose target or stop that price reaches, at that price, exactly as a match result would. Check open bets before editing a price or restoring a backup.
- Open bets count at their current value (no bonus, no fee) everywhere a portfolio is valued: the leaderboard, private leagues, snapshots, emails and the site's **Total value**. The portfolio's **Your bets** list shows open bets and the last 5 closed ones. The season reset clears all bets.

**Setting it up:** run `supabase-bets-1.sql` in the SQL Editor after `supabase-stats-1.sql`. Safe to run twice. The site still loads before it has run: Your bets stays hidden, and placing a bet shows the database's error until it has.

**Rules of trading:** the page's text is edited in admin (**About, Rules of trading & Risk disclosure pages**). Suggested wording to add before the sentence about the leaderboard:

> Clubs in the nine leagues can also be traded with levels. An Under bet backs a club to fall: each 1% its price falls adds 1% to the bet, and each 1% it rises takes 1% off, down to 0. An Over bet backs a club to rise in the same way. A bet can have a target and a stop, set as prices when it is placed and not changed afterwards; an Over bet must have both. When a price change reaches the target, the bet is paid out automatically at the new price plus a bonus of the target move, up to a quarter of the stake; when it reaches the stop, the bet is paid out at the new price. Prices move after matches, so a price can pass a level, and the bet then pays at the new price. A player can have only one open bet on a club, cannot place an Under bet on a club they own shares in, and cannot buy shares in a club they have an Under bet on. A bet can be cashed out at any time trading on the club is open; a bet with levels then pays its current value less an early-exit fee of half the loss it would make at its stop. Bets cannot be placed or cashed out while trading on the club is paused, and they count towards the wait between trades. Open bets count towards portfolio value at their current value.

And change "which is their Fan Coins plus the current value of all shares they hold" to "which is their Fan Coins plus the current value of all shares and open bets they hold".

Tests: the database side in `tests/sql/bets*.test.sql`, the trade box in `tests/browser/bets-trade.mjs`, and Your bets, Cash out, the bell and the total in `tests/browser/bets-portfolio.mjs`.

## Practice games

Players can practise paper trading before (or alongside) the real game: a short made-up season played with **pretend coins**, at their own pace, in a full-screen view labelled **PRACTICE · pretend coins**.

- **Starting one:** **Practise first** in the welcome box (next to **Start playing**), **Practise** in the account box, and **Practise** under the Go Pro cards.
- **Every game is random.** When it starts, `practice.js` (`PitchPractice.generateSeason`) draws 8 clubs from about 60 made-up names in `practice/clubs.json`, with random starting prices, and plays out 5 matchdays of results and price moves in the real game's style. Nobody, not even the builder, knows what's coming.
- **The real rules, with pretend coins:** 2,000 coins to start; Buy and Sell whole shares; Under and Over with levels (Trade with levels, the same preview as the real trade box), one bet per club, no Under on a club you own shares in, the target bonus and the early-exit fee. There are no match locks and no gap between trades. **Play matchday** reveals the results and moves the prices, and levels settle as in the real game. After the last matchday a summary shows the final value, the % change, the best call and how many bets hit their target, with **Play again** and **Start playing**.
- **Limits per UK week (Monday to Sunday):** Free 1, Pro 5, Ultimate 10, counted by the database (`start_practice()`, `my_practice()` in `supabase-practice-1.sql`) when a game starts. Signed out, one taster game per browser (`localStorage['pm-practice-taster']`), then "Sign up to practise more".
- **Continue practice:** the game in progress is saved in the browser (`localStorage['pm-practice']`) after every action, with the player it belongs to (signed out counts as one player), so **Exit** or closing the tab keeps it, and the buttons say **Continue practice** for that player until it's finished. Resuming doesn't use another game. **Play again** says how many games are left this week.
- **If `practice.js` doesn't load,** the trade box uses the same bet formulas from index.html and the Practise buttons are hidden; the rest of the site works as normal.
- **Never real:** the practice view never calls `trade`, `place_bet` or any other real-coin function, and never touches coins, holdings, bets, the leaderboard or leagues.

**Setting it up:** run `supabase-practice-1.sql` in the SQL Editor (safe to run twice; `supabase-schema.sql` includes it). Until it has run, signed-in players see "Practice isn't available yet."

Tests: the engine and the season generator in `tests/practice*.test.mjs`, the limits in `tests/sql/practice*.test.sql`, and the view in `tests/browser/practice.mjs`.

## Launch trim

To keep the site simple for new players: the plan cards list only features that exist (no "Coming soon" items), an asset-class card whose first figure is "Soon" is left out, an ad space shows only when admin has filled it in (and never on a paid plan), Under bets keep the optional target and stop behind **More options** (Over bets need both, so they always show), and the Achievements section shows Weekly and Badges only.

## Achievements

Players earn a few real Fan Coins for coming back and putting effort in. Everything is in the **Achievements** section (next to Portfolio in the menu), in four tabs:

_For launch the site shows only the **Weekly** and **Badges** tabs. Monthly and Season challenges still run and pay out on the server; to show their tabs again, put their two buttons back in `#achTabs` in `index.html` (there's a comment marking the spot)._

- **Weekly:** three challenges per player, drawn when they're first checked each week (Monday to Sunday, UK time): one easy (10 coins), one medium (20) and one hard (35). Players get different ones, but every hand is equally hard. Challenges that can't apply aren't drawn: an H2H win needs an H2H league of 3 or more, a league top 3 a league of 4 or more (joined before the Monday), the week-score challenges a week that will be scored (from the season's first matchweek, so never the reset week), and 4 visit days a player whose visits are logged (not hidden or admin accounts). Last week's aren't repeated when there's a choice. Week-score challenges (beat the average, up 3%, H2H win, top 3 in a league) are decided when the week closes on Monday morning; until then they say "Decided Monday morning".
- **Monthly:** the same three challenges for everyone, drawn on the 1st (50 coins each). The H2H and Player of the week ones are only drawn in a month where a matchweek is decided.
- **Season:** the same for everyone, counted from the season start (100 to 250 coins). Before the first season they say "Starts with the new season". Season trophies (top 10 overall among players who traded or bet that season, a private league won, an H2H league won) are given at the season reset, with no coins, because balances go back to 2,000.
- **Badges:** getting-started badges (10 coins each) and milestones with levels (login streak, net worth, trades, Kickabout wins and streak, targets hit, Called it, H2H wins, Player of the week), each level paying once. Badges and earned records are kept through season resets; per-season counts (trades, targets, Called it) start again, but levels already earned stay.

How it works:
- Progress is worked out in the database from what the game already records (trades, bets, Kickabout plays, visits, portfolio snapshots, league results), so it can't be faked. Each challenge is paid once per period (a unique key), with its coins, a bell notification ("🏅 Called it: +35 coins") and a pop-up on the site.
- **When it checks:** opening the section (`my_achievements()`: the menu link, **Achievements** in the account box on phones, or scrolling to the section; a page load on its own runs no check), quietly after the player's own trade, bet, cash-out, finished Kickabout game or practice start (`check_my_achievements()`; a failure there never affects the action), and for everyone active in the last 8 days in the nightly job after the weeks close (its own step: `ach_draw_month_now()`, then `achievement_sweep_players()` and `sweep_achievements_one()` for each player, each a short call of its own so nobody waits behind the whole run; `sweep_achievements()` does it all in one call for a manual run).
- **No backdating:** only things done after the SQL was first run count (site_settings `achievements_launch`). Watchlist dates are stamped by the database, so they can't be changed.
- **Minimums:** a bet counts for targets hit and Called it only with a stake of 25 coins or more and a target (if it has one) 5% or more from the entry price, and Called it also needs a payout of at least 1.05 times the stake; a sale counts for "Sold high" only when it brings in 25 coins or more at a price 2% or more above the average cost. A win against your own last week counts for H2H achievements only in an H2H league of 3 or more that week. The numbers are constants at the top of `ach_count` in `supabase-achievements-1.sql`.
- Every plan gets exactly the same challenges and amounts, with no cap. Hidden accounts can earn too.

**Setting it up:** deploy the site first (merge), then run `supabase-achievements-1.sql` in the SQL Editor after `supabase-leagues-2.sql` (safe to run twice; `supabase-schema.sql` includes it). The order matters: a page from before the deploy shows an achievement's bell note as a price alert. The challenge list and amounts are at the top of that file. Whether the link and section show is read from the public `achievements` catalogue, so until the file has run they stay hidden. Signed out, the section shows "Sign in to earn coins and badges".

**Christmas fresh start (one-off):** at Christmas 2026, paste `supabase-season-reset.sql` and then `supabase-achievements-fresh-start.sql` straight after it into the same SQL Editor tab and run them together, once. (A check between the two would pay coins that stay in the new balance while its record is wiped, so it could be paid again.) It clears everything earned before the first season (badges, completed challenges, draws and achievement bell notifications) and sets the launch time to now. Never run it again: later season resets keep badges and earned records.

Tests: the database side in `tests/sql/achievements*.test.sql`, the nightly order in `tests/backup-achievements.test.mjs`, and the section in `tests/browser/achievements.mjs`.

### League chat

Every league has a chat box on its page, for the members to talk. Only current members can read or post. It checks for new messages every 15 seconds while the league page is open.

**Setting it up:** run `supabase-chat-1.sql` once in the Supabase SQL Editor (after `supabase-leagues-2.sql`; safe to run twice, and `supabase-schema.sql` includes it). The site update and the SQL can go live in either order. Until it has run, the chat box stays hidden and nothing else changes. Admin's **Recent chat** tab shows "Run supabase-chat-1.sql to turn on league chat." until then.

**Who can delete a message:** the person who wrote it, the league owner, and you from admin's **Recent chat** tab (the latest 100 messages, with a Delete button on each). A deleted message shows as "Message deleted".

**Limits:** 280 characters, no links, a short list of blocked words, one message every 3 seconds, and 100 a day (UK day).

**Automatic posts:** when a week's results are saved, each league with 2 or more members gets one post from PitchMarket: who topped a Classic league, or who beat whom in an H2H league. A week with no result posts nothing.

**Christmas reset:** Chat history is kept.

Tests: the database side in `tests/sql/chat*.test.sql`, and the pages in `tests/browser/chat.mjs` and `tests/browser/admin-chat.mjs`.

## Bot protection

Sign-up, sign-in, "Forgot password?" and the admin sign-in show a [Cloudflare Turnstile](https://www.cloudflare.com/products/turnstile/) check. Most people just see a box that ticks itself. The site sends the check's token to Supabase with each request, and Supabase refuses requests without a valid one.

- **Site key** (public): `TURNSTILE_SITE_KEY` in the CONFIG block of `index.html` and `admin.html`.
- **Secret key**: only in Supabase, never in this repo or in chat.
- If the check's script can't load (an ad blocker, or a bad connection), the site still sends the request without a token. Supabase then refuses it, and the player is told to allow challenges.cloudflare.com and reload.

**Switching it on (after this code is live, never before, or nobody can sign in, the admin included):**
1. Cloudflare dashboard → **Turnstile** → the PitchMarket widget. Check the hostname list includes `pitchmarketgame.com`. Copy the **Secret key**.
2. Supabase → **Authentication** → **Attack Protection** (in older dashboards: **Settings** → **Bot and Abuse Protection**). Turn on **Enable Captcha protection**, choose **Turnstile by Cloudflare**, paste the secret key and **Save**.
3. If you've ever saved the **Privacy** page in admin (Site content), open it and add the new Cloudflare Turnstile sentence from the default text, or reset the page, so the policy mentions the bot check.
4. Open pitchmarketgame.com in a private window and sign in. If it works, you're done. If it says the bot check didn't go through, check the secret key was pasted whole.

**To switch it off in an emergency:** turn **Enable Captcha protection** off in Supabase. Sign-in works straight away, even if the check itself is broken: when it errors or won't load, the site signs in without it.

**Testing locally:** the real site key only works on pitchmarketgame.com, so on localhost the check errors and sign-in goes without a token. That's fine as long as CAPTCHA is off for the project you test against.

## Backups

**Code.** Every version is in the git history. After each major change, a branch named `backup/vX.Y-YYYY-MM-DD` keeps a snapshot of the site at that point; open it on GitHub and use **Code → Download ZIP** to get it.

**Data.** `.github/workflows/backup-data.yml` runs `backup-data.js` every night at 03:23 UTC and saves `teams`, `price_history` and `site_settings` to the `data-backups` branch, with a `restore.sql` that puts them back. Each night with changes is a commit on that branch, so older backups stay in its history. No player data is included (no emails, balances, holdings or trades), because the repo is public. Restore steps are in that branch's README. Run it by hand from the Actions tab (**Back up PitchMarket data → Run workflow**). Before saving, it calls `take_portfolio_snapshots()` to record each player's portfolio value for the night (it saves nothing until a season start is recorded); if that fails, the log says so and the backup still runs. When the snapshots were saved, the same nightly run then closes finished league weeks with `close_matchweeks()`. Then, whatever happened before, it checks achievements for every recently active player: the month's draw (`ach_draw_month_now()`), the ids (`achievement_sweep_players()`), then `sweep_achievements_one()` for each player, each its own short call; any failure there is logged as a warning and the rest go on.

## Tests

**Test database.** A second Supabase project holds a copy of the game for trying changes by hand. Add `?backend=test` to the site or admin address (kept for the tab until `?backend=live`); pages served from localhost use it by default. A yellow TEST DATABASE bar shows while it's in use. Setup and refreshing: [docs/test-database.md](docs/test-database.md). The project values are in the CONFIG block of `index.html` and `admin.html`; both keys there are publishable keys.

SQL tests run against a throwaway local Postgres (stubs stand in for Supabase auth):

```
PGHOST=/path/to/socket PGPORT=5433 tests/run-sql-tests.sh
```

It creates database `pm_test`, loads `tests/sql/supabase-stubs.sql` and `supabase-schema.sql`, then runs each `tests/sql/*.test.sql`.

Browser tests use Playwright with Supabase and CDN requests stubbed (`tests/browser/harness.mjs`). Serve the repo, then run a test:

```
python3 -m http.server 8765 --bind 127.0.0.1 &
node tests/browser/smoke.mjs
```

`tests/browser/fresh-pages.mjs` checks that an update shows on the next load (and that the page still opens offline), and that players on the old service worker are offered a refresh.

`tests/browser/ucl-closed.mjs` checks that knocked-out and winning Champions League clubs can't be traded and that cash-outs show in the bell; `tests/browser/admin-ucl.mjs` checks the stage cards in Price Approvals and the Champions League buttons in admin.

`tests/browser/emails-site.mjs` checks the weekly emails question, the sign-up box and Email settings on the site; `tests/browser/admin-emails.mjs` checks admin's Emails tab (overview, settings and their checks, the 80-player warning, and the tab before `supabase-emails-1.sql` has run).

The Stripe webhook's plan logic, the backup's restore script, the Champions League stage rules and the weekly emails (content, sender and unsubscribe links) have Node tests:

```
node --test tests/*.test.mjs
```

## Contributing

1. Branch off `main` and open a pull request. Don't push directly to `main`.
2. Keep changes small. `index.html` is a single large file, so big diffs to it tend to cause merge conflicts.
3. Never commit secrets. The only key that belongs in the HTML is the public anon/publishable key.
4. Test UI changes with a test account. See the production warning above.
