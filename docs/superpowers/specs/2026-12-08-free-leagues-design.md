# Free leagues and share links

_8 Dec 2026. The owner agreed the design ("okay so lets go with that yeah") and set the limits: 1 free, 3 Pro, 5 Ultimate. Anything marked "(builder's call)" was decided by the builder (Claude)._

## Why
Six reviewers agreed that leagues are how new players will bring their mates. Right now only paying members can start one, and a friend has to type a code. The owner wants every player able to start a league and a link that drops a friend straight in.

## Decided
- **League ownership limits:** Free 1, Pro 3, Ultimate 5. These are enforced on the server in `create_league`. The other limits stay the same: 20 players per league, and up to 10 leagues each.
- **Someone who downgrades** keeps the leagues they already own. They just can't create another until they're under their plan's limit again (builder's call).
- **Branding** stays Ultimate-only (unchanged).
- **Share link:** `https://pitchmarketgame.com/#join=CODE`, built from the page's own address.
  - On the league page, the Copy button becomes "Copy link". A "Share" button uses the phone's share menu (`navigator.share`) where there is one; otherwise it copies the link (builder's call).
  - The text shared is: "Join my league NAME on PitchMarket: LINK".
- **Opening a link:**
  - The code is saved in the browser (`localStorage` key `pm-join`) and taken out of the address bar.
  - **Signed in:** the player joins at once, the leagues tab opens on that league, and a "You've joined NAME" message shows.
  - **Signed out:** a box shows "You've been invited to NAME (n players)", with Sign up and Sign in buttons. After signing in, they join automatically, including after confirming their email in the same browser.
  - The league name comes from a new `league_invite_preview(code)`, which anyone can call. It returns only the name, the type, the player count and whether the league is full (builder's call: it helps a stranger decide to sign up). It never returns who is in the league.
  - **Already a member:** the site just opens the league.
  - **Full, wrong code, or at 10 leagues:** a friendly message, and the saved code is cleared.
  - **Saved code expiry:** a saved code is dropped after 7 days (builder's call).
- **Wording:**
  - The "Create leagues with Pro or Ultimate" note goes.
  - Plan cards:
    - Free: "Create 1 private league"
    - Pro: "Own up to 3 private leagues"
    - Ultimate: "Own up to 5 private leagues"
  - The About page and the README are updated to match.

## Non-goals
- Changing join limits, league size, or branding rules.
- Short links or QR codes.

## Anti-goals
- A link that joins someone to a league they didn't mean to join. The link is only ever acted on by the person who opened it, and only once.
- Leaking who is in a league to someone who isn't signed in.
- A free player getting round the limit by racing two creates. The existing advisory lock covers this.

## Approaches
- **A. Hash link plus a saved code, joined after sign-in (chosen).** It works on the static site as it is and needs no new pages or server routing.
- **B. A separate `/join/CODE` page.** Rejected: the static host would need rewrite rules.
- **C. Keep the code and just add a WhatsApp button.** Rejected: friends would still type the code, which is the friction this is meant to remove.

## Constraints
- SQL goes in a new `supabase-leagues-3.sql`. It must be safe to run twice, wrapped in begin/commit, and folded byte-identically into `supabase-schema.sql`, with `create_league` replaced in place. Use definer, `search_path` and revoke/grant.
- `create_league` is also in `supabase-leagues-1.sql` and `-2.sql`. The README says to run leagues-3 after chat-1 and fair-1, and that re-running leagues-2 later needs leagues-3 again.
- Vanilla JS in `index.html`, with no new libraries.
- Tests: SQL for the limits and the preview, and a browser test for the link flow.
