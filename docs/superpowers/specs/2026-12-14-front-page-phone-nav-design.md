# Front page in plain football words, and a phone bottom menu

_14 Dec 2026. The owner approved this design ("yeah go ahead with it"). Anything marked "(builder's call)" was decided by the builder (Claude)._

## Why
Invite links now bring in friends of players. The six reviewers agreed that the front page is full of finance jargon ("equity", "instrument", "bonds", "tenor", "coupon"), and that on phones there is no menu at all, only a Sign in or account button. The owner also plans to start promoting the site soon.

## Decided
- **Top of the page (hero)**, through the existing editable `siteContent.hero` keys (eyebrow, line1–3, subhead, stats), with the same defaults in `admin.html`:
  - Eyebrow: `FREE FOOTBALL TRADING GAME`
  - Lines: `Back your clubs.` / `Beat your mates.` (line3 empty, so it's hidden when blank (builder's call))
  - Subhead: `Buy shares in clubs with 2,000 free coins. Prices move after every real match — win, and your clubs go up. Top the table with your mates in a private league.`
  - Buttons: `Play free` (to the club list) and `How it works` (opens the help box, not a scroll to #classes)
  - Stats: `2,000` / `Free coins to start`; live clubs count / `Clubs to back`; `Free` / `Leagues with your mates` (builder's call on the exact labels)
- **"How it works" box:** 3 short steps instead of 7 boxes:
  1. **Buy clubs you rate.** Everyone starts with 2,000 free Fan Coins.
  2. **Prices move after real matches.** Win and your clubs go up; lose and they drop.
  3. **Beat your mates.** Make a free league, share the link, and top the weekly table.

  The rest (Kickabout, watchlist, themes and so on) becomes one short "More to explore" line (builder's call). The Practise and Start playing buttons and the "show every time" tick stay.
- **Asset classes section:** plain words. "Club equities" becomes "Club shares", and "Continental campaigns" becomes "Champions League runs", with plain descriptions. The section title is "Two ways to play". The live figures stay.
- **Phone bottom bar** (≤860px, the width at which the top menu hides): fixed at the bottom and always visible, with 4 buttons, each an icon and a label:
  - **Market:** goes to the club list (`#explorer`).
  - **My clubs:** goes to the portfolio. Signed out, it opens sign-in.
  - **Leagues:** goes to the leaderboard section and its My leagues tab.
  - **Me:** opens the account box when signed in, or sign-in when signed out.

  The current button is highlighted as you scroll (builder's call). The page gets enough bottom padding that the bar never covers the footer or the trade box buttons. Phone safe areas are respected. Desktop is unchanged.
- **Ad spaces** stay as they are: they show only when filled in, never on paid plans. The owner wants ads later.

## Non-goals
Ads or a cookie banner (later), new features, changing the desktop layout or menu.

## Anti-goals
- The bar covers buttons (trade box, chat send, footer links), or appears on top of an open modal.
- Jargon left on the first screen.
- Wording saved in admin silently hides the new text without the owner knowing. The README says how to update it.

## Approaches
- **A. Edit the existing page (chosen).** Keep the hero structure and the admin-editable keys, replace the words, add the bar as a fixed `<nav>` with its own CSS.
- **B. A separate landing page for signed-out visitors.** Rejected: it doubles the pages to maintain, and the invite flow already lands on index.html.

## Constraints
- Vanilla JS and CSS in `index.html`; the defaults in `admin.html` match.
- All 13 themes must still look right. The bar uses the theme colour variables.
- Existing browser tests are updated where they assert old wording.
- New browser test for the bar.
