# High-craft transitions and club search: design

## Intent
Make PitchMarket feel polished and premium as the owner starts showing it to friends and posting it online. The owner asked for seven named effects: toggle squash, hold to confirm, magnetic buttons, tap pill glide, skeleton handoffs, origin-aware menus and search expand. Search expand needs a search box, so this work also adds a **club search**.

## Goals
1. **Toggle squash.** Checkboxes that act as on/off settings become switches. As the knob travels it stretches wide, then settles back to a circle.
   - Applies to: the Monday recap and Thursday preview switches in Email settings (`#emailRecap`, `#emailPreview`, `.em-toggle`), and "Show this every time" in the help box (`#helpShowAgain`).
   - The sign-up ticks (age and weekly emails) stay as normal checkboxes, because they're agreements, not settings.
2. **Hold to confirm.** This replaces the browser's `confirm()` pop-up for risky league and bet actions.
   - **How it works:** the player presses and holds the button while a fill sweeps across it. Letting go early cancels, and the fill drains back. When the fill completes, the action runs.
   - **Hold times:**
     - 1.5s for **Delete league**, which can't be undone;
     - 1s for **Leave league**, **Remove member** and **Delete chat message**;
     - 0.8s for **Cash out** a bet.
   - **Keyboard:** holding Space or Enter does the same.
   - **Explaining text:** the words the `confirm()` used to give appear as a line under or beside the button while it is held, or just before. Examples are the cash-out payout amount and "Another member becomes the owner…". The player must still see what they're agreeing to.
   - **Before the first hold:** a quick tap shows "Hold to confirm", so first-time players learn the gesture.
3. **Magnetic buttons.** On devices with a mouse (`(hover:hover) and (pointer:fine)`), the main call-to-action buttons drift up to about 6px towards the cursor when it comes within about 60px. They spring back when it leaves.
   - Applies to: hero **Play free**, the plan buttons in **Go Pro**, and the **Buy** and **Sell** submit buttons in the trade box.
   - Nothing happens on touch screens.
4. **Tap pill glide.** In a row of tabs, the active highlight slides and resizes to the tapped tab instead of jumping.
   - Applies to:
     - the leaderboard tabs (`.lb-tabs`) and the achievements tabs (`#achTabs`);
     - the explorer league tabs (`#tabBar`);
     - the Kickabout tabs (`.ka-tabs`);
     - the Buy / Sell / Trade with levels tabs (`.trade-tabs`);
     - the phone bottom menu highlight (`#mNav`).
   - If a row wraps onto two lines (`flex-wrap`), the pill only glides between tabs on the same line. Across lines it fades out and back in at the new tab, rather than flying diagonally.
5. **Skeleton handoffs.** These replace "Loading…" text. Grey placeholder shapes, the size and layout of the real content, shimmer gently and then crossfade into the real content. Nothing jumps in size when the content arrives.
   - Applies to:
     - the hero chart ("Loading market…");
     - the club-of-the-week card ("Loading the market…");
     - the explorer table rows;
     - the leagues list;
     - the achievements panel ("Loading your achievements…").
6. **Origin-aware menus.** Pop-up menus grow out of the button that opened them: they scale from about 0.95 and fade in, with `transform-origin` set to the button's position. They shrink back towards it on close.
   - Applies to: the theme menu (`#themeMenu`) and the price alerts panel (`#notifPanel`).
   - Full-screen modals keep their current centred animation.
7. **Club search with search expand.**
   - **Where it goes:** a search icon button at the right of the **Market** section header (`#explorer .sec-head`). It goes there, not in the top bar, which only just stopped overflowing on phones. On phones, the bottom-menu **Market** button leads there.
   - **Expanding:** tapping it widens the icon into a text box ("Search clubs"), with the focus in it. It collapses back to the icon on Escape, on the ✕ button, or when it loses focus while empty.
   - **Results:** typing filters the clubs already loaded in the page (no new database call). It matches the club name case-insensitively, ignoring accents ("atletico" finds "Atlético"), against the start of any word ("united" finds "Manchester United"). Results appear as a list below the box: up to 8 rows, each with the club name, its league and its price. Arrow keys and Enter work.
   - **Choosing a result:**
     1. switches the explorer to that club's league tab;
     2. scrolls the club's row into view;
     3. flashes the row's highlight briefly;
     4. if the player is signed in, opens the trade box for that club, as clicking the row does today.
   - **No match:** "No clubs match 'xyz'".

## Rules for all effects
- **Reduced motion:** if the player's device asks for reduced motion (`prefers-reduced-motion: reduce`), every effect switches off.
  - Toggles, pills and menus change instantly.
  - Skeletons show without the shimmer.
  - The magnet is off.
  - Hold to confirm still needs the hold, because it's a safety step, not decoration, but the fill is shown as a plain progress bar.
- **Themes:** it must look right in all 15 themes (chalk, dark, fifa, floodlights, fm, football, gold, light, newspaper, programme, retro, stickers, stock, terrace, trophy). Colours come from the theme's CSS variables, never hard-coded.
- **Timing and movement:**
  - Effects are short: 150–250ms for most, about 350ms for the toggle settle.
  - Nothing ever delays a trade or blocks a tap.
  - Animations use `transform` and `opacity` only, so they stay smooth on cheap phones.
- **Accessibility:** existing features keep working, including the keyboard controls, `role="tab"` / `aria-selected` and the focus rings.
- **No sideways scrolling:** nothing may overflow at 320, 375 or 414px, which the existing phone-nav tests check.

## Non-goals
- No new libraries or build step, and nothing new to download.
- No change to how prices, trades or data loading work. Skeletons only change what's shown while waiting.
- No search in the top bar, no search of players or leagues, and no server-side search.
- No page-to-page transitions; it's a single page.

## Anti-goals (these would make it a failure even if it works)
- Effects that feel slow, bouncy or showy, or that make trading feel laggy.
- Anything that breaks or looks wrong in one of the themes, or overflows on phones.
- A hold-to-confirm that players don't understand, leaving them stuck tapping a button that does nothing.

## Approaches considered
- **A. Plain CSS with a little vanilla JS. Chosen by the owner.** It matches the static, no-build site and adds no downloads. It follows themes through CSS variables and is easy to switch off for reduced motion. The springy feel comes from CSS easing curves; the CSS `linear()` function is allowed for spring-like curves, with a `cubic-bezier` fallback.
- **B. The Motion library from a CDN.** It has real springs and ready-made pieces, but it means another download and another outside dependency for seven small effects. Not chosen.
- **C. The View Transitions API** for the skeletons and the search. Browser support is patchy (older Safari and Firefox). Not chosen.

## Constraints
- index.html is one big file with inline `<style>` and `<script>`. Follow its existing patterns.
- Browser tests run in tests/browser/*.mjs with the harness `openPage(url,{routes,session,viewport,storage,turnstile})`. Node tests run with `node --test tests/*.test.mjs`. Every existing test must keep passing.
- Existing tab code uses `.tab-btn` with `.active`. Pill glide should be one shared helper, not separate code for each row.

## Left to the builder
- Exact easing curves and distances within the ranges above.
- How the pill element is added: one absolutely-positioned element per tab row, positioned with `transform`.
- How each skeleton is shaped, as long as it matches the content's size.
- How hold-to-confirm buttons are built inside the league page's generated HTML.

## Decisions after the builder check (my calls, for the owner to check)
- **Switches.** `.em-toggle` is already a switch. Make it one shared switch component with the squash. `.help-toggle` (`#helpShowAgain`) adopts the same switch; small layout changes in the help box are fine.
- **Hold to confirm, re-renders.** A hold must survive live re-renders:
  - while a hold is in progress, re-rendering of that button's area waits until the hold ends;
  - the builder picks the mechanism (delegated events or deferring the re-render).
- **Hold to confirm, explaining text.** The text is captured when the press starts and doesn't change during the hold. Cash out still pays whatever the database works out, as it does today.
- **Hold to confirm, Remove member.** The line reads "Remove <name>? They'll need a new code to rejoin."
- **Hold to confirm, chat delete.** It keeps the hold at 0.6s. The explaining line is replaced by the button's own label changing to "Hold to delete" while it's pressed.
- **Hold to confirm, hint.** Releasing before 150ms counts as a tap and shows the "Hold to confirm" hint for 2s, every time; it is not remembered. Releasing after 150ms but before the end cancels with no hint, and the fill drains.
- **Search, which clubs.** Search covers each club once, under its domestic league; Champions League, Europa and cup entries aren't separate results. The price shown is the domestic price, or "—" when there's none.
  - Before the clubs have loaded, the search button is disabled, and the explorer shows its skeleton.
- **Search on phones.** When expanded on narrow screens, the box takes the full width of the section header row, on its own line below the title. The results list overlays the content below it rather than pushing it down. No overflow at 320, 375 or 414px.
  - The bottom-menu Market button only scrolls; it doesn't open search.
- **Skeletons.** They show only while loading. Error and empty states keep their current text.
- **Menus.** The close animation is required. Use `visibility` and `opacity` with a transition, not `display:none`, so the menu animates out without blocking taps (`pointer-events:none` while closing).
- **Tests.** Each effect gets browser tests. Search, hold-to-confirm (tap hint, cancel, complete, survives re-render), the pill position, reduced motion, and no overflow at 320, 375 and 414px in every theme.
- **Pill look (decided by the owner): keep each theme's look.** What glides is whatever marks the active tab in that theme: the underline in most themes, the filled block in fifa and retro, and the top bar in `#mNav`. Each theme's static `.active` marker is drawn by the gliding element instead, so it looks the same at rest. One shared helper covers `.tab-btn`, `.ka-tab`, `.trade-tab` and `#mNav` buttons.
