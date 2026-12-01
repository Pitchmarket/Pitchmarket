# Visitor stats: design (short)

_1 Dec 2026. Agreed with the organiser; calls the builder made are marked "(builder's call)"._

## Why
Before promoting PitchMarket the organiser wants to know **how many people come on, where they're from, and how often they come back**, in admin, visible only to them.

## Approaches
- **A. Our own stats in Supabase, shown in admin (chosen).** Free, all in one place, no cookies or IP addresses, so no cookie banner. Country is worked out from the visitor's time zone; visit frequency is exact for signed-in players, daily totals for everyone else.
- B. Cloudflare Web Analytics: exact countries, but lives outside admin and can't say how often players return.
- C. Both: two places to look.

## Goals
- Count visits: one per browser tab per 30 minutes (reloads and page-hopping don't inflate it) (builder's call).
- Country of each visit from the browser's time zone (`Intl.DateTimeFormat().resolvedOptions().timeZone` → 2-letter country), "Unknown" when it can't be told.
- For signed-in players, link the visit to their account so admin can show how often each one visits.
- Admin **Stats** tab:
  - Visits today, last 7 days, last 30 days; and distinct signed-in players in each.
  - A daily chart of the last 30 days (visits and signed-in players).
  - Top countries, last 30 days, with counts and share.
  - Players: display name, last visit, days active in the last 7 and 30 days, sorted by most active; tags **Regular** (active 3+ of the last 7 days) and **Drifting** (no visit for 7+ days, but visited in the last 30) (builder's call).

## Non-goals
- Tracking signed-out strangers across visits (needs an identifier, i.e. cookie consent).
- IP addresses, exact locations, cities, devices, referrers.
- Third-party analytics.

## Anti-goals
- Any data that identifies a signed-out visitor.
- Counting the organiser's own visits (admin accounts and accounts hidden from the leaderboard are left out).
- Slowing the page: the visit note is sent after the page has loaded and never blocks anything; failures are silent.
- Anyone but admin reading the stats.

## How
- New table `site_visits(id, at timestamptz default now(), day date (UK), country text, user_id uuid null)`; RLS on, no policies.
- `log_visit(p_country text)`: callable by anon and authenticated; stores `auth.uid()` when signed in; country must match `^[A-Z]{2}$` or becomes `null` ("Unknown"); for signed-in players at most one row per 30 minutes (extra calls are ignored).
- The site sends the note once per tab per 30 minutes, using `sessionStorage` (no identifier, cleared when the tab closes).
- `admin_visitor_stats()` (admin only) returns everything the tab shows in one call.
- A time-zone → country table in the page (the main zones of the countries players are likely in, plus a fallback using the browser's language region) (builder's call).
- SQL in `supabase-stats-1.sql`, safe to run twice, folded into `supabase-schema.sql`; the site and admin work if it hasn't been run yet (the Stats tab says to run it).
- Tests: SQL (counts, 30-minute rule, country check, admin-only), browser (site sends one note per tab, nothing when the function is missing; Stats tab renders and hides others' access).

## Left to the builder
Exact look of the tab and chart, the time-zone table's coverage, query details, wording.
