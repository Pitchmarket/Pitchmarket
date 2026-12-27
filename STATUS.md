# PitchMarket status

_Last updated: 27 Dec 2026_

Where the project stands before public launch. Update this file in the same pull request as the work it describes. Keep it under 10 KB: when something is done, delete it here instead of marking it done.

## Next up

Before sharing the site with friends (a small, unofficial launch).

- **Set up the test database** by following [docs/test-database.md](docs/test-database.md), then send Claude its Project URL and publishable key. Until then, `?backend=test` and pages opened on localhost say the test database isn't set up (they never fall back to live).
- **Play it as a new player.** On a phone, on the live site, with an email never used before: sign up, confirm the email, buy and sell (watch the trade tickets fly to Portfolio and the balance roll), place a bet, create a league and join it from a second account.
- **Decide on paid plans for now.** Either keep Stripe in test mode (nobody can really pay) or go live with the checklist at the end of [docs/stripe-setup.md](docs/stripe-setup.md). Going live needs a Stripe account in an adult's name. The terms, privacy and refund pages are already on the site.
- **Prizes.** The leaderboard says "Real prizes" and the terms describe prizes such as a free Pro or Ultimate plan. If there is ever a cash prize, check contest law first.
- **Telstar missed one price change.** On 18 Dec the feed called the club "Telstar 1963", which didn't match (now fixed in `update-prices.js`). Telstar's +2.5% for the 2-0 win over Willem II was never applied; set it by hand in admin if wanted.

### Running the competition

- **Season reset done** on 20 Dec 2026. Don't run `supabase-season-reset.sql` again until the next season starts. Don't re-run other old SQL files.
- **Keep the nightly backup running.** GitHub switches off scheduled workflows after 60 days without activity in the repo. If the backup (which also saves portfolio snapshots and closes league weeks) ever stops, re-enable **Back up PitchMarket data** from the Actions tab.
- **The organiser runs the competition and doesn't play.** The admin and 27hufferdinea accounts are hidden from the leaderboard. To hide another account, set `hidden_from_leaderboard` to true on its row in `profiles`.
- **Removing old accounts:** Supabase → Authentication → Users → ⋯ → Delete user. Everything tied to the account is removed with it, except league chat messages, which stay without a name. Cancel any Stripe subscription first.

## Planned work

Not blocking launch, but wanted soon after.

- **Data-outage policy.** What happens to the standings if the price pipeline is down for a week. The trading lock lifts after 72 hours even if a result was never priced, so a long outage reopens the price-lag exploit.
- **Auth hardening.** Custom SMTP sender in Supabase, email confirmation, and CAPTCHA on sign-up.
- **Analytics.** (Error tracking is built in: admin → Errors.)
- **Text sizes.** One shared scale of text sizes across the site; changes the look of every theme, so review screenshots first.
- **Branch protection on `main`**, requiring pull requests as the README asks.

## Known issues

| Issue | Where | Impact |
|---|---|---|
| Default Claude model in the updater is out of date | `update-prices.js:743` | Only matters if `AI_PROVIDER=claude` |
| football-data.org free tier: 10 requests/min; Gemini free tier: daily cap | `update-prices.js` | A busy matchday can defer matches to the next run |

## Open decisions

- **Cash pot legality.** The competition has a cash prize, so contest and sweepstakes law applies and needs checking per country. Fan Coins must stay unbuyable and uncashable.
- **Auto-apply limit.** Currently moves up to 8% apply without review (`AUTO_APPLY_MAX_PCT`). Keep it, lower it for launch, or turn auto-apply off for the first weeks?
- **AI provider.** Stay on Gemini's free tier, or move to Claude (paid) for better pricing judgment and fewer quota failures?
- **Paid data and AI tiers.** Whether to pay for football-data.org and the AI provider to avoid rate limits on busy matchdays. Also confirm football-data.org's terms allow use on a site that takes payments.
- **Branding.** Use club names only, or seek permission for crests? The default should be names only.
