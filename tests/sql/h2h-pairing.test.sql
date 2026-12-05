-- H2H leagues (supabase-leagues-2.sql): fixtures and pairings. Fair
-- fixtures (everyone plays everyone once per cycle), past-self matches for
-- odd numbers, who's paired, randomness, the job's timing and who can see
-- what. Runs in one transaction and rolls back, so it leaves nothing behind.
begin;

-- Players 1..99 (profiles come from the on_auth_user_created trigger).
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ee-0000-0000-0000-00000000000e')::uuid, 'h' || n || '@example.com'
from generate_series(1, 99) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ee-0000-0000-0000-00000000000e')::uuid $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
-- A London wall-clock time as a timestamptz.
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;

-- Season starts Saturday 2 Jan 2027, so the first matchweek is Mon 4 Jan to
-- Sun 10 Jan. Week i ends on Sunday wk(i).
insert into public.site_settings (key, value)
values ('season', '{"start":"2027-01-02T12:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;
create function pg_temp.wk(i int) returns date language sql immutable as
$$ select '2027-01-10'::date + 7 * (i - 1) $$;

-- Everyone has a snapshot every Sunday from 3 Jan for 30 weeks.
insert into public.portfolio_snapshots (user_id, day, value)
select pg_temp.u(n), '2027-01-03'::date + 7 * w, 1000
from generate_series(1, 99) n, generate_series(0, 29) w;

-- An H2H league whose members joined before the season.
create function pg_temp.league(p_name text, p_members int[], p_type text default 'h2h') returns bigint
language plpgsql as $$
declare v_id bigint;
begin
  insert into public.leagues (name, type, owner_id, invite_code)
  values (p_name, p_type, pg_temp.u(p_members[1]), upper(substr(md5(p_name), 1, 6)))
  returning id into v_id;
  insert into public.league_members (league_id, user_id, joined_at, join_value)
  select v_id, pg_temp.u(m), pg_temp.uk('2026-12-20 10:00'), 1000 from unnest(p_members) m;
  return v_id;
end $$;

-- Pairs a week as the job would on its Monday at 03:30 (UK).
create function pg_temp.pair(p_league bigint, p_week date) returns int language sql as
$$ select public.h2h_pair_week(p_league, p_week, ((p_week - 6) + time '03:30') at time zone 'Europe/London') $$;

-- Pairs a week, then marks its fixtures scored (as the weekly job would).
create function pg_temp.play(p_league bigint, p_week date) returns int language plpgsql as $$
declare v_n int;
begin
  v_n := pg_temp.pair(p_league, p_week);
  update public.h2h_fixtures set status = 'scored' where league_id = p_league and week_end = p_week;
  return v_n;
end $$;

-- Each of the given members appears exactly once in the week's fixtures,
-- and nobody else does.
create function pg_temp.covers(p_league bigint, p_week date, p_members int[]) returns boolean
language sql as $$
  with s as (
    select home_user as u from public.h2h_fixtures where league_id = p_league and week_end = p_week
    union all
    select away_user from public.h2h_fixtures where league_id = p_league and week_end = p_week and away_user is not null
  )
  select (select count(*) from s) = cardinality(p_members)
     and (select count(distinct u) from s) = cardinality(p_members)
     and not exists (select 1 from s where u <> all (select pg_temp.u(m) from unnest(p_members) m))
$$;

-- Real pairs (past self excluded) as text keys, with how often each was
-- played in the given weeks.
create function pg_temp.pair_counts(p_league bigint, p_from date, p_to date)
returns table(pair text, n bigint) language sql as $$
  select least(home_user::text, away_user::text) || '/' || greatest(home_user::text, away_user::text), count(*)
  from public.h2h_fixtures
  where league_id = p_league and week_end between p_from and p_to and away_user is not null
  group by 1
$$;

-- ---------- 6 members, 5 weeks: everyone plays everyone once ----------
-- Several random seeds, so a lucky order can't hide a fixture list that
-- gets stuck (e.g. two triangles left over in week 4).

do $$
declare v_l bigint; s int; i int;
begin
  for s in 1..12 loop
    perform setseed(s / 100.0);
    v_l := pg_temp.league('Six ' || s, array[1, 2, 3, 4, 5, 6]);
    for i in 1..5 loop
      assert pg_temp.play(v_l, pg_temp.wk(i)) = 3, 'six: three fixtures a week';
      assert pg_temp.covers(v_l, pg_temp.wk(i), array[1, 2, 3, 4, 5, 6]), 'six: everyone once a week';
    end loop;
    assert (select count(*) from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(5))) = 15,
      'six (seed ' || s || '): all 15 pairs played';
    assert (select max(n) from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(5))) = 1, 'six: no pair twice';
    assert not exists (select 1 from public.h2h_fixtures where league_id = v_l and (away_user is null or cycle <> 1)),
      'six: no past self, all cycle 1';
    assert (select count(distinct season_start) from public.h2h_fixtures where league_id = v_l) = 1
      and (select min(season_start) from public.h2h_fixtures where league_id = v_l) = '2027-01-02T12:00:00Z'::timestamptz,
      'fixtures record the season';
    -- Week 6 starts cycle 2.
    assert pg_temp.play(v_l, pg_temp.wk(6)) = 3, 'six: week 6 paired';
    assert (select bool_and(cycle = 2) from public.h2h_fixtures where league_id = v_l and week_end = pg_temp.wk(6)),
      'six: week 6 is cycle 2';
    assert pg_temp.covers(v_l, pg_temp.wk(6), array[1, 2, 3, 4, 5, 6]), 'six: everyone in week 6';
  end loop;
end $$;

-- ---------- 5 members, 5 weeks: past self spread fairly ----------

do $$
declare v_l bigint; s int; i int;
begin
  for s in 1..12 loop
    perform setseed(s / 100.0 + 0.5);
    v_l := pg_temp.league('Five ' || s, array[7, 8, 9, 10, 11]);
    for i in 1..6 loop
      assert pg_temp.play(v_l, pg_temp.wk(i)) = 3, 'five: two pairs and a past self';
      assert pg_temp.covers(v_l, pg_temp.wk(i), array[7, 8, 9, 10, 11]), 'five: everyone once a week';
      assert (select count(*) from public.h2h_fixtures
              where league_id = v_l and week_end = pg_temp.wk(i) and away_user is null) = 1, 'five: one past self';
    end loop;
    assert (select count(*) from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(5))) = 10, 'five: all 10 pairs';
    assert (select max(n) from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(5))) = 1, 'five: no pair twice';
    assert (select count(distinct home_user) from public.h2h_fixtures
            where league_id = v_l and week_end <= pg_temp.wk(5) and away_user is null) = 5,
      'five (seed ' || s || '): each member past self once';
    assert not exists (
      select 1 from public.h2h_fixtures a join public.h2h_fixtures b
        on b.league_id = a.league_id and b.home_user = a.home_user and b.week_end = a.week_end + 7
      where a.league_id = v_l and a.away_user is null and b.away_user is null),
      'five: nobody past self two weeks running (including into cycle 2)';
    assert (select bool_and(cycle = 2) from public.h2h_fixtures where league_id = v_l and week_end = pg_temp.wk(6)),
      'five: week 6 is cycle 2';
  end loop;
end $$;

-- ---------- 4 members, then a 5th joins mid-cycle ----------
-- After 3 weeks the four have all played each other. Eve (16) joins on
-- Wednesday of week 3, so she starts in week 4. Each week she gets someone
-- she hasn't played; with 5 players one repeat a week is unavoidable, and
-- there's never more than one. Once she's played all four, a new cycle.

do $$
declare v_l bigint; i int; v_opp uuid; v_seen uuid[] := '{}';
begin
  perform setseed(0.31);
  v_l := pg_temp.league('Newcomer', array[12, 13, 14, 15]);
  for i in 1..3 loop
    assert pg_temp.play(v_l, pg_temp.wk(i)) = 2, 'four: two fixtures';
  end loop;
  assert (select count(*) from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(3))) = 6, 'four: all 6 pairs';
  insert into public.league_members (league_id, user_id, joined_at, join_value)
  values (v_l, pg_temp.u(16), pg_temp.uk('2027-01-20 10:00'), 1000);
  for i in 4..7 loop
    assert pg_temp.play(v_l, pg_temp.wk(i)) = 3, 'five after join: three fixtures';
    assert pg_temp.covers(v_l, pg_temp.wk(i), array[12, 13, 14, 15, 16]), 'newcomer paired';
    select case when home_user = pg_temp.u(16) then away_user else home_user end into v_opp
    from public.h2h_fixtures
    where league_id = v_l and week_end = pg_temp.wk(i) and pg_temp.u(16) in (home_user, away_user);
    assert v_opp is not null, 'newcomer plays someone, not past self (week ' || i || ')';
    assert not v_opp = any (v_seen), 'newcomer meets someone new (week ' || i || ')';
    v_seen := v_seen || v_opp;
    assert (select count(*) from public.h2h_fixtures f
            where f.league_id = v_l and f.week_end = pg_temp.wk(i) and f.away_user is not null
              and exists (select 1 from public.h2h_fixtures g
                          where g.league_id = v_l and g.week_end < f.week_end and g.cycle = f.cycle
                            and least(g.home_user::text, g.away_user::text) = least(f.home_user::text, f.away_user::text)
                            and greatest(g.home_user::text, g.away_user::text) = greatest(f.home_user::text, f.away_user::text))) = 1,
      'exactly one (unavoidable) repeat in week ' || i;
    assert (select bool_and(cycle = 1) from public.h2h_fixtures where league_id = v_l and week_end = pg_temp.wk(i)),
      'still cycle 1 while unplayed pairs remain';
  end loop;
  -- Past self in the fallback weeks goes to four different players, never
  -- the same one two weeks running.
  assert (select count(distinct home_user) from public.h2h_fixtures
          where league_id = v_l and week_end between pg_temp.wk(4) and pg_temp.wk(7) and away_user is null) = 4,
    'past self to four different players in weeks 4-7';
  assert not exists (
    select 1 from public.h2h_fixtures a join public.h2h_fixtures b
      on b.league_id = a.league_id and b.home_user = a.home_user and b.week_end = a.week_end + 7
    where a.league_id = v_l and a.away_user is null and b.away_user is null),
    'newcomer league: nobody past self two weeks running';
  assert pg_temp.play(v_l, pg_temp.wk(8)) = 3, 'week 8 paired';
  assert (select bool_and(cycle = 2) from public.h2h_fixtures where league_id = v_l and week_end = pg_temp.wk(8)),
    'every pair played: week 8 starts cycle 2';
end $$;

-- ---------- Who's paired ----------
-- Week 2 (Mon 11 Jan to Sun 17 Jan). 17 has no snapshot for Sunday 10 Jan;
-- 18 left; 19 joined Monday 00:30 (starts next week); 20 joined Sunday
-- 23:30 (counts); 21 was kicked and rejoined before the week (counts once).

delete from public.portfolio_snapshots where user_id = pg_temp.u(17) and day = '2027-01-10';
do $$
declare v_l bigint;
begin
  v_l := pg_temp.league('Eligible', array[16, 17, 18]);
  update public.league_members set left_at = pg_temp.uk('2027-01-08 10:00')
  where league_id = v_l and user_id = pg_temp.u(18);
  insert into public.league_members (league_id, user_id, joined_at, left_at, join_value, kicked) values
    (v_l, pg_temp.u(19), pg_temp.uk('2027-01-11 00:30'), null, 1000, false),
    (v_l, pg_temp.u(20), pg_temp.uk('2027-01-10 23:30'), null, 1000, false),
    (v_l, pg_temp.u(21), pg_temp.uk('2026-12-20 10:00'), pg_temp.uk('2027-01-05 10:00'), 1000, true),
    (v_l, pg_temp.u(21), pg_temp.uk('2027-01-06 10:00'), null, 1000, false);
  assert pg_temp.pair(v_l, pg_temp.wk(2)) = 2, 'three eligible: a pair and a past self';
  assert pg_temp.covers(v_l, pg_temp.wk(2), array[16, 20, 21]),
    'no snapshot, left, or joined after Monday 00:00: not paired';
  -- The next week 19 counts too, and 17 is back (they have Sunday 17 Jan).
  assert pg_temp.pair(v_l, pg_temp.wk(3)) = 3, 'five eligible next week: two pairs and a past self';
  assert pg_temp.covers(v_l, pg_temp.wk(3), array[16, 17, 19, 20, 21]), 'week 3: the five';
end $$;

-- British Summer Time: the week to Sunday 11 Apr starts Monday 5 Apr
-- 00:00 BST = Sunday 4 Apr 23:00 UTC. 31 joined at 23:30 UTC (Monday 00:30
-- BST: next week); 32 joined at 22:30 UTC (Sunday 23:30 BST: this week).
do $$
declare v_l bigint;
begin
  v_l := pg_temp.league('Summer', array[30]);
  insert into public.league_members (league_id, user_id, joined_at, join_value) values
    (v_l, pg_temp.u(31), '2027-04-04 23:30+00', 1000),
    (v_l, pg_temp.u(32), '2027-04-04 22:30+00', 1000);
  -- Only while the week is on (UK time): not at Sunday 23:30 BST before it,
  -- nor at Monday 00:30 BST after it.
  assert public.h2h_pair_week(v_l, '2027-04-11', '2027-04-04 22:30+00') = 0, 'not before its Monday (BST)';
  assert public.h2h_pair_week(v_l, '2027-04-11', '2027-04-11 23:30+00') = 0, 'not once it has finished (BST)';
  assert public.h2h_pair_week(v_l, '2027-04-11', '2027-04-05 09:00+00') = 1, 'during the week: paired';
  assert pg_temp.covers(v_l, '2027-04-11', array[30, 32]), 'joined Monday 00:30 BST: not paired; Sunday 23:30 BST: paired';
  -- January (UK = UTC) as well, and the default time (now) is before 2027.
  assert public.h2h_pair_week(v_l, pg_temp.wk(1), pg_temp.uk('2027-01-03 23:59')) = 0, 'not before Monday 00:00';
  assert public.h2h_pair_week(v_l, pg_temp.wk(1), pg_temp.uk('2027-01-11 00:00')) = 0, 'not after Sunday 23:59:59';
  assert public.h2h_pair_week(v_l, pg_temp.wk(1)) = 0, 'a future week is never paired now';
  assert not exists (select 1 from public.h2h_fixtures where league_id = v_l and week_end = pg_temp.wk(1)), 'nothing made';
end $$;

-- A lone eligible member plays past self; nobody eligible: nothing.
do $$
declare v_l bigint;
begin
  v_l := pg_temp.league('Lone', array[22]);
  assert pg_temp.pair(v_l, pg_temp.wk(1)) = 1, 'lone member gets a fixture';
  assert (select away_user is null and home_user = pg_temp.u(22) and cycle = 1
          from public.h2h_fixtures where league_id = v_l and week_end = pg_temp.wk(1)), 'lone member plays past self';
  update public.league_members set left_at = pg_temp.uk('2027-01-12 10:00') where league_id = v_l;
  assert pg_temp.pair(v_l, pg_temp.wk(2)) = 0, 'nobody eligible: no fixtures';
  -- Only Sundays are matchweeks.
  assert pg_temp.err(format('select public.h2h_pair_week(%s, %L, %L)', v_l, '2027-01-13', pg_temp.uk('2027-01-13 10:00'))) <> '(none)',
    'a non-Sunday is refused';
  -- Classic leagues never get fixtures.
  v_l := pg_temp.league('Classic one', array[23, 24], 'classic');
  assert pg_temp.pair(v_l, pg_temp.wk(1)) = 0, 'classic league: none';
end $$;

-- ---------- Once per week (Review Focus 1 and 2) ----------
do $$
declare v_l bigint; v_before jsonb;
begin
  v_l := pg_temp.league('Twice', array[25, 26, 27, 28]);
  assert pg_temp.pair(v_l, pg_temp.wk(1)) = 2, 'first call pairs';
  select jsonb_agg(to_jsonb(f) order by f.id) into v_before from public.h2h_fixtures f where league_id = v_l;
  assert pg_temp.pair(v_l, pg_temp.wk(1)) = 0, 'second call creates nothing';
  -- 25 is kicked on Tuesday and rejoins on Wednesday: still no new fixture.
  update public.league_members set left_at = pg_temp.uk('2027-01-05 10:00'), kicked = true
  where league_id = v_l and user_id = pg_temp.u(25);
  insert into public.league_members (league_id, user_id, joined_at, join_value)
  values (v_l, pg_temp.u(25), pg_temp.uk('2027-01-06 10:00'), 1000);
  assert pg_temp.pair(v_l, pg_temp.wk(1)) = 0, 'rejoining midweek creates nothing';
  assert (select jsonb_agg(to_jsonb(f) order by f.id) from public.h2h_fixtures f where league_id = v_l) = v_before,
    'fixtures unchanged';
end $$;

-- ---------- Randomness ----------
-- Different seeds can give different week-1 pairings; the same seed gives
-- the same.
do $$
declare v_l bigint; s int; v_first text; v_this text; v_differs boolean := false;
begin
  for s in 1..6 loop
    perform setseed(s / 10.0);
    v_l := pg_temp.league('Seed ' || s, array[31, 32, 33, 34, 35, 36]);
    perform pg_temp.pair(v_l, pg_temp.wk(1));
    select string_agg(pair, ',' order by pair) into v_this from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(1));
    if s = 1 then v_first := v_this; elsif v_this <> v_first then v_differs := true; end if;
  end loop;
  assert v_differs, 'different seeds give different pairings';
  perform setseed(0.1);
  v_l := pg_temp.league('Seed again', array[31, 32, 33, 34, 35, 36]);
  perform pg_temp.pair(v_l, pg_temp.wk(1));
  select string_agg(pair, ',' order by pair) into v_this from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(1));
  assert v_this = v_first, 'same seed, same pairings';
end $$;

-- ---------- 20 members: a full cycle, quickly ----------
do $$
declare v_l bigint; i int; v_t timestamptz; v_m int[] := array(select generate_series(40, 59));
begin
  perform setseed(0.77);
  v_l := pg_temp.league('Twenty', v_m);
  for i in 1..19 loop
    v_t := clock_timestamp();
    assert pg_temp.play(v_l, pg_temp.wk(i)) = 10, 'twenty: ten fixtures';
    assert clock_timestamp() - v_t < interval '3 seconds', 'twenty: week ' || i || ' paired quickly';
    assert pg_temp.covers(v_l, pg_temp.wk(i), v_m), 'twenty: everyone once';
  end loop;
  assert (select count(*) from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(19))) = 190, 'twenty: all 190 pairs';
  assert (select max(n) from pg_temp.pair_counts(v_l, pg_temp.wk(1), pg_temp.wk(19))) = 1, 'twenty: no repeats';
  -- Mid-cycle churn: half leave, nine join (19 players), so a perfect
  -- fixture list is impossible; the fallback still finishes quickly.
  assert pg_temp.play(v_l, pg_temp.wk(20)) = 10, 'twenty: cycle 2 starts';
  assert pg_temp.play(v_l, pg_temp.wk(21)) = 10, 'twenty: cycle 2 continues';
  update public.league_members set left_at = pg_temp.uk('2027-05-30 10:00')
  where league_id = v_l and user_id in (select pg_temp.u(n) from generate_series(40, 49) n);
  insert into public.league_members (league_id, user_id, joined_at, join_value)
  select v_l, pg_temp.u(n), pg_temp.uk('2027-05-30 10:00'), 1000 from generate_series(60, 68) n;
  for i in 22..24 loop
    v_t := clock_timestamp();
    assert pg_temp.play(v_l, pg_temp.wk(i)) = 10, 'churned: nine pairs and a past self';
    assert clock_timestamp() - v_t < interval '3 seconds', 'churned: week ' || i || ' paired quickly';
    assert pg_temp.covers(v_l, pg_temp.wk(i), array(select generate_series(50, 68))), 'churned: everyone once';
  end loop;
end $$;

-- ---------- h2h_make_pairings: the weekly job ----------
-- Only this test's leagues from here on.
delete from public.leagues;
do $$
declare v_h bigint; v_c bigint;
begin
  v_h := pg_temp.league('Job H2H', array[70, 71, 72, 73]);
  v_c := pg_temp.league('Job Classic', array[70, 71, 72, 73], 'classic');
  -- Before the season starts, and before its first matchweek.
  assert public.h2h_make_pairings(pg_temp.uk('2027-01-02 10:00')) = 0, 'before the season: nothing';
  assert public.h2h_make_pairings(pg_temp.uk('2027-01-03 20:00')) = 0, 'Sunday before the first matchweek: nothing';
  assert not exists (select 1 from public.h2h_fixtures), 'no fixtures yet';
  -- Monday 4 Jan: the week to Sunday 10 Jan.
  assert public.h2h_make_pairings(pg_temp.uk('2027-01-04 03:30')) = 2, 'Monday: first week paired';
  assert (select count(*) from public.h2h_fixtures where league_id = v_h and week_end = '2027-01-10') = 2,
    'pairings for the current week';
  assert public.h2h_make_pairings(pg_temp.uk('2027-01-04 04:00')) = 0, 'run again: nothing more';
  assert public.h2h_make_pairings(pg_temp.uk('2027-01-10 23:30')) = 0, 'Sunday night: still this week, nothing more';
  -- Monday 11 Jan's run was missed: Tuesday's makes the current week's.
  assert public.h2h_make_pairings(pg_temp.uk('2027-01-12 09:00')) = 2, 'Tuesday: current week paired';
  assert (select count(*) from public.h2h_fixtures where league_id = v_h and week_end = '2027-01-17') = 2,
    'Tuesday made the week to 17 Jan';
  -- Missed a whole week: Monday 25 Jan pairs the week to 31 Jan, never the
  -- finished week to 24 Jan.
  assert public.h2h_make_pairings(pg_temp.uk('2027-01-25 00:30')) = 2, 'late: current week only';
  assert not exists (select 1 from public.h2h_fixtures where week_end = '2027-01-24'), 'finished week not paired';
  assert exists (select 1 from public.h2h_fixtures where week_end = '2027-01-31'), 'current week paired';
  assert not exists (select 1 from public.h2h_fixtures where league_id = v_c), 'Classic leagues get none';
  -- In BST, Sunday 4 Apr 23:30 UTC is already Monday 5 Apr: the week to
  -- 11 Apr, not the finished week to 4 Apr.
  assert public.h2h_make_pairings('2027-04-04 23:30+00') = 2, 'Monday 00:30 BST pairs the new week';
  assert exists (select 1 from public.h2h_fixtures where week_end = '2027-04-11'), 'week to 11 Apr paired';
  assert not exists (select 1 from public.h2h_fixtures where week_end = '2027-04-04'), 'finished week to 4 Apr not paired';
  -- No season: nothing.
  delete from public.site_settings where key = 'season';
  assert public.h2h_make_pairings(pg_temp.uk('2027-02-01 03:30')) = 0, 'no season: nothing';
end $$;

-- ---------- Who can see what ----------
do $$ begin
  assert not has_table_privilege('anon', 'public.h2h_fixtures', 'select'), 'anon cannot read fixtures';
  assert not has_table_privilege('authenticated', 'public.h2h_fixtures', 'select'), 'players cannot read fixtures';
  assert not has_table_privilege('authenticated', 'public.h2h_fixtures', 'insert'), 'players cannot write fixtures';
  assert not has_function_privilege('anon', 'public.h2h_pair_week(bigint,date,timestamptz)', 'execute'), 'anon cannot pair';
  assert not has_function_privilege('authenticated', 'public.h2h_pair_week(bigint,date,timestamptz)', 'execute'), 'players cannot pair';
  assert not has_function_privilege('anon', 'public.h2h_make_pairings(timestamptz)', 'execute'), 'anon cannot run the job';
  assert not has_function_privilege('authenticated', 'public.h2h_make_pairings(timestamptz)', 'execute'), 'players cannot run the job';
  assert not has_function_privilege('authenticated', 'public.h2h_decompose(integer,boolean[])', 'execute'), 'helper is internal';
  assert not has_function_privilege('authenticated', 'public.h2h_min_matching(integer,bigint[])', 'execute'), 'helper is internal';
  assert not has_sequence_privilege('anon', 'public.h2h_fixtures_id_seq', 'usage'), 'anon: no sequence';
  assert not has_sequence_privilege('authenticated', 'public.h2h_fixtures_id_seq', 'usage'), 'players: no sequence';
  assert not has_sequence_privilege('authenticated', 'public.h2h_fixtures_id_seq', 'update'), 'players: no sequence update';
  assert (select relrowsecurity from pg_class where oid = 'public.h2h_fixtures'::regclass), 'RLS on';
end $$;
set role authenticated;
do $$
declare n int;
begin
  begin
    select count(*) into n from public.h2h_fixtures;
    assert false, 'players read fixtures directly';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Table rules.
do $$ begin
  assert pg_temp.err(format(
    'insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user) values (%s, now(), %L, 1, %L, %L)',
    (select id from public.leagues limit 1), '2027-03-07', pg_temp.u(70), pg_temp.u(70))) like '%check%',
    'cannot play yourself';
  assert pg_temp.err(format(
    'insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, status) values (%s, now(), %L, 1, %L, %L)',
    (select id from public.leagues limit 1), '2027-03-07', pg_temp.u(70), 'odd')) like '%check%',
    'status is checked';
end $$;

rollback;
