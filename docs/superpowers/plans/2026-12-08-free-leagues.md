# Free Leagues and Share Links Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every player can own leagues (Free 1, Pro 3, Ultimate 5), and a share link `#join=CODE` joins a friend automatically after they sign up or sign in.

**Architecture:**
- `create_league` is redefined with per-tier limits.
- A new anon-callable `league_invite_preview(code)` lets the page show the league name to a signed-out visitor.
- `index.html` saves a pending code from the hash in localStorage and joins once a session exists.

**Tech Stack:** Supabase Postgres (plpgsql), vanilla JS `index.html`, the existing SQL and browser tests.

**Spec:** `docs/superpowers/specs/2026-12-08-free-leagues-design.md`

## Global Constraints
- **Ownership limits** are exactly: free **1**, pro **3**, ultimate **5**, using `user_tier(uid)`. The error text is `You can own up to N league(s) on your plan.`, with Pro/Ultimate upsell wording left to the builder; it is shown verbatim on the page. The other limits are unchanged: 20 per league, 10 memberships.
- Leagues already owned above the limit are kept. Only new creates are refused.
- **Share link:** `location.origin + location.pathname + '#join=' + code`. The share text is `Join my league NAME on PitchMarket: LINK`.
- **Pending code:** localStorage key `pm-join`, JSON `{code, at}`. It is ignored after 7 days and cleared after any join attempt, whether it succeeds or fails. Every localStorage access is wrapped in try/catch.
- **`league_invite_preview`** returns name, type, member count and full flag only. It never returns members or the owner.
- SQL goes in a new `supabase-leagues-3.sql`. It must be safe to run twice, wrapped in begin/commit, and byte-identical in `supabase-schema.sql` (`create_league` replaced in place; the new function placed next to it). Use security definer, `set search_path = public` and revoke/grant.
- Commit trailers: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_01RhqBjAm8kHCUW56x4XzDiw`.

## Review Focus
1. **A free player racing two creates at once** gets only 1 league. Covered by the existing advisory lock; check it is still taken before the count.
2. **A link opened while signed out,** followed by sign-up with email confirmation in the same browser, still joins after the first sign-in.
3. **A link to a full league, a changed code, or a league already joined:** a clear message (or, if already joined, just open the league), the pending code is cleared, and there is no loop.
4. **A malicious code in the hash** (HTML or quotes) is escaped everywhere it is shown, and the length is capped (12 characters, `[A-Za-z0-9]` only, or it is ignored).
5. **Before `supabase-leagues-3.sql` is run:** the preview RPC is missing, so the page falls back to "You've been invited to a league", with no error.

---

### Task 1: SQL limits and invite preview
**Files:**
- Create: `supabase-leagues-3.sql` and `tests/sql/leagues-3.test.sql`.
- Modify: `supabase-schema.sql` (`create_league` ~2707; the grants ~3234).

**Produces:**
- `create_league(p_name text, p_type text) returns bigint`, with the same signature and grants.
- `league_invite_preview(p_code text) returns jsonb`: `{name, type, members, full}`, or `null` when there is no such code. It normalises the code the same way as `join_league`. It is granted to anon and authenticated.

**Tests (in leagues-3.test.sql):**
- [ ] A free player creates 1 league; a 2nd is refused with "up to 1".
- [ ] Pro gets 3, the 4th is refused. Ultimate gets 5, the 6th is refused.
- [ ] Someone who downgrades from Ultimate with 5 leagues keeps all 5 and cannot create another.
- [ ] The preview returns the name, the type, the members count and `full=false`. At 20 members, `full=true`. An unknown code returns null. The lowercase or space-padded code works.
- [ ] The anon role can execute the preview, and its result has no member or owner keys.
- [ ] The file runs twice. The existing league tests still pass; update any that assert a free player can't create, and say why.

- [ ] Write the test and see it fail. Implement. Run `PGHOST=/var/tmp/pmpg PGPORT=5433 tests/run-sql-tests.sh` and see it all pass. Commit.

### Task 2: Site: create for everyone, share link, join from link, wording
**Files:**
- Modify: `index.html`, `README.md`.
- Create: `tests/browser/league-link.mjs`.
- Modify: `tests/browser/leagues.mjs` if it asserts the Pro-only note.

**Consumes:** `league_invite_preview` and `join_league` from Task 1.

**Changes:**
- [ ] `lgRenderCreate` no longer locks free players. The plan-checking states stay.
- [ ] `lgCodeHtml`:
  - The code is shown with "Copy link" (`#lgCopy`), which copies the share link, and "Share" (`#lgShare`), which uses `navigator.share({title, text, url})` when present and otherwise copies the link.
  - A cancelled share (AbortError) is ignored.
  - The note becomes "Send the link to your mates. They'll join as soon as they sign in. A new code stops the old link working."
- [ ] **Hash handling on load and on `hashchange`:**
  - `#join=CODE` that matches `^[A-Za-z0-9]{4,12}$` is saved to `pm-join`, then the hash is cleared with `history.replaceState`.
  - Make sure the welcome/help box does not also open on top on that visit.
- [ ] **A pending code with a session** (on load, and in `lgAuthChanged` when a session appears):
  - Call `join_league` and clear `pm-join`.
  - On success, or on the "already in this league" error, open the leagues tab on that league, with "You've joined NAME" or no message respectively. When already a member, find the league via `my_leagues` by the invite code, or just open the list.
  - Any other error shows as a toast or alert with the server message.
- [ ] **A pending code without a session:**
  - Open a small invite box with "You've been invited to NAME (n players)", or "...to a league" if the preview fails, plus "This league is full" when full.
  - Its buttons open the auth box in sign-up or sign-in mode.
  - Closing the box keeps the code until it expires.
- [ ] **Plan wording:**
  - Free gets "Create 1 private league".
  - `PRO_FEATS` gets "Own up to 3 private leagues".
  - `ULTIMATE_FEATS` gets "Own up to 5 private leagues".
  - The About text says anyone can create a private league (1 on the free plan, 3 on Pro, 5 on Ultimate).
  - The Rules text's "private leagues" in the Pro features list becomes "more private leagues".
- [ ] **README:**
  - Update the leagues line (~130).
  - Add: run `supabase-leagues-3.sql` once, after `supabase-fair-1.sql`; it is safe to run twice; re-running leagues-1/2 later means running leagues-3 again.
  - Note the admin-saved About/Rules pages need the same wording if they were saved.
- [ ] **Browser test `league-link.mjs`** (stub the RPCs through routes, as `leagues.mjs` does):
  - Signed out, `#join=ABC234` shows the invite box with the league name and stores `pm-join`.
  - With a session and a pending code, `join_league` is called once with `ABC234` and "You've joined" appears.
  - A `<b>` code in the hash is ignored.
  - A free player sees an enabled Create button.
  - The Share button copies the full link when there is no `navigator.share`.
- [ ] Run all browser tests and `node --test tests/*.test.mjs`, and see them pass. Commit.
