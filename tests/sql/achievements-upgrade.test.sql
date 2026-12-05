-- Running supabase-achievements-1.sql (twice) on an installed database
-- keeps the launch time and what players have earned, brings an older
-- achievements table (without needs_league) up to date, and
-- supabase-season-reset.sql also runs on a database without the
-- achievements tables. Commits (the scripts have their own transactions),
-- so it puts the launch time and season back and deletes its rows at the
-- end. Note: the reset script deletes every holding, trade, bet and
-- snapshot in the test database.

create temp table saved_settings as
  select key, value from public.site_settings where key in ('achievements_launch', 'season');

insert into auth.users (id, email) values ('00000001-ae00-0000-0000-0000000000ee', 'ach-upgrade@example.com');
insert into public.achievements_earned (user_id, code, period_key, reward)
values ('00000001-ae00-0000-0000-0000000000ee', 'b_first_trade', 'B', 10);
update public.site_settings set value = to_jsonb('2026-02-01T00:00:00Z'::timestamptz)
where key = 'achievements_launch';

-- An older draft: no needs_league column.
alter table public.achievements drop column needs_league;

\ir ../../supabase-achievements-1.sql
\ir ../../supabase-achievements-1.sql

do $$ begin
  assert public.achievements_launch() = '2026-02-01T00:00:00Z'::timestamptz, 'launch kept: ' || public.achievements_launch();
  assert (select count(*) from public.achievements_earned
          where user_id = '00000001-ae00-0000-0000-0000000000ee' and code = 'b_first_trade') = 1, 'earned kept';
  assert (select array_agg(code) from public.achievements where needs_league) = array['w_top3'], 'needs_league back';
  assert (select count(*) from public.achievements) = 70, 'catalogue';
  assert to_regprocedure('public.check_achievements(uuid, timestamptz)') is not null, 'check in place';
  assert to_regprocedure('public.my_achievements()') is not null, 'my_achievements in place';
  assert to_regprocedure('public.sweep_achievements(timestamptz)') is not null, 'sweep in place';
  assert (select count(*) from pg_proc where proname = 'check_achievements') = 1, 'one check_achievements';
  assert pg_get_constraintdef((select oid from pg_constraint where conname = 'notifications_kind_check'))
         like '%achievement%', 'achievement notifications allowed';
  assert not has_function_privilege('authenticated', 'public.sweep_achievements(timestamptz)', 'execute'),
    'sweep still private after a re-run';
end $$;

-- The reset without the achievements tables (file not run).
alter table public.achievements_earned rename to achievements_earned_hidden;
\ir ../../supabase-season-reset.sql
alter table public.achievements_earned_hidden rename to achievements_earned;

do $$ begin
  assert (select (value->>'start')::timestamptz > now() - interval '1 hour' from public.site_settings where key = 'season'),
    'season recorded without the achievements tables';
end $$;

-- Put things back.
delete from auth.users where id = '00000001-ae00-0000-0000-0000000000ee';
delete from public.site_settings where key in ('achievements_launch', 'season');
insert into public.site_settings (key, value) select key, value from saved_settings;
