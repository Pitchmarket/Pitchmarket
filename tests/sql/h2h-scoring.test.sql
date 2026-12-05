-- H2H leagues (supabase-leagues-2.sql): scoring weeks (3/1/0, past self,
-- void weeks, members gone midweek), the H2H table, the matchups members
-- can see, creating H2H leagues, and a new season. Runs in one transaction
-- and rolls back, so it leaves nothing behind.
begin;

-- Players 1..13: 1 Alice, 2 Bob, 3 Cat (league H); 4 Dan, 5 Eve, 6 Fay
-- (league T); 7 Gus (Pro, creates leagues); 8 Xan (in no H2H league);
-- 9 Ivy, 10 Jo, 11 Kit (league M), 12 Lou (league N, with Ivy), 13 Mo.
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ff-0000-0000-0000-00000000000f')::uuid, 'k' || n || '@example.com'
from generate_series(1, 13) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ff-0000-0000-0000-00000000000f')::uuid $$;
update public.profiles p set display_name = v.name
from (values (1, 'Alice'), (2, 'Bob'), (3, 'Cat'), (4, 'Dan'), (5, 'Eve'), (6, 'Fay'), (7, 'Gus'),
            (8, 'Xan'), (9, 'Ivy'), (10, 'Jo'), (11, 'Kit'), (12, 'Lou'), (13, 'Mo')) v(n, name)
where p.id = pg_temp.u(v.n);
insert into public.grants (user_id, tier) values (pg_temp.u(7), 'pro');
create function pg_temp.as_player(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'k' || n || '@example.com')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
-- A London wall-clock time as a timestamptz.
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;

create temp table l (k text primary key, id bigint);
grant all on l to authenticated;
create function pg_temp.league(p_key text, p_members int[]) returns bigint language plpgsql as $$
declare v_id bigint;
begin
  insert into public.leagues (name, type, owner_id, invite_code)
  values (p_key, 'h2h', pg_temp.u(p_members[1]), upper(substr(md5(p_key), 1, 6)))
  returning id into v_id;
  insert into public.league_members (league_id, user_id, joined_at, join_value)
  select v_id, pg_temp.u(m), pg_temp.uk('2026-08-20 10:00'), 1000 from unnest(p_members) m;
  insert into l values (p_key, v_id);
  return v_id;
end $$;
-- A fixture in the current season (away null: past self).
create function pg_temp.fx(p_key text, p_week date, p_home int, p_away int, p_cycle int default 1,
                           p_status text default 'pending') returns void language sql as $$
  insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status)
  values ((select id from l where k = p_key), public.season_start(), p_week, p_cycle, pg_temp.u(p_home),
          case when p_away is null then null else pg_temp.u(p_away) end, p_status)
$$;
-- A fixture by league, week and home player.
create function pg_temp.f(p_key text, p_week date, p_home int) returns public.h2h_fixtures language sql as $$
  select * from public.h2h_fixtures
  where league_id = (select id from l where k = p_key) and week_end = p_week and home_user = pg_temp.u(p_home)
$$;

-- ---------- Season and snapshots ----------
-- Season starts Saturday 5 Sep 2026, so the first matchweek is Mon 7 Sep to
-- Sun 13 Sep. No snapshots for Sunday 4 Oct (the job didn't run), so the
-- weeks to 4 Oct and to 11 Oct are void.
insert into public.site_settings (key, value)
values ('season', '{"start":"2026-09-05T12:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;

-- Week scores: Alice +10, +5, +7, (void), (void), 0; Bob +5, +2, +1, ..., 0;
-- Cat +3, +2, +50, ..., 0; Dan and Eve +4 in week 1; Fay 0 in week 1.
insert into public.portfolio_snapshots (user_id, day, value) values
  (pg_temp.u(1), '2026-09-06', 1000), (pg_temp.u(1), '2026-09-13', 1100), (pg_temp.u(1), '2026-09-20', 1155),
  (pg_temp.u(1), '2026-09-27', 1235.85), (pg_temp.u(1), '2026-10-11', 1000), (pg_temp.u(1), '2026-10-18', 1000),
  (pg_temp.u(2), '2026-09-06', 1000), (pg_temp.u(2), '2026-09-13', 1050), (pg_temp.u(2), '2026-09-20', 1071),
  (pg_temp.u(2), '2026-09-27', 1081.71), (pg_temp.u(2), '2026-10-11', 1000), (pg_temp.u(2), '2026-10-18', 1000),
  (pg_temp.u(3), '2026-09-06', 1000), (pg_temp.u(3), '2026-09-13', 1030), (pg_temp.u(3), '2026-09-20', 1050.6),
  (pg_temp.u(3), '2026-09-27', 1575.9), (pg_temp.u(3), '2026-10-11', 1000), (pg_temp.u(3), '2026-10-18', 1000),
  (pg_temp.u(4), '2026-09-06', 1000), (pg_temp.u(4), '2026-09-13', 1040),
  (pg_temp.u(5), '2026-09-06', 2000), (pg_temp.u(5), '2026-09-13', 2080),
  (pg_temp.u(6), '2026-09-06', 1000), (pg_temp.u(6), '2026-09-13', 1000);

-- League H: Alice, Bob, Cat. Its first four weeks' fixtures are set here
-- (so the results are known); later weeks are paired by the job.
--   13 Sep: Alice v Bob, Cat past self        (cycle 1)
--   20 Sep: Bob v Cat, Alice past self        (cycle 1)
--   27 Sep: Cat v Alice, Bob past self        (cycle 1; Cat kicked Wed, back Thu)
--    4 Oct: Bob v Cat, Alice past self        (cycle 2; void week)
-- League T: Dan v Eve in week 1; Fay joined on Wednesday of week 1.
select pg_temp.league('H', array[1, 2, 3]);
select pg_temp.league('T', array[4, 5]);
insert into public.league_members (league_id, user_id, joined_at, join_value)
values ((select id from l where k = 'T'), pg_temp.u(6), pg_temp.uk('2026-09-09 10:00'), 1000);
select pg_temp.fx('H', '2026-09-13', 1, 2), pg_temp.fx('H', '2026-09-13', 3, null),
       pg_temp.fx('H', '2026-09-20', 2, 3), pg_temp.fx('H', '2026-09-20', 1, null),
       pg_temp.fx('H', '2026-09-27', 3, 1), pg_temp.fx('H', '2026-09-27', 2, null),
       pg_temp.fx('H', '2026-10-04', 2, 3, 2), pg_temp.fx('H', '2026-10-04', 1, null, 2),
       pg_temp.fx('T', '2026-09-13', 4, 5);

-- ---------- Week 1: wins, a loss, past self against no previous week ----------

do $$ declare r public.h2h_fixtures; v_before text; begin
  assert public.close_matchweeks(pg_temp.uk('2026-09-14 03:23')) = 1, 'Monday 14 Sep closes week 1';
  r := pg_temp.f('H', '2026-09-13', 1);
  assert r.status = 'scored' and r.home_pct = 10.00 and r.away_pct = 5.00
     and r.home_points = 3 and r.away_points = 0, 'Alice beats Bob: ' || r::text;
  -- Cat had no score the week before (it wasn't a matchweek), so she plays 0%.
  r := pg_temp.f('H', '2026-09-13', 3);
  assert r.status = 'scored' and r.home_pct = 3.00 and r.away_pct is null
     and r.home_points = 3 and r.away_points is null, 'Cat beats 0%: ' || r::text;
  r := pg_temp.f('T', '2026-09-13', 4);
  assert r.home_pct = 4.00 and r.away_pct = 4.00 and r.home_points = 1 and r.away_points = 1,
    'Dan and Eve draw: ' || r::text;

  -- Running again changes nothing.
  select string_agg(f::text, ';' order by f.id) into v_before from public.h2h_fixtures f;
  assert public.close_matchweeks(pg_temp.uk('2026-09-14 03:23')) = 0, 'second run closes nothing';
  assert public.close_matchweeks(pg_temp.uk('2026-09-14 09:00')) = 0, 'later run closes nothing';
  assert (select string_agg(f::text, ';' order by f.id) from public.h2h_fixtures f) = v_before,
    'second run scores nothing twice and pairs nothing again';
  -- The run also paired week 2 for league T (league H already had it).
  assert (select count(*) from public.h2h_fixtures
          where league_id = (select id from l where k = 'T') and week_end = '2026-09-20' and status = 'pending') = 2,
    'T paired for week 2 (Dan, Eve, Fay)';
  assert (select count(*) from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-09-20') = 2,
    'H week 2 untouched';
end $$;

-- League T's table: Dan and Eve share first place (same points and %), Fay
-- (joined midweek, not yet played) is third. Pending week 2 doesn't count.
set role authenticated;
do $$ declare r record; n int := 0; begin
  perform pg_temp.as_player(6);
  for r in select * from public.league_h2h_table((select id from l where k = 'T')) loop
    n := n + 1;
    case n
      when 1 then assert r.rank = 1 and r.display_name = 'Dan' and r.played = 1 and r.won = 0 and r.drawn = 1
                     and r.lost = 0 and r.points = 1 and r.pct_total = 4.00 and r.tier = 'free', 'Dan ' || r::text;
      when 2 then assert r.rank = 1 and r.display_name = 'Eve' and r.points = 1 and r.pct_total = 4.00, 'Eve ' || r::text;
      when 3 then assert r.rank = 3 and r.display_name = 'Fay' and r.played = 0 and r.won = 0 and r.drawn = 0
                     and r.lost = 0 and r.points = 0 and r.pct_total = 0, 'Fay ' || r::text;
    end case;
  end loop;
  assert n = 3, 'three rows: ' || n;
  assert (select count(distinct member_id) from public.league_h2h_table((select id from l where k = 'T'))) = 3,
    'member ids are the stints';
end $$;
-- Eve leaves: former members drop out of the table; Dan keeps his draw.
reset role;
update public.league_members set left_at = pg_temp.uk('2026-09-15 10:00')
where league_id = (select id from l where k = 'T') and user_id = pg_temp.u(5);
set role authenticated;
do $$ begin
  perform pg_temp.as_player(4);
  assert (select array_agg(display_name order by rank, display_name) from public.league_h2h_table((select id from l where k = 'T')))
         = array['Dan', 'Fay'], 'Eve gone from the table';
  assert (select points from public.league_h2h_table((select id from l where k = 'T')) where display_name = 'Dan') = 1,
    'Dan keeps his point';
  perform pg_temp.as_player(5);
  assert pg_temp.err($q$ select * from public.league_h2h_table((select id from l where k = 'T')) $q$)
         = 'You''re not in this league.', 'former member refused';
end $$;
reset role;

-- ---------- Week 2: past self loses to last week, a draw ----------

do $$ declare r public.h2h_fixtures; begin
  assert public.close_matchweeks(pg_temp.uk('2026-09-21 03:23')) = 1, 'week 2 closed';
  r := pg_temp.f('H', '2026-09-20', 1);
  assert r.home_pct = 5.00 and r.away_pct is null and r.home_points = 0 and r.away_points is null,
    'Alice +5 loses to her own +10: ' || r::text;
  r := pg_temp.f('H', '2026-09-20', 2);
  assert r.home_pct = 2.00 and r.away_pct = 2.00 and r.home_points = 1 and r.away_points = 1,
    'Bob and Cat draw: ' || r::text;
end $$;

-- ---------- Week 3: Cat kicked on Wednesday and back on Thursday ----------

update public.league_members set left_at = pg_temp.uk('2026-09-23 10:00'), kicked = true
where league_id = (select id from l where k = 'H') and user_id = pg_temp.u(3);
insert into public.league_members (league_id, user_id, joined_at, join_value)
values ((select id from l where k = 'H'), pg_temp.u(3), pg_temp.uk('2026-09-24 10:00'), 1000);
insert into l select 'cat stint', max(id) from public.league_members
where league_id = (select id from l where k = 'H') and user_id = pg_temp.u(3);

-- The job running midweek after the kick and rejoin gives Cat no second
-- fixture that week (the week already has its pairings).
do $$ begin
  perform public.h2h_make_pairings(pg_temp.uk('2026-09-24 12:00'));
  perform public.close_matchweeks(pg_temp.uk('2026-09-24 12:00'));
  assert (select count(*) from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-09-27') = 2,
    'week 3 still has its two fixtures';
  assert (select count(*) from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-09-27'
            and pg_temp.u(3) in (home_user, away_user)) = 1, 'Cat still in one fixture in week 3';
end $$;

do $$ declare r public.h2h_fixtures; begin
  assert public.close_matchweeks(pg_temp.uk('2026-09-28 03:23')) = 1, 'week 3 closed';
  -- Cat (home) gets no result; Alice plays her own last week (+7 v +5).
  r := pg_temp.f('H', '2026-09-27', 3);
  assert r.status = 'scored' and r.home_pct is null and r.home_points is null
     and r.away_pct = 7.00 and r.away_points = 3, 'Cat no result, Alice beats past self: ' || r::text;
  -- Bob +1 loses to his own +2.
  r := pg_temp.f('H', '2026-09-27', 2);
  assert r.home_pct = 1.00 and r.home_points = 0 and r.away_points is null, 'Bob loses to past self: ' || r::text;
end $$;

-- ---------- Weeks 4 and 5: void ----------

do $$ declare r public.h2h_fixtures; begin
  assert public.close_matchweeks(pg_temp.uk('2026-10-05 03:23')) = 1, 'week 4 closed';
  assert (select status from public.matchweeks where week_end = '2026-10-04') = 'void', 'week 4 void';
  for r in select * from public.h2h_fixtures where league_id = (select id from l where k = 'H') and week_end = '2026-10-04' loop
    assert r.status = 'void' and r.home_pct is null and r.away_pct is null
       and r.home_points is null and r.away_points is null, 'void fixture: ' || r::text;
  end loop;
  assert (select count(*) from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-10-04' and status = 'void') = 2,
    'both week 4 fixtures void';
  -- Nobody has a snapshot for Sunday 4 Oct, so nobody is paired for week 5.
  assert not exists (select 1 from public.h2h_fixtures where week_end = '2026-10-11'), 'week 5 not paired';
end $$;

-- Monday 12 Oct: closes week 5 (void), then pairs week 6. Bob v Cat (the
-- void week's pair) still counts as played in cycle 2, and Alice had past
-- self this cycle, so Alice plays Bob or Cat.
do $$ declare r record; begin
  assert not exists (select 1 from public.h2h_fixtures where week_end = '2026-10-18'), 'week 6 not paired before the run';
  assert public.close_matchweeks(pg_temp.uk('2026-10-12 03:23')) = 1, 'week 5 closed';
  assert (select status from public.matchweeks where week_end = '2026-10-11') = 'void', 'week 5 void';
  assert (select count(*) from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-10-18'
            and status = 'pending' and cycle = 2) = 2, 'week 6 paired by the run, cycle 2';
  assert not exists (select 1 from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-10-18'
            and array[home_user, away_user] <@ array[pg_temp.u(2), pg_temp.u(3)]), 'no Bob v Cat repeat';
  assert not exists (select 1 from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-10-18'
            and home_user = pg_temp.u(1) and away_user is null), 'Alice not past self again';
end $$;

-- ---------- Week 6: everyone 0%, so every match is a draw ----------
-- (Past self plays week 5, which was void: 0%.)

do $$ declare r public.h2h_fixtures; begin
  assert public.close_matchweeks(pg_temp.uk('2026-10-19 03:23')) = 1, 'week 6 closed';
  for r in select * from public.h2h_fixtures where league_id = (select id from l where k = 'H') and week_end = '2026-10-18' loop
    assert r.status = 'scored' and r.home_pct = 0 and r.home_points = 1
       and (r.away_user is null and r.away_pct is null and r.away_points is null
            or r.away_pct = 0 and r.away_points = 1), 'draw: ' || r::text;
  end loop;
  assert (select count(*) from public.h2h_fixtures
          where league_id = (select id from l where k = 'H') and week_end = '2026-10-25' and status = 'pending') = 2,
    'week 7 paired';
end $$;

-- The table. Alice: W(+10) L(+5) W(+7) D(0) = 7 pts, 22%. Cat: W(+3) D(+2)
-- D(0) = 5 pts, 5% (no result in week 3; her record survived the kick).
-- Bob: L(+5) D(+2) L(+1) D(0) = 2 pts, 8%.
set role authenticated;
do $$ declare r record; n int := 0; begin
  perform pg_temp.as_player(3);
  for r in select * from public.league_h2h_table((select id from l where k = 'H')) loop
    n := n + 1;
    case n
      when 1 then assert row(r.rank, r.display_name, r.played, r.won, r.drawn, r.lost, r.points, r.pct_total)
                         = row(1, 'Alice', 4, 2, 1, 1, 7, 22.00::numeric), 'Alice ' || r::text;
      when 2 then assert row(r.rank, r.display_name, r.played, r.won, r.drawn, r.lost, r.points, r.pct_total)
                         = row(2, 'Cat', 3, 1, 2, 0, 5, 5.00::numeric), 'Cat ' || r::text;
      when 3 then assert row(r.rank, r.display_name, r.played, r.won, r.drawn, r.lost, r.points, r.pct_total)
                         = row(3, 'Bob', 4, 0, 2, 2, 2, 8.00::numeric), 'Bob ' || r::text;
    end case;
  end loop;
  assert n = 3, 'three rows: ' || n;
  -- Recent results carry past_pct: the score a player with no opponent
  -- (past self, or the opponent gone) was compared against.
  declare j jsonb; begin
    j := public.league_h2h_matchups((select id from l where k = 'H'), 10)->'recent';
    assert (select array_agg(x->>'week_end') from jsonb_array_elements(j) x)
           = array['2026-10-18', '2026-10-04', '2026-09-27', '2026-09-20', '2026-09-13'], 'H weeks: ' || j::text;
    -- 27 Sep: Cat gone, Alice +7 against her own +5; Bob +1 against his own +2.
    assert j->2->'fixtures' = '[{"home": "Cat", "away": "Alice", "home_pct": null, "away_pct": 7.00, "home_points": null, "away_points": 3, "past_pct": 5.00},
                                {"home": "Bob", "away": null, "home_pct": 1.00, "away_pct": null, "home_points": 0, "away_points": null, "past_pct": 2.00}]'::jsonb,
      '27 Sep past_pct: ' || (j->2)::text;
    -- 20 Sep: a real pair has none; Alice against her own +10.
    assert (select array_agg(x->>'past_pct' order by x->>'home') from jsonb_array_elements(j->3->'fixtures') x)
           = array['10.00', null], '20 Sep past_pct: ' || (j->3)::text;
    -- 13 Sep: Cat had no previous week, so 0.
    assert (select x->'past_pct' from jsonb_array_elements(j->4->'fixtures') x where x->>'home' = 'Cat') = '0'::jsonb,
      '13 Sep past_pct: ' || (j->4)::text;
    -- Void week: no result, so none.
    assert (select bool_and(x->'past_pct' = 'null'::jsonb) from jsonb_array_elements(j->1->'fixtures') x),
      'void past_pct: ' || (j->1)::text;
    -- 18 Oct: past self plays the void week before, 0.
    assert (select x->'past_pct' from jsonb_array_elements(j->0->'fixtures') x where x->'away' = 'null'::jsonb) = '0'::jsonb,
      '18 Oct past_pct: ' || (j->0)::text;
  end;
  -- Cat's row is her current stint.
  assert (select member_id from public.league_h2h_table((select id from l where k = 'H')) where display_name = 'Cat')
         = (select id from l where k = 'cat stint'),
    'Cat''s current stint';
  -- league_detail marks the caller's own row, so the site can find it in the table.
  assert (select array_agg((m->>'member_id')::bigint)
          from jsonb_array_elements(public.league_detail((select id from l where k = 'H'))->'members') m
          where (m->>'is_me')::boolean) = array[(select id from l where k = 'cat stint')], 'is_me is Cat';

  perform pg_temp.as_player(8);
  assert pg_temp.err($q$ select * from public.league_h2h_table((select id from l where k = 'H')) $q$)
         = 'You''re not in this league.', 'non-member table';
  assert pg_temp.err($q$ select public.league_h2h_matchups((select id from l where k = 'H')) $q$)
         = 'You''re not in this league.', 'non-member matchups';
  perform set_config('request.jwt.claims', '', false);
  assert pg_temp.err($q$ select * from public.league_h2h_table((select id from l where k = 'H')) $q$)
         = 'Sign in to use leagues.', 'signed out table';
  assert pg_temp.err($q$ select public.league_h2h_matchups((select id from l where k = 'H')) $q$)
         = 'Sign in to use leagues.', 'signed out matchups';
end $$;
reset role;

-- ---------- A new season (Review Focus 5) ----------
-- The reset (Wednesday 21 Oct) cancels the week in progress, then records
-- the new season. Its first matchweek ends Sunday 1 Nov.

do $$ declare v_old_scored int; begin
  select count(*) into v_old_scored from public.h2h_fixtures where status = 'scored';
  -- As supabase-season-reset.sql does:
  update public.h2h_fixtures set status = 'cancelled' where status = 'pending';
  update public.site_settings set value = '{"start":"2026-10-21T12:00:00Z"}'::jsonb where key = 'season';

  assert (select count(*) from public.h2h_fixtures where week_end = '2026-10-25' and status = 'cancelled') = 2,
    'week 7 cancelled';
  assert public.close_matchweeks(pg_temp.uk('2026-10-26 03:23')) = 0, 'cancelled week never closes';
  assert public.close_matchweeks(pg_temp.uk('2026-11-02 03:23')) = 1, 'new season''s first week closes';
  assert (select count(*) from public.h2h_fixtures where week_end = '2026-10-25' and status = 'cancelled') = 2,
    'cancelled fixtures never score';
  assert (select count(*) from public.h2h_fixtures where status = 'scored') = v_old_scored, 'old results kept';
end $$;

set role authenticated;
do $$ begin
  perform pg_temp.as_player(1);
  assert (select array_agg(row(rank, display_name, played, points, pct_total)::text order by rank, display_name)
          from public.league_h2h_table((select id from l where k = 'H')))
         = array[row(1, 'Alice', 0, 0, 0::numeric)::text, row(1, 'Bob', 0, 0, 0::numeric)::text,
                 row(1, 'Cat', 0, 0, 0::numeric)::text],
    'new season starts at 0: ' || (select string_agg(t::text, ' ') from public.league_h2h_table((select id from l where k = 'H')) t);
  assert public.league_h2h_matchups((select id from l where k = 'H')) = '{"current": null, "recent": []}'::jsonb,
    'no matchups yet this season: ' || public.league_h2h_matchups((select id from l where k = 'H'))::text;
end $$;
reset role;

-- ---------- create_league ----------

set role authenticated;
do $$ declare v_id bigint; e text; begin
  perform pg_temp.as_player(7);
  v_id := public.create_league('Rivals', 'h2h');
  insert into l values ('rivals', v_id);
  e := pg_temp.err($q$ select public.create_league('x', 'other') $q$);
  assert e = 'Choose Classic or H2H.', 'other type: ' || e;
  e := pg_temp.err($q$ select public.create_league('x', null) $q$);
  assert e = 'Choose Classic or H2H.', 'no type: ' || e;
  v_id := public.create_league('Plain', 'classic');
  insert into l values ('plain', v_id);
end $$;
reset role;
do $$ begin
  assert (select type from public.leagues where id = (select id from l where k = 'rivals')) = 'h2h', 'h2h stored';
  assert (select type from public.leagues where id = (select id from l where k = 'plain')) = 'classic', 'classic stored';
  assert (select count(*) from public.leagues where owner_id = pg_temp.u(7)) = 2, 'refused types made nothing';
end $$;

-- ---------- Matchups, around today's week ----------
-- A season that started 10 weeks ago. cur is the Sunday of the UK week in
-- progress now. League M: Ivy, Jo, Kit. League N: Ivy, Lou.

update public.site_settings set value = jsonb_build_object('start', now() - interval '70 days') where key = 'season';
create temp table cur as
select d + (7 - extract(isodow from d)::integer) % 7 as w
from (select (now() at time zone 'Europe/London')::date as d) t;
grant select on cur to authenticated;
select pg_temp.league('M', array[9, 10, 11]);
select pg_temp.league('N', array[9, 12]);
create function pg_temp.w(p_weeks int) returns date language sql stable as
$$ select w + 7 * p_weeks from cur $$;

set role authenticated;
do $$ begin
  perform pg_temp.as_player(9);
  assert public.league_h2h_matchups((select id from l where k = 'M')) = '{"current": null, "recent": []}'::jsonb,
    'nothing before pairings';
end $$;
reset role;

-- League N's fixtures never show in league M.
select pg_temp.fx('N', pg_temp.w(0), 9, 12), pg_temp.fx('N', pg_temp.w(-1), 12, 9, 1, 'scored');
set role authenticated;
do $$ begin
  perform pg_temp.as_player(9);
  assert public.league_h2h_matchups((select id from l where k = 'M')) = '{"current": null, "recent": []}'::jsonb,
    'other leagues hidden';
  assert public.league_h2h_matchups((select id from l where k = 'N'))->'current'->>'week_end' = pg_temp.w(0)::text,
    'N''s own current week';
end $$;
reset role;

-- This week's pairings, made now; a stray future week stays hidden.
insert into public.portfolio_snapshots (user_id, day, value)
select pg_temp.u(n), pg_temp.w(-1), 1000 from generate_series(9, 11) n;
do $$ begin
  assert public.h2h_pair_week((select id from l where k = 'M'), pg_temp.w(0)) = 2, 'M paired now';
end $$;
select pg_temp.fx('M', pg_temp.w(1), 10, 11);

set role authenticated;
do $$ declare j jsonb; c jsonb; begin
  perform pg_temp.as_player(10);
  j := public.league_h2h_matchups((select id from l where k = 'M'));
  c := j->'current';
  assert c->>'week_end' = pg_temp.w(0)::text, 'current week: ' || j::text;
  assert jsonb_array_length(c->'fixtures') = 2, 'two fixtures: ' || j::text;
  assert (select array_agg(n order by n) from (
            select x->>'home' as n from jsonb_array_elements(c->'fixtures') x
            union all
            select x->>'away' from jsonb_array_elements(c->'fixtures') x where x->>'away' is not null) s)
         = array['Ivy', 'Jo', 'Kit'], 'everyone once: ' || j::text;
  assert (select count(*) from jsonb_array_elements(c->'fixtures') x where x->'away' = 'null'::jsonb) = 1,
    'one past self: ' || j::text;
  assert (select bool_and((select array_agg(k order by k) from jsonb_object_keys(x) k) = array['away', 'home'])
          from jsonb_array_elements(c->'fixtures') x), 'current fixtures are names only: ' || j::text;
  assert position(pg_temp.w(1)::text in j::text) = 0, 'future week hidden: ' || j::text;
  assert j->'recent' = '[]'::jsonb, 'no recent yet: ' || j::text;
end $$;
reset role;

-- Recent weeks: last week scored, the week before void, then two scored
-- weeks, one cancelled week and one from last season.
select pg_temp.fx('M', pg_temp.w(-1), 9, 10, 1, 'scored'), pg_temp.fx('M', pg_temp.w(-1), 11, null, 1, 'scored'),
       pg_temp.fx('M', pg_temp.w(-2), 10, 11, 1, 'void'), pg_temp.fx('M', pg_temp.w(-2), 9, null, 1, 'void'),
       pg_temp.fx('M', pg_temp.w(-3), 9, 11, 1, 'scored'), pg_temp.fx('M', pg_temp.w(-3), 10, null, 1, 'scored'),
       pg_temp.fx('M', pg_temp.w(-4), 10, 9, 1, 'scored'),
       pg_temp.fx('M', pg_temp.w(-5), 9, 10, 1, 'cancelled');
update public.h2h_fixtures set home_pct = 1.5, away_pct = -2, home_points = 3, away_points = 0
where league_id = (select id from l where k = 'M') and week_end = pg_temp.w(-1) and home_user = pg_temp.u(9);
update public.h2h_fixtures set home_pct = 0.25, home_points = 3
where league_id = (select id from l where k = 'M') and week_end = pg_temp.w(-1) and home_user = pg_temp.u(11);
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status)
values ((select id from l where k = 'M'), now() - interval '300 days', pg_temp.w(-20), 1, pg_temp.u(9), pg_temp.u(11), 'scored');

set role authenticated;
do $$ declare j jsonb; r jsonb; begin
  perform pg_temp.as_player(11);
  j := public.league_h2h_matchups((select id from l where k = 'M'));
  r := j->'recent';
  assert jsonb_array_length(r) = 3, 'three recent weeks: ' || j::text;
  assert r->0->>'week_end' = pg_temp.w(-1)::text and r->0->>'status' = 'scored'
     and r->1->>'week_end' = pg_temp.w(-2)::text and r->1->>'status' = 'void'
     and r->2->>'week_end' = pg_temp.w(-3)::text and r->2->>'status' = 'scored', 'newest first: ' || j::text;
  assert r->0->'fixtures' = '[{"home": "Ivy", "away": "Jo", "home_pct": 1.50, "away_pct": -2.00, "home_points": 3, "away_points": 0, "past_pct": null},
                              {"home": "Kit", "away": null, "home_pct": 0.25, "away_pct": null, "home_points": 3, "away_points": null, "past_pct": 0}]'::jsonb,
    'last week''s results: ' || (r->0)::text;
  assert r->1->'fixtures' = '[{"home": "Jo", "away": "Kit", "home_pct": null, "away_pct": null, "home_points": null, "away_points": null, "past_pct": null},
                              {"home": "Ivy", "away": null, "home_pct": null, "away_pct": null, "home_points": null, "away_points": null, "past_pct": null}]'::jsonb,
    'void week: ' || (r->1)::text;
  assert j->'current'->>'week_end' = pg_temp.w(0)::text, 'current still there';

  r := public.league_h2h_matchups((select id from l where k = 'M'), 10)->'recent';
  assert (select array_agg(x->>'week_end') from jsonb_array_elements(r) x)
         = array[pg_temp.w(-1)::text, pg_temp.w(-2)::text, pg_temp.w(-3)::text, pg_temp.w(-4)::text],
    'all this season''s finished weeks, no cancelled or old-season week: ' || r::text;
  -- Both sides gone (no result either side): no past_pct.
  assert r->3->'fixtures'->0->'past_pct' = 'null'::jsonb and r->3->'fixtures'->0->'home_points' = 'null'::jsonb,
    'both gone: ' || (r->3)::text;
  assert public.league_h2h_matchups((select id from l where k = 'M'), 0)->'recent' = '[]'::jsonb, 'p_recent 0';

  -- Names only: no user ids or emails anywhere.
  j := public.league_h2h_matchups((select id from l where k = 'M'), 10);
  assert position('@' in j::text) = 0 and position('-0000-0000-0000-' in j::text) = 0, 'no ids or emails: ' || j::text;

  perform pg_temp.as_player(13);
  assert pg_temp.err($q$ select public.league_h2h_matchups((select id from l where k = 'M')) $q$)
         = 'You''re not in this league.', 'non-member refused';
  perform pg_temp.as_player(12);
  assert pg_temp.err($q$ select public.league_h2h_matchups((select id from l where k = 'M')) $q$)
         = 'You''re not in this league.', 'member of another league refused';
end $$;
reset role;

-- Before a season: the table is empty and there are no matchups.
update public.site_settings set value = jsonb_build_object('start', now() + interval '30 days') where key = 'season';
set role authenticated;
do $$ begin
  perform pg_temp.as_player(9);
  assert not exists (select 1 from public.league_h2h_table((select id from l where k = 'M'))), 'table empty before the season';
  assert public.league_h2h_matchups((select id from l where k = 'M')) = '{"current": null, "recent": []}'::jsonb,
    'no matchups before the season';
end $$;
reset role;
delete from public.site_settings where key = 'season';
set role authenticated;
do $$ begin
  perform pg_temp.as_player(9);
  assert not exists (select 1 from public.league_h2h_table((select id from l where k = 'M'))), 'table empty with no season';
  assert public.league_h2h_matchups((select id from l where k = 'M')) = '{"current": null, "recent": []}'::jsonb,
    'no matchups with no season';
end $$;
reset role;

-- ---------- Who can call what ----------

do $$ begin
  assert not has_function_privilege('anon', 'public.league_h2h_table(bigint)', 'execute'), 'anon table';
  assert not has_function_privilege('anon', 'public.league_h2h_matchups(bigint, integer)', 'execute'), 'anon matchups';
  assert has_function_privilege('authenticated', 'public.league_h2h_table(bigint)', 'execute'), 'authenticated table';
  assert has_function_privilege('authenticated', 'public.league_h2h_matchups(bigint, integer)', 'execute'), 'authenticated matchups';
  assert not has_function_privilege('authenticated', 'public.close_matchweeks(timestamptz)', 'execute'), 'close_matchweeks still job-only';
  assert has_function_privilege('service_role', 'public.close_matchweeks(timestamptz)', 'execute'), 'job can close weeks';
end $$;

rollback;
