-- close_matchweeks keeps closing Classic weeks when H2H pairing fails
-- (supabase-leagues-2.sql): h2h_make_pairings is swapped for one that
-- raises, then put back. Runs in one transaction and rolls back, so it
-- leaves nothing behind.
begin;

insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ee-0000-0000-0000-00000000000e')::uuid, 'iso' || n || '@example.com'
from generate_series(1, 2) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ee-0000-0000-0000-00000000000e')::uuid $$;
-- A London wall-clock time as a timestamptz.
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;

-- Season starts Saturday 2 Jan 2027, so the first matchweek is Mon 4 Jan to
-- Sun 10 Jan. An H2H league with that week's fixture already made.
insert into public.site_settings (key, value)
values ('season', '{"start":"2027-01-02T12:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;
insert into public.portfolio_snapshots (user_id, day, value) values
  (pg_temp.u(1), '2027-01-03', 1000), (pg_temp.u(2), '2027-01-03', 1000),
  (pg_temp.u(1), '2027-01-10', 1100), (pg_temp.u(2), '2027-01-10', 1050);
insert into public.leagues (name, type, owner_id, invite_code)
values ('Iso', 'h2h', pg_temp.u(1), 'ISOH2H');
insert into public.league_members (league_id, user_id, joined_at, join_value)
select id, pg_temp.u(m), pg_temp.uk('2026-12-20 10:00'), 1000
from public.leagues, unnest(array[1, 2]) m where invite_code = 'ISOH2H';
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user)
select id, public.season_start(), '2027-01-10', 1, pg_temp.u(1), pg_temp.u(2)
from public.leagues where invite_code = 'ISOH2H';

-- Swap in a pairing job that always fails (keeping the real one to put back).
create temp table saved_def as
select pg_get_functiondef('public.h2h_make_pairings(timestamptz)'::regprocedure) as def;
create or replace function public.h2h_make_pairings(p_now timestamptz default null)
returns integer language plpgsql as $$ begin raise exception 'pairing broke'; end $$;

do $$ begin
  -- The swallowed failure is logged as a warning; keep the test output quiet.
  perform set_config('client_min_messages', 'error', true);
  assert public.close_matchweeks(pg_temp.uk('2027-01-11 03:23')) = 1, 'week still closes when pairing fails';
  assert (select status from public.matchweeks where week_end = '2027-01-10') = 'scored', 'week to 10 Jan scored';
  assert (select pct from public.player_week_scores where week_end = '2027-01-10' and user_id = pg_temp.u(1)) = 10.00,
    'week scores written';
  assert (select count(*) from public.player_week_scores where week_end = '2027-01-10') = 2, 'both players scored';
  assert (select status from public.h2h_fixtures where week_end = '2027-01-10' and home_user = pg_temp.u(1)) = 'scored',
    'H2H scoring still ran';
end $$;

-- Put the real pairing job back.
do $$ begin execute (select def from saved_def); end $$;
do $$ begin
  assert pg_get_functiondef('public.h2h_make_pairings(timestamptz)'::regprocedure) = (select def from saved_def),
    'pairing job restored';
end $$;

rollback;
