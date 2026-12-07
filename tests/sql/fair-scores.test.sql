-- Fair league scores (supabase-fair-1.sql): Kickabout pays 5, and weekly
-- scores and the Classic table leave out bonus coins (Kickabout and
-- achievements), with each coin placed by when it landed against when each
-- snapshot was taken.
-- The migration runs twice, then supabase-leagues-2.sql and
-- supabase-chat-1.sql are run again (they redefine close_matchweeks), and
-- the fair scores must still apply. Those files commit, which is why they
-- come before the test transaction; together they leave the database as
-- supabase-schema.sql has it. The rest runs in one transaction and rolls
-- back.

\ir ../../supabase-fair-1.sql
\ir ../../supabase-fair-1.sql
\ir ../../supabase-leagues-2.sql
\ir ../../supabase-chat-1.sql

begin;

-- Players 1..9: 1 Ann (bonus only), 2 Ben (trades and Kickabout), 3 Col
-- (coins around the Sunday boundary), 4 Dee (snapshots from before the
-- migration, with no taken_at), 5 Eli (no snapshots), 6 Fin (zero start),
-- 7 Gil (Kickabout only, week 2), 8 Hus (Classic, in from before the
-- season), 9 Ivo (Classic, joined midweek).
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'fa-0000-0000-0000-00000000000f')::uuid, 'fair' || n || '@example.com'
from generate_series(1, 9) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'fa-0000-0000-0000-00000000000f')::uuid $$;
update public.profiles p set display_name = v.name
from (values (1, 'Ann'), (2, 'Ben'), (3, 'Col'), (4, 'Dee'), (5, 'Eli'), (6, 'Fin'), (7, 'Gil'),
            (8, 'Hus'), (9, 'Ivo')) v(n, name)
where p.id = pg_temp.u(v.n);
create function pg_temp.as_player(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'fair' || n || '@example.com')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
-- A London wall-clock time as a timestamptz.
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;
-- A Kickabout win (5 coins), landing at a UK time.
create function pg_temp.kick(n int, p_day date, p_game text, p_at text) returns void language sql as
$$ insert into public.game_plays (user_id, day, game, finished, won, coins, updated_at)
   values (pg_temp.u(n), p_day, p_game, true, true, 5, pg_temp.uk(p_at)) $$;
-- An achievement reward, landing at a UK time.
create function pg_temp.ach(n int, p_code text, p_key text, p_reward int, p_at text) returns void language sql as
$$ insert into public.achievements_earned (user_id, code, period_key, reward, earned_at)
   values (pg_temp.u(n), p_code, p_key, p_reward, pg_temp.uk(p_at)) $$;

-- ---------- Installed ----------

do $$ begin
  assert (select count(*) from pg_trigger where tgname = 'player_week_scores_fair'
          and tgrelid = 'public.player_week_scores'::regclass) = 1, 'one fair-score trigger';
  assert (select count(*) from pg_trigger where tgname = 'portfolio_snapshot_taken_at'
          and tgrelid = 'public.portfolio_snapshots'::regclass) = 1, 'one taken_at trigger';
  assert (select count(*) from pg_proc where proname = 'close_matchweeks') = 1, 'one close_matchweeks';
  assert (select count(*) from pg_proc where proname = 'league_classic_table') = 1, 'one Classic table';
  assert (select count(*) from pg_proc where proname = 'bonus_coins') = 1, 'one bonus_coins';
  -- bonus_coins is internal; the Classic table keeps its grants.
  assert not has_function_privilege('anon', 'public.bonus_coins(uuid, timestamptz, timestamptz)', 'execute'), 'anon: no bonus_coins';
  assert not has_function_privilege('authenticated', 'public.bonus_coins(uuid, timestamptz, timestamptz)', 'execute'),
    'authenticated: no bonus_coins';
  assert not has_function_privilege('authenticated', 'public.player_week_scores_fair()', 'execute'), 'no trigger function';
  assert not has_function_privilege('authenticated', 'public.portfolio_snapshot_taken_at()', 'execute'), 'no trigger function';
  assert has_function_privilege('authenticated', 'public.league_classic_table(bigint)', 'execute'), 'Classic: authenticated';
  assert not has_function_privilege('anon', 'public.league_classic_table(bigint)', 'execute'), 'Classic: not anon';
  assert pg_get_function_result('public.league_classic_table(bigint)'::regprocedure)
    = 'TABLE(rank integer, member_id bigint, display_name text, tier text, pct numeric)', 'Classic columns unchanged';
end $$;

-- ---------- Kickabout pays 5 ----------

insert into public.players (id, name, birth_date, nationality, position_group, active)
values ('QF1', 'Fair One', '1990-01-01', 'England', 'Forward', true),
       ('QF2', 'Fair Two', '1991-01-01', 'Spain', 'Defender', true);
insert into public.player_careers (player_id, seq, club, start_year) values ('QF2', 1, 'Club A', 2010);
insert into public.daily_puzzles (day, game, player_id) values
  (public.kickabout_day(), 'scouted', 'QF1'), (public.kickabout_day(), 'journeyman', 'QF2');
update public.profiles set coin_balance = 1000 where id = pg_temp.u(9);

set role authenticated;
do $$ begin
  perform pg_temp.as_player(9);
  perform public.kickabout_guess('scouted', 'QF1');
  assert (select coin_balance from public.profiles where id = pg_temp.u(9)) = 1005, 'a win pays 5';
  assert (select coins from public.game_plays where user_id = pg_temp.u(9) and game = 'scouted') = 5, 'play records 5';
  assert pg_temp.err($q$ select public.kickabout_guess('scouted', 'QF1') $q$) like 'You''ve finished today''s game%',
    'no second go at the same game';
  assert (select coin_balance from public.profiles where id = pg_temp.u(9)) = 1005, 'a second win the same day pays nothing';
  perform public.kickabout_guess('journeyman', 'QF2');
  assert (select coin_balance from public.profiles where id = pg_temp.u(9)) = 1010, 'another game pays 5 more';
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
delete from public.game_plays where user_id = pg_temp.u(9);
update public.profiles set coin_balance = 2000 where id = pg_temp.u(9);

-- ---------- Weekly scores ----------
-- Season starts Saturday 5 Sep 2026. Week 1 is Mon 7 to Sun 13 Sep, week 2
-- Mon 14 to Sun 20 Sep. The nightly job takes each Sunday's snapshot at
-- 03:23 UK on the Monday (03:23 UTC is 03:23 UK in winter), then closes the week.
delete from public.matchweeks;
insert into public.site_settings (key, value)
values ('season', '{"start":"2026-09-05T11:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;

insert into public.portfolio_snapshots (user_id, day, value, taken_at) values
  -- Ann: only 2 Kickabout wins and a 20-coin achievement.
  (pg_temp.u(1), '2026-09-06', 2000, pg_temp.uk('2026-09-07 03:23')),
  (pg_temp.u(1), '2026-09-13', 2030, pg_temp.uk('2026-09-14 03:23')),
  -- Ben: +100 trading and 2 Kickabout wins.
  (pg_temp.u(2), '2026-09-06', 2000, pg_temp.uk('2026-09-07 03:23')),
  (pg_temp.u(2), '2026-09-13', 2110, pg_temp.uk('2026-09-14 03:23')),
  -- Col: coins late Sunday, early Monday before the snapshot, and from the
  -- nightly achievement check just after it.
  (pg_temp.u(3), '2026-09-06', 2000, pg_temp.uk('2026-09-07 03:23')),
  (pg_temp.u(3), '2026-09-13', 2010, pg_temp.uk('2026-09-14 03:23')),
  (pg_temp.u(3), '2026-09-20', 2030, pg_temp.uk('2026-09-21 03:23')),
  -- Fin: a zero start scores 0.
  (pg_temp.u(6), '2026-09-06',    0, pg_temp.uk('2026-09-07 03:23')),
  (pg_temp.u(6), '2026-09-13',  100, pg_temp.uk('2026-09-14 03:23')),
  -- Gil: one Kickabout win in week 2.
  (pg_temp.u(7), '2026-09-13', 2000, pg_temp.uk('2026-09-14 03:23')),
  (pg_temp.u(7), '2026-09-20', 2005, pg_temp.uk('2026-09-21 03:23'));
-- Dee's snapshots were saved before the migration: no taken_at.
insert into public.portfolio_snapshots (user_id, day, value, taken_at) values
  (pg_temp.u(4), '2026-09-06', 2000, null), (pg_temp.u(4), '2026-09-13', 2015, null);

select pg_temp.kick(1, '2026-09-08', 'scouted', '2026-09-08 12:00');
select pg_temp.kick(1, '2026-09-08', 'linkup', '2026-09-08 12:30');
select pg_temp.ach(1, 'b_first_trade', 'B', 20, '2026-09-09 10:00');
select pg_temp.kick(2, '2026-09-10', 'scouted', '2026-09-10 19:00');
select pg_temp.kick(2, '2026-09-11', 'scouted', '2026-09-11 19:00');
-- Col: Sunday 23:50 and Monday 01:00 (Monday's Kickabout day, but before
-- Monday's 03:23 snapshot) are both in Sunday's snapshot: week 1. The
-- nightly check pays at 03:25, after the snapshot: week 2.
select pg_temp.kick(3, '2026-09-13', 'scouted', '2026-09-13 23:50');
select pg_temp.kick(3, '2026-09-14', 'linkup', '2026-09-14 01:00');
select pg_temp.ach(3, 'b_first_trade', 'B', 20, '2026-09-14 03:25');
-- Dee: with no taken_at, Sunday's snapshot was taken some time from Sunday
-- 06:00 to Monday 06:00 UK, so coins then are left out of both weeks.
select pg_temp.kick(4, '2026-09-07', 'scouted', '2026-09-07 01:00');      -- maybe in the start snapshot
select pg_temp.kick(4, '2026-09-09', 'scouted', '2026-09-09 12:00');      -- surely in the week
select pg_temp.kick(4, '2026-09-13', 'scouted', '2026-09-13 12:00');      -- maybe after the end snapshot
select pg_temp.kick(6, '2026-09-09', 'scouted', '2026-09-09 12:00');
select pg_temp.kick(7, '2026-09-16', 'scouted', '2026-09-16 12:00');

do $$ begin
  -- Col's three coins land in exactly one week each.
  assert public.bonus_coins(pg_temp.u(3), pg_temp.uk('2026-09-07 03:23'), pg_temp.uk('2026-09-14 03:23')) = 10,
    'Col week 1: Sunday night and Monday early';
  assert public.bonus_coins(pg_temp.u(3), pg_temp.uk('2026-09-14 03:23'), pg_temp.uk('2026-09-21 03:23')) = 20,
    'Col week 2: the nightly check''s reward';
  assert public.bonus_coins(pg_temp.u(1), '-infinity', 'infinity') = 30, 'Ann: 10 Kickabout + 20 achievement';
end $$;

do $$ begin
  assert public.close_matchweeks(pg_temp.uk('2026-09-14 03:23')) = 1, 'Monday 14 Sep closes week 1';
  assert (select pct from public.player_week_scores where week_end = '2026-09-13' and user_id = pg_temp.u(1)) = 0.00,
    'Ann: bonus only scores 0.00';
  assert (select pct from public.player_week_scores where week_end = '2026-09-13' and user_id = pg_temp.u(2)) = 5.00,
    'Ben: +100 on 2000 scores 5.00, not 5.50';
  assert (select pct from public.player_week_scores where week_end = '2026-09-13' and user_id = pg_temp.u(3)) = 0.00,
    'Col week 1: 0.00';
  assert (select pct from public.player_week_scores where week_end = '2026-09-13' and user_id = pg_temp.u(4)) = 0.50,
    'Dee: only the coin surely in the week is taken off: (2015 - 5) / 2000';
  assert (select pct from public.player_week_scores where week_end = '2026-09-13' and user_id = pg_temp.u(6)) = 0,
    'Fin: zero start scores 0';
  assert not exists (select 1 from public.player_week_scores where week_end = '2026-09-13' and user_id = pg_temp.u(5)),
    'Eli: no snapshots, no score';
end $$;

-- Without achievements_earned (before supabase-achievements-1.sql), week 2
-- still closes, counting Kickabout only.
savepoint no_achievements;
alter table public.achievements_earned rename to achievements_earned_hidden;
do $$ begin
  assert public.close_matchweeks(pg_temp.uk('2026-09-21 03:23')) = 1, 'week 2 closes without achievements';
  assert (select pct from public.player_week_scores where week_end = '2026-09-20' and user_id = pg_temp.u(7)) = 0.00,
    'Gil: Kickabout still taken off';
  assert (select pct from public.player_week_scores where week_end = '2026-09-20' and user_id = pg_temp.u(3)) = 1.00,
    'Col: with no achievements table, its reward isn''t known: 2030 / 2010';
end $$;
rollback to savepoint no_achievements;

do $$ begin
  assert public.close_matchweeks(pg_temp.uk('2026-09-21 03:23')) = 1, 'week 2 closes';
  assert (select pct from public.player_week_scores where week_end = '2026-09-20' and user_id = pg_temp.u(3)) = 0.00,
    'Col week 2: the 03:25 reward is taken off here, once';
  assert (select pct from public.player_week_scores where week_end = '2026-09-20' and user_id = pg_temp.u(7)) = 0.00,
    'Gil week 2: 0.00';
end $$;

-- A row written without both snapshots keeps the pct it was given.
insert into public.matchweeks (week_end, season_start, status) values ('2026-09-27', '2026-09-05T11:00:00Z', 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values ('2026-09-27', pg_temp.u(3), 3.21);
do $$ begin
  assert (select pct from public.player_week_scores where week_end = '2026-09-27' and user_id = pg_temp.u(3)) = 3.21,
    'no end snapshot: pct kept';
end $$;

-- A snapshot taken again on the same trading day records the new time.
do $$ begin
  update public.portfolio_snapshots set value = value where user_id = pg_temp.u(7) and day = '2026-09-20';
  assert (select taken_at from public.portfolio_snapshots where user_id = pg_temp.u(7) and day = '2026-09-20') = now(),
    're-taken snapshot: taken_at refreshed';
  assert (select taken_at from public.portfolio_snapshots where user_id = pg_temp.u(4) and day = '2026-09-06') is null,
    'old snapshot: still null';
end $$;

-- ---------- Classic table ----------
-- Hus was in from before the season: 2000 at the season start. Coins from
-- before the season start aren't taken off (the reset wiped them).
-- Ivo joined Wednesday 23 Sep with 2100, which already held 25 bonus coins.
delete from public.game_plays where user_id in (pg_temp.u(8), pg_temp.u(9));
insert into public.leagues (name, type, owner_id, invite_code) values ('Fair', 'classic', pg_temp.u(8), 'FAIRFF');
insert into public.league_members (league_id, user_id, joined_at, left_at, join_value)
select id, pg_temp.u(8), pg_temp.uk('2026-08-20 10:00'), null, 1500 from public.leagues where invite_code = 'FAIRFF';
insert into public.league_members (league_id, user_id, joined_at, left_at, join_value)
select id, pg_temp.u(9), pg_temp.uk('2026-09-23 10:00'), null, 2100 from public.leagues where invite_code = 'FAIRFF';

select pg_temp.kick(8, '2026-09-01', 'scouted', '2026-09-01 12:00');      -- before the season: not taken off
select pg_temp.kick(8, '2026-09-15', 'scouted', '2026-09-15 12:00');
select pg_temp.kick(8, '2026-09-16', 'scouted', '2026-09-16 12:00');
select pg_temp.ach(8, 'b_first_trade', 'B', 20, '2026-09-17 12:00');
select pg_temp.kick(9, '2026-09-22', 'scouted', '2026-09-22 12:00');      -- before joining: not taken off
select pg_temp.ach(9, 'b_first_trade', 'B', 20, '2026-09-23 09:59');      -- likewise
select pg_temp.kick(9, '2026-09-23', 'linkup', '2026-09-23 10:01');       -- after joining: taken off
-- Hus: 2000 + 30 bonus + 40 trading. Ivo: 2100 + 5 bonus + 50 trading.
update public.profiles set coin_balance = 2070 where id = pg_temp.u(8);
update public.profiles set coin_balance = 2155 where id = pg_temp.u(9);
create temp table fair_league as select id from public.leagues where invite_code = 'FAIRFF';
grant select on fair_league to authenticated;

set role authenticated;
do $$ declare r record; n int := 0; begin
  perform pg_temp.as_player(9);
  for r in select * from public.league_classic_table((select id from fair_league)) loop
    n := n + 1;
    case n
      when 1 then assert r.rank = 1 and r.display_name = 'Ivo' and r.pct = 2.38,
                     'Ivo: (2155 - 5) / 2100, only what he earned since joining ' || r::text;
      when 2 then assert r.rank = 2 and r.display_name = 'Hus' and r.pct = 2.00,
                     'Hus: (2070 - 30) / 2000 ' || r::text;
    end case;
  end loop;
  assert n = 2, 'two rows';
end $$;
reset role;

rollback;
