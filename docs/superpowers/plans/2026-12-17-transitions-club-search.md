# Transitions and Club Search Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add seven high-craft transitions to PitchMarket: toggle squash, hold to confirm, magnetic buttons, tap pill glide, skeleton handoffs, origin-aware menus and search expand. Also add a club search for search expand to open into.

**Architecture:** All the work goes into `index.html`, in its inline `<style>` and `<script>`, following the file's existing patterns. There's no library. A small set of shared helpers (`motionOK`, `pillInit`, `bindHold`, `magnetize`, `skelSwap`, `searchClubs`) sits next to the code that uses them. Each effect lives under a `@media (prefers-reduced-motion: no-preference)` rule, or checks `motionOK()`.

**Tech Stack:** Vanilla JS and CSS in index.html. Browser tests use Playwright through `tests/browser/harness.mjs`.

**Spec:** docs/superpowers/specs/2026-12-17-transitions-club-search-design.md. Read all of it, including "Decisions after the builder check".

## Global Constraints
- **No new libraries, downloads or build step.** Only `transform` and `opacity` are animated, except the search box width in Task 5.
- **Timing:**
  - 150–250ms for most effects;
  - about 350ms for the toggle settle;
  - hold times: Delete league 1500ms; Leave league, Remove member and Delete chat message are listed below; Cash out 800ms. Leave league and Remove member are 1000ms. Delete chat message is 600ms.
- **Reduced motion:** with `prefers-reduced-motion: reduce`, every effect is off. Hold to confirm still requires the hold, but shows a plain bar.
- **Themes:** all 15 themes must look right (chalk, dark, fifa, floodlights, fm, football, gold, light, newspaper, programme, retro, stickers, stock, terrace, trophy). Colours come from theme CSS variables only.
- **Accessibility:** `role="tab"`, `aria-selected`, focus rings and keyboard use keep working.
- **No overflow:** no sideways overflow at 320, 375 or 414px. The existing check in `tests/browser/phone-nav.mjs` must still pass.
- **Nothing delays a trade or blocks a tap.** Elements that are closing get `pointer-events:none`.
- **Tests:** every existing test still passes:
  - `node --test tests/*.test.mjs`
  - `for f in tests/browser/*.mjs; do [ $(basename $f) = harness.mjs ] || node $f || echo FAIL $f; done`
  - The browser tests need `python3 -m http.server 8765 --bind 127.0.0.1` running in the repo root.
- **Commit trailers, exactly:** `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`.

## Review Focus
1. **A hold in progress when live prices or a league poll re-render the button.** The hold must finish, or cancel cleanly; it must never leave a dead button. Covered in Task 3, test "survives re-render".
2. **Pill glide on a row that wraps, or on the explorer tabs being rebuilt** (`tabBar.innerHTML` is replaced when data loads). The pill must sit under the active tab afterwards, not at a stale position. Covered in Task 2, test "after rebuild" and "after resize".
3. **Search before the clubs load, and for clubs with accents** ("atletico" finds "Atlético"). Covered in Task 5.
4. **Phones (touch, no hover):** the magnet does nothing, and a long-press on a hold button doesn't open the browser's text-select or context menu. Covered in Task 3 (CSS `user-select:none`, `-webkit-touch-callout:none`, `contextmenu` prevented) and in Task 4 (magnet test with `hasTouch`).
5. **A menu closed while it's still animating open, or opened again quickly.** It ends in the right state, and clicks behind a closed menu work. Covered in Task 1.

---

### Task 1: Shared motion helper, switches with squash, origin-aware menus

**Files:**
- Modify: `index.html` (CSS for `.em-toggle` at about line 732, `.help-toggle` at about 401, `.theme-menu` at about 1076 and `.notif-panel` at about 864, plus the `pm-drop` animation at about 1691; JS for the theme menu at about 2521–2603 and the notif bell)
- Test: `tests/browser/motion-basics.mjs`

**Interfaces:**
- Produces:
  - `motionOK(): boolean`, which returns `!matchMedia('(prefers-reduced-motion: reduce)').matches`.
  - CSS class `.pm-switch` on a label, wrapping `<input type="checkbox">`.
  - `setMenuOrigin(menu: HTMLElement, trigger: HTMLElement): void`, which sets `transform-origin` from the trigger's centre relative to the menu.

- [ ] **Step 1: Write `tests/browser/motion-basics.mjs`** with these checks:
  - `switch squash`:
    - `#emailRecap` and `#helpShowAgain` are inside a `.pm-switch` label.
    - Clicking toggles `checked`.
    - During the transition (sampled at 80ms) the knob's computed `transform` has a horizontal scale greater than 1. Read it from a `--knob-sx` custom property or from `getComputedStyle(knob).transform`; the knob is a real `<span class="pm-knob">`, not `::after`, so it can be measured.
    - Finished state: scale 1.
  - `menu origin`:
    - After `#themeBtn` is clicked, `#themeMenu` has class `open` and `getComputedStyle(menu).transformOrigin` is within 2px of the button's centre (x relative to the menu's left, y relative to its top).
    - Click it again: the menu loses `open`, its computed `visibility` becomes `hidden` within 300ms, and `pointer-events` is `none` immediately.
    - The same check for `#notifBell` / `#notifPanel`, with a signed-in session and `notifWrap` shown.
  - `menu rapid toggle`: click `#themeBtn` 3 times within 50ms. The menu ends up open, and `elementFromPoint` at a spot behind where it would be after closing hits the page, not the menu.
  - `reduced motion`: open the page with `page.emulateMedia({ reducedMotion: 'reduce' })`. `motionOK()` is false. The switch knob never scales above 1, and the menu's `transition-duration` is `0s`.
  - `themes`: in each of the 15 themes (list them with `Object.keys(THEMES)` and switch with `applyTheme(t)`, as the "narrow and themes" test in `tests/browser/phone-nav.mjs` does), at 375px wide, open the email settings switch row and the theme menu. Neither overflows the viewport.

- [ ] **Step 2: Run it.** `node tests/browser/motion-basics.mjs` → FAIL (no `.pm-switch`).

- [ ] **Step 3: Build the switch.**
  - **Component:** one `.pm-switch` component replaces `.em-toggle input`'s pseudo-element switch and `.help-toggle`'s checkbox. The markup is `<label class="pm-switch …existing classes"><span>…text…</span><input type="checkbox" id=…><span class="pm-knob-track"><span class="pm-knob"></span></span></label>`. The input is visually hidden but focusable, and its focus ring shows on the track.
  - **Squash:** under `no-preference`, the knob's `transform` animates by keyframes when the state changes. Use `translateX` to the end position, with `scaleX(1.35) scaleY(0.85)` midway, and settle to `scale(1)` over about 350ms.
    - A JS `change` listener adds the class `pm-squash` for the animation and removes it on `animationend`.
  - Keep the existing `.em-toggle` row layout.

- [ ] **Step 4: Build the menus.**
  - **Hidden state:** `.theme-menu` and `.notif-panel` change from `display:none` to `visibility:hidden; opacity:0; transform:scale(.95); pointer-events:none`.
  - **Open state:** `.open` gives `visibility:visible; opacity:1; transform:none; pointer-events:auto`.
  - **Transitions:** opacity and transform over 180ms, with `visibility` delayed to the end of the transition on close.
  - **Origin:** call `setMenuOrigin` just before adding `open`.
  - **Cleanup:** remove the old `pm-drop` animation for these two menus. Keep it for `.ka-list`.

- [ ] **Step 5: Run the tests.** Run `node tests/browser/motion-basics.mjs` → `ok`. Then run the whole browser suite → no FAIL. The `emails-site`, `skins` and `phone-nav` tests also touch these elements.

- [ ] **Step 6: Commit** with `git commit -m "Motion: squash switches and menus that grow from their button"` plus the trailers.

### Task 2: Tap pill glide

**Files:**
- Modify: `index.html` (the tab CSS at about 298, 434 and 745 and the theme overrides for `.tab-btn.active`; JS where `.active` is set: the explorer `buildTabs()` at about 3214–3227, `#achTabs` at about 3937, the leaderboard tabs, the Kickabout tabs, the trade tabs at about 6603, and `mNavMark`)
- Test: `tests/browser/pill-glide.mjs`

**Interfaces:**
- Consumes: `motionOK()` (Task 1).
- Produces:
  - `pillInit(row: HTMLElement, itemSelector: string, activeSelector: string): void`, which adds one `<span class="pm-pill" aria-hidden="true">` to `row` (row gets `position:relative`) and calls `pillMove`.
  - `pillMove(row: HTMLElement, animate?: boolean): void`, which positions the pill on the active item with `transform: translate(x,y)` and width and height. When the active item is on a different line from the pill's last position, it fades out and back in instead of sliding (opacity 0 → move → opacity 1).
  - Rows call `pillMove` after any change to `.active` or `aria-selected`, and after rebuilding their buttons (call `pillInit` again on a rebuilt row; it must be idempotent). A single `ResizeObserver` per row repositions without animating.

- [ ] **Step 1: Write `tests/browser/pill-glide.mjs`** with these checks:
  - `explorer pill`: after clubs load, `#tabBar .pm-pill` exists, and its bounding box matches the active `.tab-btn` within 1px. Click the 3rd tab; sampled at 60ms, the pill's x is strictly between the old and new tab x. At rest, it's within 1px of the new tab.
  - `after rebuild`: call `buildTabs()` again, which replaces `tabBar.innerHTML`. Then exactly one `.pm-pill` sits under the active tab.
  - `after resize`: set the viewport from 1280 to 375. The pill is still within 1px of the active tab, and no line jump is animated.
  - `rows covered`: each of `#achTabs`, the leaderboard `.lb-tabs`, `.ka-tabs`, the trade box `.trade-tabs` (open the trade box via a `.buy-btn`, signed in) and `#mNav` (at 375px) has exactly one `.pm-pill` aligned with its active item.
  - `theme look`:
    - In `light`, the pill's computed `height` is under 6px, because it's an underline, and the active `.tab-btn`'s own computed `border-bottom-color` / `box-shadow` underline is none or transparent, so there's no double underline.
    - In `fifa` and `retro`, the pill fills the tab box (height within 2px of the tab's), and the active tab's own background is transparent.
    - In `#mNav`, it's a 3px top bar.
  - `aria`: the clicked tab still has `aria-selected="true"`, where the row used it before.
  - `reduced motion`: the pill moves with `transition-duration: 0s`.

- [ ] **Step 2: Run it.** → FAIL.

- [ ] **Step 3: Implement `pillInit` and `pillMove`, and move each theme's active marker onto `.pm-pill`.**
  - For each theme that styles `.tab-btn.active`, `.ka-tab.active`, `.trade-tab.active` or the `#mNav` active button with an underline, background or top bar, move that visual onto `.pm-pill` (`[data-theme="x"] .tabs .pm-pill{…}`) and neutralise it on `.active` itself. Leave text colour and weight on `.active`.
  - Tabs stack above the pill (`z-index`).
  - The trade-tab colours that differ for buy, sell and bet (`.trade-tab.buy.active` and so on) become pill variants, using a `data-tone` attribute on the row set from the active tab.

- [ ] **Step 4: Run the tests.** Run `node tests/browser/pill-glide.mjs` → `ok`. Then the full browser suite → no FAIL. The `skins`, `achievements`, `bets-trade`, `phone-nav` and `practice` tests touch tabs.

- [ ] **Step 5: Commit** with `git commit -m "Motion: active tab marker glides between tabs"` plus the trailers.

### Task 3: Hold to confirm

**Files:**
- Modify: `index.html`:
  - the cash-out `confirm` at about line 3567;
  - the league actions at about 5223 (chat delete), 5228 (remove member), 5257 (delete league) and 5263 (leave league), plus the HTML that builds those buttons;
  - the re-render points: the bets table render and `lgLoadView` / the league poll.
- Test: `tests/browser/hold-confirm.mjs`

**Interfaces:**
- Consumes: `motionOK()`.
- Produces:
  - `bindHold(root: HTMLElement, selector: string, opts: { ms: number | (btn)=>number, note: (btn)=>string, onConfirm: (btn)=>void }): void`.
    - It is delegated on `root`, so it survives rebuilt children.
    - Pointer and keyboard (Space/Enter held) start a hold.
    - A release under 150ms shows a hint line "Hold to confirm" for 2000ms.
    - A release after 150ms but before `ms` cancels and drains the fill.
    - A finished hold calls `onConfirm` once.
  - `holdBusy(): boolean`, true while any hold is in progress.
  - `holdAfter(fn: ()=>void): void`, which runs `fn` now if no hold is in progress, otherwise once the hold ends (confirm or cancel).
  - Button markup is `<button class="pm-hold" data-hold-ms="…">Label<span class="pm-hold-fill" aria-hidden="true"></span></button>`. The note appears in a sibling `<div class="pm-hold-note" role="status">` placed straight after the button, with its text captured at press time.
  - Chat delete uses no note. Its label switches to "Hold to delete" while pressed.

- [ ] **Step 1: Write `tests/browser/hold-confirm.mjs`.** Use the routes and fixtures from `tests/browser/league-link.mjs` and `tests/browser/bets-trade.mjs`. Checks:
  - `tap hint`: click `#lgDelete` (owner). The note shows "Hold to confirm" and no `delete_league` call is made. After 2.1s the hint is gone.
  - `cancel`: press for 700ms and release. No call is made, and the fill's scale goes back to 0 within 300ms.
  - `complete`: `page.mouse.down()` on `#lgDelete`, wait 1600ms, `up()`. Exactly one `delete_league` call is made. The note during the hold contains the league name and "can't be undone".
  - `times`:
    - Leave league completes at 1000ms, not at 700ms.
    - Remove member: the note contains "They'll need a new code to rejoin".
    - Chat delete completes at 600ms, and its label reads "Hold to delete" while pressed.
    - Cash out: hold 800ms → one cash-out RPC. The note shows the payout captured at press time, and a price update during the hold doesn't change the note text.
  - `survives re-render`: start holding `#lgDelete`, then trigger the league poll or `lgLoadView()` at 500ms. The hold still completes at 1500ms with one call. The deferred re-render then runs, and its effect is visible.
  - `keyboard`: focus `#lgLeave` and hold Space for 1100ms with `keyboard.down` / `up`. One `leave_league` call.
  - `no confirm()`: `page.on('dialog')` never fires in any test.
  - `touch`: on a context with `hasTouch:true`, a `touchstart` / `touchend` 1600ms apart on `#lgDelete` completes. The button's computed `user-select` is `none`.
  - `reduced motion`: the hold still requires the full time, and the fill has no transition easing other than linear.

- [ ] **Step 2: Run it.** → FAIL.

- [ ] **Step 3: Implement `bindHold`, `holdBusy` and `holdAfter`, and replace the five `confirm()` calls.**
  - **Fill:** `transform: scaleX(progress)` driven by `requestAnimationFrame`, so a re-render can't stall it. Use the theme's `--drop` colour (danger) for delete, remove and leave, and `--accent` for cash out.
  - **Long-press menus:** prevent `contextmenu` on `.pm-hold`.
  - **Re-renders:** wrap the bets-table re-render and `lgLoadView`'s DOM replacement in `holdAfter`.

- [ ] **Step 4: Run the tests.** Run `node tests/browser/hold-confirm.mjs` → `ok`. Then the full suite → no FAIL. Update any existing test that accepted a `confirm()` dialog for these actions so it holds instead. Search tests for `dialog` and `accept()`.

- [ ] **Step 5: Commit** with `git commit -m "Motion: hold to confirm replaces Are you sure pop-ups"` plus the trailers.

### Task 4: Magnetic buttons and skeleton handoffs

**Files:**
- Modify: `index.html`:
  - the hero `Play free` button, the Go Pro plan buttons, and the trade box submit button(s);
  - `#heroChartTitle` / the hero chart box, `#cwName` / the club-of-the-week card, the `renderTable` rows, the leagues list, and `achPanelNote('Loading your achievements…')`.
- Test: `tests/browser/magnet-skeleton.mjs`

**Interfaces:**
- Consumes: `motionOK()`.
- Produces:
  - `magnetize(el: HTMLElement): void`.
    - It does nothing unless `matchMedia('(hover:hover) and (pointer:fine)').matches && motionOK()`.
    - Within 60px of the button's edge, the button translates towards the pointer by up to 6px, eased. It springs back over 250ms on leave.
    - Only `transform` is used, and it is applied to an inner wrapper or to the button itself without changing layout.
  - `skelSwap(box: HTMLElement, render: ()=>void): void`, which crossfades from the skeleton to the content in 200ms.
    - It fades the skeleton out (or swaps instantly when `!motionOK()`), then calls `render`.
    - Skeleton markup uses `.pm-skel` blocks (rounded bars using `--border-soft`). The shimmer runs only under `no-preference`.

- [ ] **Step 1: Write `tests/browser/magnet-skeleton.mjs`** with these checks:
  - `magnet desktop`: at 1280px, move the mouse to 20px left of `Play free`'s left edge at its vertical centre. Its computed transform translateX is negative and its magnitude is at most 6. Move away by 200px: within 400ms it is back to 0.
  - `magnet touch`: a context with `hasTouch:true` and `isMobile:true` and the same moves leaves the transform `none`.
  - `magnet reduced`: with `reducedMotion:'reduce'`, the transform stays `none`.
  - `magnet buttons`: `magnetize` is applied to the hero Play free button, each Go Pro plan button and the trade submit button. Assert a `data-magnet` attribute is present on each.
  - `skeletons while loading`: delay the harness `teams` route by 1500ms (pass `routes: { teams: async () => { await sleep(1500); return TEAMS; } }`, as `tests/browser/phone-nav.mjs` passes `teams`). Then:
    - while waiting, the explorer table body holds at least 5 `.pm-skel` rows;
    - the hero chart box and the club-of-the-week card contain `.pm-skel`;
    - the text "Loading market…" / "Loading the market…" is not visible.
  - **After the data arrives:** no `.pm-skel` remains. The explorer table's height changed by under 40px between the skeleton and the content at 1280px, so nothing jumps.
  - `skeletons leagues and achievements`: signed in, delay `rpc/my_leagues` and `rpc/my_achievements` by 1000ms. Skeletons show in the leagues list and the achievements panel, then swap to the content.
  - `error keeps text`: if `rpc/my_achievements` returns a 500, the existing error text shows, not a skeleton.
  - `no overflow`: at 320px in all 15 themes, the skeletons cause no overflow.

- [ ] **Step 2: Run it.** → FAIL.

- [ ] **Step 3: Implement `magnetize`, `skelSwap` and the skeleton markup**, replacing the five "Loading…" texts.

- [ ] **Step 4: Run the tests.** Run `node tests/browser/magnet-skeleton.mjs` → `ok`. Then the full suite → no FAIL. Update any existing test that waited for the "Loading…" strings.

- [ ] **Step 5: Commit** with `git commit -m "Motion: magnetic main buttons and skeleton loading states"` plus the trailers.

### Task 5: Club search with search expand

**Files:**
- Modify: `index.html` (the `#explorer .sec-head` at about line 2132, plus new search JS next to `renderTable` at about 3180)
- Test: `tests/browser/club-search.mjs`

**Interfaces:**
- Consumes: `motionOK()`; `tabBar` and `renderTable(key)`; `openTrade(id, name, price)` (index.html at about 6013); `leagues` (keyed object, each with `label` and `teams[]` of `{id, name, price}`).
- Produces:
  - `normalizeName(s: string): string`, which lowercases, strips accents (NFD, then removes combining marks) and collapses spaces.
  - `searchClubs(q: string): Array<{id, name, key, label, price}>`, with at most 8 results.
    - It searches every `leagues` key except `championsleague`, `europa` and `cups`. `national` is included.
    - It matches when any word of `normalizeName(name)` starts with `normalizeName(q)`, or when the whole name starts with it.
    - Order: whole-name prefix matches first, then alphabetical.
    - The same club `id` appears only once.
    - `q` under 1 character returns [].
  - DOM:
    - `<div class="club-search" id="clubSearch">` holding:
      - `<button id="clubSearchBtn" aria-label="Search clubs" aria-expanded="false">` (magnifier SVG);
      - `<input id="clubSearchInput" type="search" placeholder="Search clubs" role="combobox" aria-controls="clubSearchList">`;
      - a ✕ `<button id="clubSearchClose" aria-label="Close search">`;
      - `<ul id="clubSearchList" role="listbox">`.
    - Options are `<li role="option" data-id data-key>` showing the name, the league label and the price formatted the way `renderTable` formats it, or "—".

- [ ] **Step 1: Write `tests/browser/club-search.mjs`** with these checks:
  - `disabled before load`: delay the clubs route by 1000ms. `#clubSearchBtn` is `disabled`, then enabled once the clubs load.
  - `expand`:
    - Click `#clubSearchBtn`. `aria-expanded="true"`, the input is focused, and the `#clubSearch` width grows. Sampled at 60ms, the width is strictly between the collapsed and expanded widths, which proves it animates.
    - Escape collapses it, `aria-expanded="false"`, and focus returns to the button.
    - A blur while empty collapses it.
    - The ✕ button collapses it and clears the box.
  - `matches`: with the default `leagues` data:
    - "ars" → the first option is Arsenal;
    - "united" → includes Manchester United and Newcastle United;
    - "ATL" → matches an accented club if the data has one. Otherwise add one through the route fixture (`{name:'Atlético Madrid'}` in `laliga`) and check "atletico" finds it;
    - "zzz" → one non-option row: `No clubs match 'zzz'`;
    - at most 8 options.
  - `no duplicates`: a club present in both `epl` and `championsleague` appears once, labelled "Premier League".
  - `choose`:
    - ArrowDown then Enter on "ars" makes `#tabBar .tab-btn.active` the Premier League tab and scrolls the Arsenal row into view (in the viewport).
    - The row gets a `pm-flash` class that is removed within 1500ms.
    - Signed in, the trade box opens for Arsenal (the `#tradeOverlay` or its equivalent has class `open` and shows "Arsenal").
    - Signed out, no trade box opens.
  - `phones`: at 320px and 375px, expanded, the input is at least 200px wide. It sits on its own line under the section title, and nothing overflows in any of the 15 themes. The results list overlays the content: `position:absolute`, and the table's top doesn't move when the list opens.
  - `reduced motion`: the expand has `transition-duration: 0s`.

- [ ] **Step 2: Run it.** → FAIL.

- [ ] **Step 3: Implement `normalizeName`, `searchClubs` and the search UI.**
  - **The expand:** a transition on `#clubSearch`'s `max-width` (or `width`) from the button size to `min(320px, 100%)`, with the input's opacity fading in. This is the one place a non-transform property animates. It's acceptable because the element is small and absolutely isolated in the header.
  - **Narrow screens:** at 640px or less, the expanded search takes `flex-basis:100%` on its own line.
  - **Enabling:** enable `#clubSearchBtn` in the clubs-loaded path where `teamsLoaded` becomes true.

- [ ] **Step 4: Run the tests.** Run `node tests/browser/club-search.mjs` → `ok`. Then the full suite → no FAIL, including the phone-nav overflow loop.

- [ ] **Step 5: Add the README note.** Under "## Common tasks", or a new "## Transitions" section, write 5 lines:
  - what each effect is;
  - that every effect is off with reduced motion;
  - that the hold times are in the `bindHold` calls.

- [ ] **Step 6: Commit** with `git commit -m "Club search: tap the search icon in Market to find any club"` plus the trailers.
