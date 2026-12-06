-- Achievements part 1 (supabase-achievements-1.sql): the catalogue, the
-- earned records, the launch time, the UK week/month helpers and the
-- weekly and monthly draws, and who can see or call what.
-- The first part runs the file twice and commits (the file has its own
-- transaction), so it puts the launch time back. The rest runs in one
-- transaction and rolls back.

-- ---------- Running the file again ----------

create temp table saved_launch as
  select value from public.site_settings where key = 'achievements_launch';

do $$ begin
  assert (select count(*) from saved_launch) = 1, 'launch set when the schema loads';
end $$;

-- An older launch time and a changed reward: a re-run keeps the launch time
-- and puts the catalogue back.
update public.site_settings set value = to_jsonb('2026-01-01T00:00:00Z'::timestamptz)
where key = 'achievements_launch';
update public.achievements set reward = 999 where code = 'w_called_it';

\ir ../../supabase-achievements-1.sql
\ir ../../supabase-achievements-1.sql

do $$ begin
  assert public.achievements_launch() = '2026-01-01T00:00:00Z'::timestamptz,
    'launch kept by a re-run: ' || public.achievements_launch();
  assert (select count(*) from public.site_settings where key = 'achievements_launch') = 1, 'one launch row';
  assert (select reward from public.achievements where code = 'w_called_it') = 35, 'catalogue updated by a re-run';
  assert (select count(*) from public.achievements) = 70, 'no duplicates after a re-run';
end $$;

-- With the row gone, a run sets it to the time of that run.
delete from public.site_settings where key = 'achievements_launch';
\ir ../../supabase-achievements-1.sql
do $$ begin
  assert public.achievements_launch() between now() - interval '1 minute' and now(),
    'missing launch set to now: ' || public.achievements_launch();
end $$;

update public.site_settings set value = (select value from saved_launch) where key = 'achievements_launch';

-- ---------- Everything else rolls back ----------
begin;

-- Players 1..99 (profiles come from the on_auth_user_created trigger).
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ac-0000-0000-0000-00000000000a')::uuid, 'ach' || n || '@example.com'
from generate_series(1, 99) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ac-0000-0000-0000-00000000000a')::uuid $$;
create function pg_temp.as_user(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;
-- A player's codes for a week, sorted.
create function pg_temp.week(n int, w date) returns text[] language sql as
$$ select coalesce(array_agg(code order by code), '{}') from public.achievement_week_draws
   where user_id = pg_temp.u(n) and week_end = w $$;
-- True when the week has exactly one easy, one medium and one hard code.
create function pg_temp.balanced(n int, w date) returns boolean language sql as
$$ select count(*) = 3 and count(*) filter (where a.tier = 'easy') = 1
      and count(*) filter (where a.tier = 'medium') = 1 and count(*) filter (where a.tier = 'hard') = 1
   from public.achievement_week_draws d join public.achievements a on a.code = d.code
   where d.user_id = pg_temp.u(n) and d.week_end = w $$;
-- Puts a player in a new league of the given type (open stint unless
-- p_left), joined at p_joined (by default long before the test weeks).
create function pg_temp.join_league(n int, p_type text, p_left boolean default false,
                                    p_joined timestamptz default '2026-11-01T12:00:00Z') returns void
language plpgsql as $$
declare v_id bigint;
begin
  insert into public.leagues (name, type, owner_id, invite_code)
  values ('L' || n || p_type, p_type, pg_temp.u(n), upper(substr(md5(n || p_type || p_left || p_joined), 1, 6)))
  returning id into v_id;
  insert into public.league_members (league_id, user_id, joined_at, left_at, join_value)
  values (v_id, pg_temp.u(n), p_joined,
          case when p_left then p_joined + interval '1 day' end, 1000);
end $$;
-- Puts a player in the shared league p_key (made on first use, of type
-- p_type), joined at p_joined.
create temp table shared_league (k text primary key, id bigint);
create function pg_temp.join_shared(n int, p_key text, p_type text,
                                    p_joined timestamptz default '2026-11-01T12:00:00Z') returns void
language plpgsql as $$
declare v_id bigint;
begin
  select id into v_id from shared_league where k = p_key;
  if v_id is null then
    insert into public.leagues (name, type, owner_id, invite_code)
    values (p_key, p_type, pg_temp.u(n), upper(substr(md5('shared' || p_key), 1, 6)))
    returning id into v_id;
    insert into shared_league values (p_key, v_id);
  end if;
  insert into public.league_members (league_id, user_id, joined_at, join_value)
  values (v_id, pg_temp.u(n), p_joined, 1000);
end $$;
-- How many times a player drew p_code.
create function pg_temp.drew(n int, p_code text) returns bigint language sql as
$$ select count(*) from public.achievement_week_draws where user_id = pg_temp.u(n) and code = p_code $$;
create function pg_temp.no_season() returns void language sql as
$$ delete from public.site_settings where key = 'season' $$;
create function pg_temp.with_season() returns void language sql as
$$ insert into public.site_settings (key, value) values ('season', '{"start":"2026-12-25T00:00:00Z"}'::jsonb)
   on conflict (key) do update set value = excluded.value $$;

-- ---------- The catalogue matches the spec ----------

do $$
declare v_bad text;
begin
  assert (select count(*) from public.achievements where kind = 'weekly' and tier = 'easy') = 6, 'easy 6';
  assert (select count(*) from public.achievements where kind = 'weekly' and tier = 'medium') = 6, 'medium 6';
  assert (select count(*) from public.achievements where kind = 'weekly' and tier = 'hard') = 6, 'hard 6';
  assert (select count(*) from public.achievements where kind = 'monthly') = 8, 'monthly 8';
  assert (select count(*) from public.achievements where kind = 'season') = 6, 'season 6';
  assert (select count(*) from public.achievements where kind = 'start') = 7, 'getting started 7';
  -- The spec's milestone table: login streak 4 levels, the other 8 ladders 3.
  assert (select count(*) from public.achievements where kind = 'milestone') = 28, 'milestone levels 28';
  assert (select count(distinct ladder) from public.achievements where kind = 'milestone') = 9, 'ladders 9';
  assert (select count(*) from public.achievements where kind = 'trophy') = 3, 'trophies 3';

  -- Weekly rewards by tier, monthly 50, trophies 0, start badges 10.
  assert not exists (select 1 from public.achievements where kind = 'weekly'
    and reward <> case tier when 'easy' then 10 when 'medium' then 20 else 35 end), 'weekly rewards';
  assert not exists (select 1 from public.achievements where kind = 'monthly' and reward <> 50), 'monthly 50';
  assert not exists (select 1 from public.achievements where kind = 'trophy' and reward <> 0), 'trophies 0';
  assert not exists (select 1 from public.achievements where kind = 'start' and reward <> 10), 'start 10';
  assert not exists (select 1 from public.achievements where kind <> 'weekly' and tier is not null), 'tier only weekly';
  assert not exists (select 1 from public.achievements where (kind = 'milestone') <> (ladder is not null)), 'ladder only milestones';

  -- Spot checks.
  assert (select reward from public.achievements where code = 'w_called_it') = 35, 'w_called_it 35';
  assert (select reward from public.achievements where code = 's_double_up') = 250, 's_double_up 250';
  assert (select reward from public.achievements where code = 'ms_net_worth_1m') = 250, 'ms_net_worth_1m 250';
  assert (select target from public.achievements where code = 'ms_net_worth_1m') = 1000000, 'ms_net_worth_1m target';
  assert (select target from public.achievements where code = 'ms_login_streak_365') = 365, 'login 365';
  assert (select reward from public.achievements where code = 'ms_potw_20') = 150, 'potw 20 pays 150';
  assert (select target from public.achievements where code = 's_all_leagues') = 9, 'all 9 leagues';

  -- Every ladder's levels and coins, as in the spec's table.
  select string_agg(l, ', ') into v_bad from (
    select ladder || ':' || string_agg(target || '/' || reward, ' ' order by target) l
    from public.achievements where kind = 'milestone' group by ladder
  ) x where l not in (
    'login_streak:7/20 30/50 100/100 365/200',
    'net_worth:10000/50 100000/100 1000000/250',
    'trades:10/20 100/50 1000/100',
    'kick_wins:10/20 50/50 250/100',
    'kick_streak:7/20 30/50 100/100',
    'targets:1/20 10/50 50/100',
    'called_it:1/20 10/50 50/100',
    'h2h_wins:1/20 10/50 50/100',
    'potw:1/30 5/75 20/150');
  assert v_bad is null, 'milestone ladders: ' || v_bad;

  -- Season challenges' coins.
  select string_agg(code || '=' || reward, ', ' order by code) into v_bad from public.achievements where kind = 'season';
  assert v_bad = 's_all_leagues=100, s_double_up=250, s_h2h_10=150, s_kick_streak_30=150, s_potw_3=150, s_targets_10=150',
    'season rewards: ' || v_bad;

  -- needs_season: the week-score items and the monthly H2H and Player of the week.
  select string_agg(code, ' ' order by code) into v_bad
  from public.achievements where needs_season and kind in ('weekly', 'monthly');
  assert v_bad = 'm_h2h_3 m_potw m_up_5 w_beat_avg w_h2h_win w_top3 w_up_3', 'needs_season: ' || v_bad;
  select string_agg(code, ' ' order by code) into v_bad from public.achievements where needs_h2h;
  assert v_bad = 'w_h2h_win', 'needs_h2h: ' || v_bad;
  select string_agg(code, ' ' order by code) into v_bad from public.achievements where needs_league;
  assert v_bad = 'w_top3', 'needs_league: ' || v_bad;
  assert (select count(distinct sort) from public.achievements) = (select count(*) from public.achievements), 'sort unique';
end $$;

-- ---------- UK week and month ----------

do $$ begin
  -- Winter (GMT).
  assert public.ach_week_end(pg_temp.uk('2026-12-06 23:30')) = '2026-12-06', 'Sunday 23:30 in its week';
  assert public.ach_week_end(pg_temp.uk('2026-12-07 00:10')) = '2026-12-13', 'Monday 00:10 next week';
  assert public.ach_week_end(pg_temp.uk('2026-12-02 12:00')) = '2026-12-06', 'Wednesday';
  -- Summer (BST): Sunday 23:30 UK is 22:30 UTC; Monday 00:10 UK is Sunday 23:10 UTC.
  assert public.ach_week_end(pg_temp.uk('2026-06-28 23:30')) = '2026-06-28', 'BST Sunday 23:30';
  assert public.ach_week_end('2026-06-28T23:10:00Z') = '2026-07-05', 'BST Monday 00:10 UK';
  assert public.ach_month('2026-11-30T23:30:00Z') = '2026-11', 'GMT month end';
  assert public.ach_month('2026-05-31T23:30:00Z') = '2026-06', 'BST: already June in the UK';
  assert public.ach_month(pg_temp.uk('2027-01-01 00:00')) = '2027-01', 'new year';
end $$;

-- ---------- Weekly draws before a season ----------

select pg_temp.no_season();
select setseed(0.31);
do $$ begin
  for n in 1..50 loop
    perform public.ach_draw_week(pg_temp.u(n), '2026-12-06');
    assert pg_temp.balanced(n, '2026-12-06'), 'one per tier for ' || n || ': ' || pg_temp.week(n, '2026-12-06')::text;
  end loop;
  assert not exists (select 1 from public.achievement_week_draws d join public.achievements a on a.code = d.code
                     where a.needs_season), 'no needs_season codes without a season';
  assert not exists (select 1 from public.achievement_week_draws d join public.achievements a on a.code = d.code
                     where a.needs_h2h), 'no needs_h2h codes without an H2H stint';
  assert (select count(distinct code) from public.achievement_week_draws) > 6, 'draws vary between players';
end $$;

-- Drawing again changes nothing.
do $$ declare v_before text[]; begin
  for n in 1..5 loop
    v_before := pg_temp.week(n, '2026-12-06');
    perform public.ach_draw_week(pg_temp.u(n), '2026-12-06');
    perform public.ach_draw_week(pg_temp.u(n), '2026-12-06');
    assert pg_temp.week(n, '2026-12-06') = v_before, 'redraw changed ' || n;
  end loop;
end $$;

-- ---------- With a season and H2H stints ----------

-- The season starts Friday 25 Dec 2026, so its first matchweek ends
-- Sunday 3 Jan 2027 (the first Sunday at least 7 days on).
select pg_temp.with_season();
-- 51 in an H2H league of 3 (with 1 and 2); 52 left an H2H league; 53 in a
-- Classic league of 4 (with 3, 4 and 5); 54 in no league.
select pg_temp.join_shared(n, 'H3', 'h2h') from unnest(array[51, 1, 2]) n;
select pg_temp.join_league(52, 'h2h', true);     -- left: no open stint
select pg_temp.join_shared(n, 'C4', 'classic') from unnest(array[53, 3, 4, 5]) n;
                                                 -- 54: no league at all

do $$
declare
  v_week date;
  v_h2h int := 0;
  v_season int := 0;
begin
  for i in 0..49 loop
    v_week := '2027-01-03'::date + 7 * i;
    perform public.ach_draw_week(pg_temp.u(51), v_week);
    perform public.ach_draw_week(pg_temp.u(52), v_week);
    perform public.ach_draw_week(pg_temp.u(53), v_week);
    perform public.ach_draw_week(pg_temp.u(54), v_week);
    assert pg_temp.balanced(51, v_week) and pg_temp.balanced(52, v_week) and pg_temp.balanced(53, v_week)
       and pg_temp.balanced(54, v_week),
      'one per tier in week ' || v_week;
    -- Every tier has six codes here, so last week's never need to repeat.
    if i > 0 then
      for n in 51..54 loop
        assert not (pg_temp.week(n, v_week) && pg_temp.week(n, v_week - 7)),
          'repeat for ' || n || ' in ' || v_week || ': ' || pg_temp.week(n, v_week)::text || ' after ' || pg_temp.week(n, v_week - 7)::text;
      end loop;
    end if;
  end loop;
  select count(*) into v_h2h from public.achievement_week_draws where user_id = pg_temp.u(51) and code = 'w_h2h_win';
  assert v_h2h > 0, 'H2H member can draw w_h2h_win';
  assert not exists (select 1 from public.achievement_week_draws
                     where user_id in (pg_temp.u(52), pg_temp.u(53), pg_temp.u(54)) and code = 'w_h2h_win'),
    'no w_h2h_win without an open H2H stint';
  assert exists (select 1 from public.achievement_week_draws where user_id = pg_temp.u(53) and code = 'w_top3'),
    'member of a 4-player Classic league can draw w_top3';
  assert not exists (select 1 from public.achievement_week_draws
                     where user_id in (pg_temp.u(52), pg_temp.u(54)) and code = 'w_top3'),
    'no w_top3 without an open league stint';
  select count(*) into v_season from public.achievement_week_draws d join public.achievements a on a.code = d.code
  where a.needs_season and d.user_id = pg_temp.u(53);
  assert v_season > 0, 'needs_season codes drawn once a season exists';
end $$;

-- Joining an H2H league midweek (Wednesday 30 Dec) keeps the week's draw.
do $$ declare v_before text[]; begin
  perform public.ach_draw_week(pg_temp.u(60), '2027-01-03');
  v_before := pg_temp.week(60, '2027-01-03');
  perform pg_temp.join_league(60, 'h2h', false, pg_temp.uk('2026-12-30 12:00'));
  perform public.ach_draw_week(pg_temp.u(60), '2027-01-03');
  assert pg_temp.week(60, '2027-01-03') = v_before, 'midweek join kept the draw';
end $$;

-- Players who join midweek (Wednesday of the week ending 17 Jan, UK) can't
-- draw the league or H2H codes that week (they aren't scored or paired in
-- it), but can in the weeks after.
do $$ begin
  for n in 71..99 loop
    perform pg_temp.join_shared(n, case when n % 2 = 0 then 'Hjoin' else 'Cjoin' end,
                                case when n % 2 = 0 then 'h2h' else 'classic' end,
                                pg_temp.uk('2027-01-13 12:00'));
    perform public.ach_draw_week(pg_temp.u(n), '2027-01-17');
    for k in 0..5 loop
      perform public.ach_draw_week(pg_temp.u(n), '2027-01-24'::date + 7 * k);
    end loop;
  end loop;
  assert not exists (select 1 from public.achievement_week_draws
                     where week_end = '2027-01-17' and code in ('w_top3', 'w_h2h_win')
                       and user_id in (select pg_temp.u(n) from generate_series(71, 99) n)),
    'no league or H2H code in the week of joining';
  assert exists (select 1 from public.achievement_week_draws
                 where week_end >= '2027-01-24' and code = 'w_top3'
                   and user_id in (select pg_temp.u(n) from generate_series(71, 99) n)),
    'w_top3 possible after the week of joining';
  assert exists (select 1 from public.achievement_week_draws
                 where week_end >= '2027-01-24' and code = 'w_h2h_win'
                   and user_id in (select pg_temp.u(n) from generate_series(72, 98, 2) n)),
    'w_h2h_win possible after the week of joining H2H';
  assert not exists (select 1 from public.achievement_week_draws
                     where week_end >= '2027-01-24' and code = 'w_h2h_win'
                       and user_id in (select pg_temp.u(n) from generate_series(71, 99, 2) n)),
    'Classic joiners never draw w_h2h_win';
end $$;

-- A week must end on a Sunday.
do $$ begin
  assert pg_temp.err($q$ select public.ach_draw_week(pg_temp.u(1), '2027-01-04') $q$) like '%needs a Sunday%',
    'non-Sunday refused';
  assert not exists (select 1 from public.achievement_week_draws where week_end = '2027-01-04'), 'nothing drawn';
end $$;

-- Small leagues: w_h2h_win needs an H2H league of 3 or more (past-self
-- wins count only there), w_top3 a league of 4 or more (a top 3 counts
-- only there). 6 and 7: an H2H league of 2. 8, 9, 10: a Classic league of 3.
select pg_temp.join_shared(n, 'H2', 'h2h') from unnest(array[6, 7]) n;
select pg_temp.join_shared(n, 'C3', 'classic') from unnest(array[8, 9, 10]) n;
do $$ begin
  for i in 0..39 loop
    for n in 6..10 loop
      perform public.ach_draw_week(pg_temp.u(n), '2027-01-03'::date + 7 * i);
    end loop;
    perform public.ach_draw_week(pg_temp.u(1), '2027-01-03'::date + 7 * i);
  end loop;
  assert pg_temp.drew(6, 'w_h2h_win') + pg_temp.drew(7, 'w_h2h_win') = 0, 'no w_h2h_win in an H2H league of 2';
  assert pg_temp.drew(1, 'w_h2h_win') > 0, 'w_h2h_win in an H2H league of 3';
  assert pg_temp.drew(8, 'w_top3') + pg_temp.drew(9, 'w_top3') + pg_temp.drew(10, 'w_top3') = 0,
    'no w_top3 in a league of 3';
  assert pg_temp.drew(6, 'w_top3') + pg_temp.drew(7, 'w_top3') + pg_temp.drew(1, 'w_top3') = 0,
    'no w_top3 in an H2H league of 2 or 3';
  assert pg_temp.drew(3, 'w_top3') = 0 and pg_temp.drew(53, 'w_top3') > 0, 'w_top3 in a league of 4';
end $$;
-- A member who joined the 4th seat midweek doesn't count until the next
-- week: 11, 12, 13 and (on Wednesday 10 Feb 2027) 14.
select pg_temp.join_shared(n, 'C4late', 'classic') from unnest(array[11, 12, 13]) n;
select pg_temp.join_shared(14, 'C4late', 'classic', pg_temp.uk('2027-02-10 12:00'));
do $$ begin
  for i in 0..39 loop
    perform public.ach_draw_week(pg_temp.u(11), '2027-01-03'::date + 7 * i);
  end loop;
  assert not exists (select 1 from public.achievement_week_draws
                     where user_id = pg_temp.u(11) and code = 'w_top3' and week_end <= '2027-02-14'),
    'no w_top3 while the 4th member joined midweek';
  assert pg_temp.drew(11, 'w_top3') > 0, 'w_top3 once the 4th member counts';
end $$;

-- Week-score codes wait for the season's first matchweek (Sunday 3 Jan
-- 2027): the reset week to 27 Dec never offers them, even to league
-- members; the week to 3 Jan does.
do $$
declare v_any boolean := false;
begin
  assert public.ach_first_matchweek() = '2027-01-03', 'first matchweek ' || public.ach_first_matchweek();
  for n in 15..40 loop
    perform pg_temp.join_shared(n, 'Hbig', 'h2h');
  end loop;
  for n in 15..40 loop
    perform public.ach_draw_week(pg_temp.u(n), '2026-12-27');
    perform public.ach_draw_week(pg_temp.u(n), '2027-01-03');
    assert pg_temp.balanced(n, '2026-12-27'), 'balanced in the reset week';
  end loop;
  assert not exists (select 1 from public.achievement_week_draws d join public.achievements a on a.code = d.code
                     where d.week_end = '2026-12-27' and a.needs_season),
    'no week-score codes in the reset week';
  assert exists (select 1 from public.achievement_week_draws d join public.achievements a on a.code = d.code
                 where d.week_end = '2027-01-03' and a.needs_season and d.user_id in
                   (select pg_temp.u(n) from generate_series(15, 40) n)),
    'week-score codes in the first matchweek';
end $$;
-- A season start recorded ahead of time (Thursday 1 Jul 2027: first
-- matchweek to Sunday 11 Jul): no week-score codes before then.
update public.site_settings set value = '{"start":"2027-07-01T00:00:00Z"}'::jsonb where key = 'season';
do $$ begin
  assert public.ach_first_matchweek() = '2027-07-11', 'first matchweek ' || public.ach_first_matchweek();
  for n in 15..40 loop
    perform public.ach_draw_week(pg_temp.u(n), '2027-07-04');
    perform public.ach_draw_week(pg_temp.u(n), '2027-07-11');
  end loop;
  assert not exists (select 1 from public.achievement_week_draws d join public.achievements a on a.code = d.code
                     where d.week_end = '2027-07-04' and a.needs_season
                       and d.user_id in (select pg_temp.u(n) from generate_series(15, 40) n)),
    'no week-score codes before a recorded start''s first matchweek';
  assert exists (select 1 from public.achievement_week_draws d join public.achievements a on a.code = d.code
                 where d.week_end = '2027-07-11' and a.needs_season
                   and d.user_id in (select pg_temp.u(n) from generate_series(15, 40) n)),
    'week-score codes from its first matchweek';
end $$;
select pg_temp.with_season();

-- Hidden and admin accounts never draw w_visit_4 (their visits aren't
-- logged); 43 (an ordinary player) can.
update public.profiles set hidden_from_leaderboard = true where id = pg_temp.u(41);
update auth.users set email = 'pitchmarketadmin@gmail.com' where id = pg_temp.u(42);
do $$ begin
  for i in 0..39 loop
    for n in 41..43 loop
      perform public.ach_draw_week(pg_temp.u(n), '2027-01-03'::date + 7 * i);
      assert pg_temp.balanced(n, '2027-01-03'::date + 7 * i), 'balanced for ' || n;
    end loop;
  end loop;
  assert pg_temp.drew(41, 'w_visit_4') = 0, 'hidden account: no w_visit_4';
  assert pg_temp.drew(42, 'w_visit_4') = 0, 'admin: no w_visit_4';
  assert pg_temp.drew(43, 'w_visit_4') > 0, 'ordinary player draws w_visit_4';
end $$;

-- Forced repeat: with a single hard code left, it repeats, and the other
-- tiers still don't.
update public.achievements set kind = 'season', tier = null
where kind = 'weekly' and tier = 'hard' and code <> 'w_kick_7';
do $$ begin
  for n in 61..70 loop
    perform public.ach_draw_week(pg_temp.u(n), '2027-01-03');
    perform public.ach_draw_week(pg_temp.u(n), '2027-01-10');
    assert pg_temp.balanced(n, '2027-01-03') and pg_temp.balanced(n, '2027-01-10'), 'balanced with one hard code';
    assert pg_temp.week(n, '2027-01-10') && array['w_kick_7'], 'hard code forced';
    assert array_length(array(select unnest(pg_temp.week(n, '2027-01-10'))
                              intersect select unnest(pg_temp.week(n, '2027-01-03'))), 1) = 1,
      'only the forced code repeats for ' || n;
  end loop;
end $$;

-- ---------- Monthly draws ----------

select pg_temp.no_season();
do $$ declare v_first text[]; begin
  perform public.ach_draw_month('2026-12');
  select array_agg(code order by code) into v_first from public.achievement_month_draws where month = '2026-12';
  assert array_length(v_first, 1) = 3, 'three monthly codes: ' || v_first::text;
  assert not exists (select 1 from public.achievement_month_draws d join public.achievements a on a.code = d.code
                     where a.kind <> 'monthly'), 'monthly codes only';
  perform public.ach_draw_month('2026-12');
  assert (select array_agg(code order by code) from public.achievement_month_draws where month = '2026-12') = v_first,
    'same for a second call';
  for i in 1..30 loop
    perform public.ach_draw_month(to_char('2030-01-01'::date + (i || ' months')::interval, 'YYYY-MM'));
  end loop;
  assert not exists (select 1 from public.achievement_month_draws d join public.achievements a on a.code = d.code
                     where a.needs_season), 'no needs_season monthly codes without a season';
  assert (select count(*) from public.achievement_month_draws) = 31 * 3, 'three every month';
  assert pg_temp.err($q$ select public.ach_draw_month('2026-13x') $q$) <> '(none)', 'bad month refused';
end $$;
select pg_temp.with_season();
do $$ begin
  for i in 1..30 loop
    perform public.ach_draw_month(to_char('2040-01-01'::date + (i || ' months')::interval, 'YYYY-MM'));
  end loop;
  assert exists (select 1 from public.achievement_month_draws d join public.achievements a on a.code = d.code
                 where a.needs_season and d.month >= '2040'), 'needs_season monthly codes drawn with a season';
end $$;

-- The season starts 25 Dec 2026; its first matchweek (to 3 Jan) is decided
-- on Monday 4 Jan. December can draw m_up_5 but never m_h2h_3 or m_potw
-- (no week is decided in it); January can draw all three. Each month is
-- redrawn 40 times.
do $$
declare v_dec text[] := '{}'; v_jan text[] := '{}';
begin
  for i in 1..40 loop
    delete from public.achievement_month_draws where month in ('2026-12', '2027-01');
    perform public.ach_draw_month('2026-12');
    perform public.ach_draw_month('2027-01');
    v_dec := v_dec || array(select code from public.achievement_month_draws where month = '2026-12');
    v_jan := v_jan || array(select code from public.achievement_month_draws where month = '2027-01');
  end loop;
  assert not (v_dec && array['m_h2h_3', 'm_potw']), 'no H2H or Player of the week month before a matchweek';
  assert v_dec && array['m_up_5'], 'm_up_5 in the season''s first month';
  assert v_jan && array['m_h2h_3'] and v_jan && array['m_potw'], 'both once a week is decided';
  -- A start recorded ahead (1 Jul 2027): June has no season, so no
  -- needs_season code at all.
  update public.site_settings set value = '{"start":"2027-07-01T00:00:00Z"}'::jsonb where key = 'season';
  v_dec := '{}';
  for i in 1..40 loop
    delete from public.achievement_month_draws where month = '2027-06';
    perform public.ach_draw_month('2027-06');
    v_dec := v_dec || array(select code from public.achievement_month_draws where month = '2027-06');
  end loop;
  assert not (v_dec && array['m_up_5', 'm_h2h_3', 'm_potw']), 'no needs_season month before a recorded start';
  perform pg_temp.with_season();
end $$;

-- ach_draw_month_now draws the UK month holding the time given.
do $$ begin
  perform public.ach_draw_month_now(pg_temp.uk('2045-03-31 23:30'));
  assert (select count(*) from public.achievement_month_draws where month = '2045-03') = 3, 'March drawn';
  perform public.ach_draw_month_now('2045-05-31T23:30:00Z');
  assert (select count(*) from public.achievement_month_draws where month = '2045-06') = 3, 'BST: June drawn';
end $$;

-- ---------- Who can see and call what ----------

insert into public.achievements_earned (user_id, code, period_key, reward) values
  (pg_temp.u(1), 'b_first_trade', 'B', 10),
  (pg_temp.u(2), 'b_first_trade', 'B', 10);
do $$ begin
  assert pg_temp.err($q$ insert into public.achievements_earned (user_id, code, period_key, reward)
                         values (pg_temp.u(1), 'b_first_trade', 'B', 10) $q$) like '%duplicate key%', 'unique per period';
end $$;

set role authenticated;
do $$ begin
  perform pg_temp.as_user(1);
  assert (select count(*) from public.achievements_earned) = 1, 'own earned rows only';
  assert (select user_id from public.achievements_earned) = pg_temp.u(1), 'the own row';
  assert pg_temp.err($q$ insert into public.achievements_earned (user_id, code, period_key, reward)
                         values (pg_temp.u(1), 'b_join_league', 'B', 10) $q$) like 'permission denied%', 'no insert';
  assert pg_temp.err($q$ update public.achievements_earned set reward = 1000 $q$) like 'permission denied%', 'no update';
  assert pg_temp.err($q$ delete from public.achievements_earned $q$) like 'permission denied%', 'no delete';
  assert pg_temp.err($q$ select nextval('public.achievements_earned_id_seq') $q$) like 'permission denied%', 'no sequence';
  assert pg_temp.err($q$ select * from public.achievement_week_draws $q$) like 'permission denied%', 'week draws hidden';
  assert pg_temp.err($q$ select * from public.achievement_month_draws $q$) like 'permission denied%', 'month draws hidden';
  assert pg_temp.err($q$ update public.achievements set reward = 1000 $q$) like 'permission denied%', 'catalogue read-only';
  assert (select count(*) from public.achievements) > 0, 'catalogue readable';
  assert pg_temp.err($q$ select public.achievements_launch() $q$) like 'permission denied%', 'launch internal';
  assert pg_temp.err($q$ select public.ach_week_end(now()) $q$) like 'permission denied%', 'week_end internal';
  assert pg_temp.err($q$ select public.ach_month(now()) $q$) like 'permission denied%', 'month internal';
  assert pg_temp.err($q$ select public.ach_draw_week(pg_temp.u(1), '2027-06-06') $q$) like 'permission denied%', 'draw_week internal';
  assert pg_temp.err($q$ select public.ach_draw_month('2027-06') $q$) like 'permission denied%', 'draw_month internal';
  assert pg_temp.err($q$ select public.ach_first_matchweek() $q$) like 'permission denied%', 'first matchweek internal';
end $$;
reset role;

set role anon;
do $$ begin
  perform set_config('request.jwt.claims', '', false);
  assert pg_temp.err($q$ select * from public.achievements_earned $q$) like 'permission denied%', 'anon: no earned rows';
  assert pg_temp.err($q$ select * from public.achievement_week_draws $q$) like 'permission denied%', 'anon: week draws';
  assert pg_temp.err($q$ select * from public.achievement_month_draws $q$) like 'permission denied%', 'anon: month draws';
  assert pg_temp.err($q$ select public.achievements_launch() $q$) like 'permission denied%', 'anon: launch';
  assert pg_temp.err($q$ select public.ach_draw_week(pg_temp.u(1), '2027-06-06') $q$) like 'permission denied%', 'anon: draw_week';
  assert pg_temp.err($q$ select public.ach_draw_month('2027-06') $q$) like 'permission denied%', 'anon: draw_month';
end $$;
reset role;

rollback;
