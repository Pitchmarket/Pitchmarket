# Visitor stats Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin-only Stats tab showing visits (today / 7 / 30 days), countries, a 30-day chart, and how often each signed-in player visits.

**Architecture:** The site sends one `log_visit(country)` call per tab per 30 minutes; the database stores it (with the player's id when signed in); `admin_visitor_stats()` returns everything the admin tab draws.

**Tech Stack:** Supabase Postgres, vanilla JS (index.html, admin.html), Chart.js (already loaded in admin), Playwright browser tests.

**Spec:** `docs/superpowers/specs/2026-12-01-visitor-stats-design.md`

## Global Constraints
- No IP addresses, no cookies, no identifier for signed-out visitors; `sessionStorage` only, no id stored.
- Admin accounts (`is_admin()` at visit time, i.e. the admin email) and `profiles.hidden_from_leaderboard` accounts are left out of every number.
- Regular = active on 3+ of the last 7 UK days; Drifting = last visit 7+ days ago but within 30.
- UK days (`Europe/London`) for "today", charts and day counts.
- SQL in `supabase-stats-1.sql` (safe to run twice) and identically in `supabase-schema.sql`; security definer + `set search_path = public` + revoke from public/anon/authenticated, then grants as stated.
- Site and admin keep working before the SQL is run.

## Review Focus
1. Reload spam: a signed-in player reloading every second adds at most one row per 30 minutes (DB rule), and the page sends at most one call per tab per 30 minutes.
2. A junk country (`'<script>'`, `'gb'`, long text) is stored as null and shows as "Unknown".
3. Non-admins (and anon) get "Not authorized" from `admin_visitor_stats`; nobody can read `site_visits` directly.
4. The visit note never delays or breaks the page (missing function, offline).
5. Admin's own visits don't count.

---

### Task 1: Database
**Files:** Create `supabase-stats-1.sql`; Modify `supabase-schema.sql`; Test `tests/sql/stats.test.sql`
**Produces:**
- `site_visits(id bigserial pk, at timestamptz not null default now(), day date not null, country text, user_id uuid references auth.users on delete cascade)`; index on `(day)`, `(user_id, at)`; RLS on, no policies; revoke all from anon, authenticated.
- `log_visit(p_country text) returns void` — granted to anon, authenticated. Skips when `is_admin()` or the caller's profile is hidden; `country = case when p_country ~ '^[A-Z]{2}$' then p_country end`; for a signed-in caller, does nothing if they have a row in the last 30 minutes.
- `admin_visitor_stats() returns jsonb` — granted to authenticated, `'Not authorized'` unless `is_admin()`. Shape:
  `{"totals": {"today": {"visits": n, "players": n}, "d7": {...}, "d30": {...}}, "daily": [{"day": "YYYY-MM-DD", "visits": n, "players": n}] (30 entries, oldest first, zeros filled), "countries": [{"country": "GB"|null, "visits": n}] (last 30 days, most first), "players": [{"name": text, "last_visit": ts, "days_7": n, "days_30": n, "tag": "regular"|"drifting"|null}] (players with a visit in the last 30 days, sorted by days_30 desc, then last_visit desc)}`.
- [ ] Test: insert visits for players/anon across days; assert totals, 30 zero-filled daily rows, country null for `'gb'`/`'<x>'`, 30-minute rule (second call within 30 min adds nothing; anon calls always add), admin and hidden accounts not stored, tags, `'Not authorized'` for non-admin and anon, anon/authenticated can't select `site_visits`, an upgrade run of the file twice.
- [ ] Run SQL tests (fail), implement, run (pass), commit.

### Task 2: Site sends the visit note
**Files:** Modify `index.html`; Test `tests/browser/visits.mjs`
**Produces:** `visitCountry() -> 'GB'|…|null` from the time zone (`Intl…timeZone`, a map of common zones) or, failing that, the language region (`navigator.language` like `en-GB`); `noteVisit()` called once after load and again after sign-in (so the visit is linked to the player), sending `log_visit` only when `sessionStorage['pm-visit-at']` is missing or 30+ minutes old (signed-in state change bypasses the 30-minute page check once so the DB links the player; the DB's own 30-minute rule still applies).
- [ ] Test: one `log_visit` call on load with `p_country` from an emulated time zone (`Europe/London` → `GB`, `America/New_York` → `US`); a reload within the tab adds no call; a 404 from `log_visit` causes no page errors.
- [ ] Implement, run all browser tests, commit.

### Task 3: Admin Stats tab
**Files:** Modify `admin.html`, `README.md`; Test `tests/browser/admin-stats.mjs`
- Tab **Stats**: three total cards, a line/bar chart of the 30 daily rows (visits and players), a countries list with name (via `Intl.DisplayNames`), count and share (null → "Unknown"), a players table (name, last visit "today"/"N days ago", days in last 7, days in last 30, tag badge). Missing function → "Run supabase-stats-1.sql to turn on visitor stats." Everything escaped.
- README: a short "Visitor stats" section (what's counted, what isn't, the SQL file).
- [ ] Test: renders numbers, chart created, "Unknown" for null country, Regular/Drifting badges, escaped name, missing-function note, no page errors.
- [ ] Implement, run all tests, commit.
