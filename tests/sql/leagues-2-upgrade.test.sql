-- Running supabase-leagues-2.sql (twice) on an installed database keeps
-- existing leagues and fixtures, and supabase-season-reset.sql cancels the
-- H2H week in progress and also runs on a database without h2h_fixtures.
-- Commits (the scripts have their own transactions), so it puts the season
-- back and deletes its rows at the end. Note: the reset script deletes every
-- holding, trade, bet and snapshot in the test database.
-- This applies the migration on a database that already has it (from
-- supabase-schema.sql). The real live path, upgrading from the pre-branch
-- schema (supabase-schema.sql at 561042b), was verified by hand in the H2H
-- final review: run twice, then every function and the h2h_fixtures ACLs
-- matched a database loaded from the current supabase-schema.sql.

create temp table saved_season as select value from public.site_settings where key = 'season';

insert into auth.users (id, email) values
  ('c2100000-0000-0000-0000-000000000001', 'leagues2-upgrade-1@example.com'),
  ('c2200000-0000-0000-0000-000000000002', 'leagues2-upgrade-2@example.com');
insert into public.leagues (name, type, owner_id, invite_code)
values ('Upgrade', 'h2h', 'c2100000-0000-0000-0000-000000000001', 'UPGRD2');
insert into public.league_members (league_id, user_id, join_value)
select id, u, 1000 from public.leagues,
  unnest(array['c2100000-0000-0000-0000-000000000001', 'c2200000-0000-0000-0000-000000000002']::uuid[]) u
where invite_code = 'UPGRD2';
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status,
                                 home_pct, away_pct, home_points, away_points)
select id, '2026-09-05T12:00:00Z', '2026-09-13', 1, 'c2100000-0000-0000-0000-000000000001',
       'c2200000-0000-0000-0000-000000000002', 'scored', 1, 2, 0, 3
from public.leagues where invite_code = 'UPGRD2';
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user)
select id, '2026-09-05T12:00:00Z', '2026-09-20', 1, 'c2200000-0000-0000-0000-000000000002', null
from public.leagues where invite_code = 'UPGRD2';

\ir ../../supabase-leagues-2.sql
\ir ../../supabase-leagues-2.sql

do $$ begin
  assert (select count(*) from public.leagues where invite_code = 'UPGRD2' and type = 'h2h') = 1, 'league kept';
  assert (select count(*) from public.league_members m join public.leagues l on l.id = m.league_id
          where l.invite_code = 'UPGRD2') = 2, 'members kept';
  assert (select count(*) from public.h2h_fixtures f join public.leagues l on l.id = f.league_id
          where l.invite_code = 'UPGRD2') = 2, 'fixtures kept';
  assert (select home_points from public.h2h_fixtures where week_end = '2026-09-13'
            and home_user = 'c2100000-0000-0000-0000-000000000001') = 0, 'results kept';
  assert to_regprocedure('public.league_h2h_table(bigint)') is not null, 'table function in place';
  assert to_regprocedure('public.league_h2h_matchups(bigint, integer)') is not null, 'matchups function in place';
  assert (select count(*) from pg_proc where proname = 'close_matchweeks') = 1, 'one close_matchweeks';
end $$;

-- The reset cancels pending fixtures; scored ones stay.
\ir ../../supabase-season-reset.sql

do $$ begin
  assert (select status from public.h2h_fixtures where week_end = '2026-09-20'
            and home_user = 'c2200000-0000-0000-0000-000000000002') = 'cancelled', 'pending week cancelled';
  assert (select status from public.h2h_fixtures where week_end = '2026-09-13'
            and home_user = 'c2100000-0000-0000-0000-000000000001') = 'scored', 'scored week kept';
end $$;

-- Without h2h_fixtures (supabase-leagues-2.sql not run) the reset still runs.
alter table public.h2h_fixtures rename to h2h_fixtures_hidden;
\ir ../../supabase-season-reset.sql
alter table public.h2h_fixtures_hidden rename to h2h_fixtures;

do $$ begin
  assert (select (value->>'start')::timestamptz > now() - interval '1 hour' from public.site_settings where key = 'season'),
    'season recorded without h2h_fixtures';
end $$;

delete from public.site_settings where key = 'season';
insert into public.site_settings (key, value) select 'season', value from saved_season;
delete from auth.users where id in ('c2100000-0000-0000-0000-000000000001', 'c2200000-0000-0000-0000-000000000002');
