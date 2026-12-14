# Front Page and Phone Menu Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Plain-football front page copy and a 4-button phone bottom bar.

**Architecture:** Copy goes through the existing `siteContent` defaults (index.html ~2688 `hero`, ~2720 `classes`, section titles), mirrored in admin.html `settingsDefaults`. The help box HTML (~2129) is rewritten. The bar is a new fixed `<nav id="mNav">` shown at ≤860px.

**Tech Stack:** vanilla JS/CSS in index.html; Playwright tests in tests/browser (harness `openPage`).

**Spec:** `docs/superpowers/specs/2026-12-14-front-page-phone-nav-design.md`

## Global Constraints
- The exact wording is in the spec; use it verbatim.
- Desktop (>860px) layout and top menu are unchanged.
- Every theme in THEMES must render the bar legibly, using CSS variables only.
- No new libraries. Escape anything dynamic.
- Commit trailers: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`.

## Review Focus
1. **The bar covering things:** the trade box submit button, the chat send button, the footer, modals (the bar must sit under open modals), and the iPhone home indicator (`env(safe-area-inset-bottom)`).
2. **Signed-out taps** on My clubs and Me open sign-in, never a blank section.
3. **Admin-saved hero/classes text** still overrides the new defaults (expected); the README explains how to update it.
4. **No sideways scroll at 320px** with the bar.
5. **Old jargon** ("equity", "instrument", "bonds", "tenor", "coupon", "liquidity", "volatility") is gone from the default front page and the help box.

---

### Task 1: Plain-football copy (hero, help box, asset classes)
**Files:** `index.html`, `admin.html`, `README.md`, and any tests in `tests/browser/` that assert the old wording.
- [ ] Hero defaults and HTML fallbacks get the spec wording. A blank line3 is hidden. "How it works" opens the help box (`openHelp()`). "Play free" goes to `#explorer`.
- [ ] Help box: the 3 steps, plus one "More to explore" line covering Kickabout, the Spotlight, the watchlist and alerts, themes, and Practice. Keep the buttons and the "show every time" tick.
- [ ] Asset classes: "Club shares" and "Champions League runs" with plain descriptions. Title "Two ways to play"; eyebrow e.g. "WHAT YOU CAN BACK". Keep `icon` codes EQ and CL, so the live figures still fill in.
- [ ] admin.html `settingsDefaults` match.
- [ ] README: a note that admin-saved Hero, Section titles or Asset classes override the defaults, with what to paste to update them.
- [ ] Test (new or extended): the default hero text, no jargon words in `.hero` or `#helpOverlay` or `#classes`, and the "How it works" button opens the help box.
- [ ] Run all browser tests and the Node tests. Commit.

### Task 2: Phone bottom bar
**Files:** `index.html`; create `tests/browser/phone-nav.mjs`.
- [ ] A `<nav id="mNav">` with 4 buttons: `#mNavMarket`, `#mNavClubs`, `#mNavLeagues`, `#mNavMe`. Each has an inline SVG icon and a label (Market, My clubs, Leagues, Me) and `aria-current` on the active one. Hidden above 860px.
- [ ] Behaviour exactly as in the spec. For Leagues, reuse the existing code that opens the My leagues tab. For Me, reuse the `#mAccountBtn` handler.
- [ ] Highlight the current section on scroll. Use IntersectionObserver or a throttled scroll handler.
- [ ] Bottom padding on `body` (or the footer) equal to the bar's height plus the safe area. The bar's z-index is below `.modal-overlay`.
- [ ] Test `phone-nav.mjs` at 390×844:
  - The bar is visible; at 1280 wide it is hidden.
  - Signed out: My clubs opens `#authOverlay`, and Me opens `#authOverlay`.
  - Signed in (stub session): My clubs scrolls to `#portfolio`, Me opens `#nameOverlay`, Leagues shows the leagues tab.
  - The footer's last link and the trade box submit button are not covered by the bar (`elementFromPoint` at their centres).
  - No sideways scroll at 320px.
  - For each theme in THEMES, the bar's text colour differs from its background colour.
- [ ] Run all browser tests and the Node tests. Commit.
