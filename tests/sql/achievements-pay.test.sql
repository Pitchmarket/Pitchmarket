-- Achievements part 3 (supabase-achievements-1.sql): checking and paying
-- (check_achievements, ach_award), the player's view (my_achievements,
-- check_my_achievements), the nightly sweep, and the season reset and
-- fresh-start scripts.
-- The first part runs in one transaction and rolls back. The last part
-- runs supabase-season-reset.sql and supabase-achievements-fresh-start.sql,
-- which commit, so it puts the season and launch time back and deletes its
-- players at the end. Note: the reset deletes every holding, trade, bet and
-- snapshot in the test database, and the fresh start every earned row and
-- draw.

create temp table saved_settings as
  select key, value from public.site_settings where key in ('achievements_launch', 'season');

begin;

-- Launch: Monday 1 Mar 2027 12:00 UK. No season yet.
update public.site_settings set value = to_jsonb('2027-03-01T12:00:00Z'::timestamptz)
where key = 'achievements_launch';
delete from public.site_settings where key = 'season';

-- Players 1..20 (profiles come from the on_auth_user_created trigger).
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ae-0000-0000-0000-00000000000c')::uuid, 'pay' || n || '@example.com'
from generate_series(1, 20) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ae-0000-0000-0000-00000000000c')::uuid $$;
create function pg_temp.as_user(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true) $$;
create function pg_temp.as_anon() returns void language sql as
$$ select set_config('request.jwt.claims', '{"role":"anon"}', true) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;
create function pg_temp.bal(n int) returns numeric language sql as
$$ select coin_balance from public.profiles where id = pg_temp.u(n) $$;
create function pg_temp.earned(n int, p_code text, p_key text) returns bigint language sql as
$$ select count(*) from public.achievements_earned where user_id = pg_temp.u(n) and code = p_code and period_key = p_key $$;
create function pg_temp.notes(n int) returns bigint language sql as
$$ select count(*) from public.notifications where user_id = pg_temp.u(n) and kind = 'achievement' $$;
-- The codes in a check's "earned" list, sorted.
create function pg_temp.codes(p jsonb) returns text[] language sql as
$$ select coalesce(array_agg(e->>'code' order by e->>'code'), '{}') from jsonb_array_elements(p->'earned') e $$;
-- Fixes a player's weekly draw (the draw then leaves it alone).
create function pg_temp.draw(n int, w date, variadic p_codes text[]) returns void language sql as
$$ insert into public.achievement_week_draws (user_id, week_end, code)
   select pg_temp.u(n), w, c from unnest(p_codes) c $$;
create function pg_temp.month_draw(p_month text, variadic p_codes text[]) returns void language sql as
$$ delete from public.achievement_month_draws where month = p_month;
   insert into public.achievement_month_draws (month, code) select p_month, c from unnest(p_codes) c $$;

create temp table tm (league text primary key, id uuid);
insert into tm
select l, gen_random_uuid()
from unnest(array['epl', 'laliga', 'seriea', 'bundesliga', 'ligue1', 'championship',
                  'portugal', 'eredivisie', 'brazil']) l;
insert into public.teams (id, name, league, league_label, tier, price)
select id, 'Pay club ' || league, league, upper(league), 'mid', 10 from tm;
create function pg_temp.t(p_league text) returns uuid language sql as
$$ select id from tm where league = p_league $$;
create function pg_temp.trade(n int, p_at timestamptz, p_league text default 'epl') returns void language sql as
$$ insert into public.trades (user_id, team_id, side, qty, price, created_at)
   values (pg_temp.u(n), pg_temp.t(p_league), 'buy', 1, 10, p_at) $$;

-- Month draws for March and April 2027 (the same for everyone).
select pg_temp.month_draw('2027-03', 'm_trades_25', 'm_kick_20', 'm_leagues_5');
select pg_temp.month_draw('2027-04', 'm_trades_25', 'm_kick_20', 'm_targets_3');

-- ---------- Paying once ----------

-- Player 1 completes w_trades_3 in the week ending Sun 14 Mar 2027.
select pg_temp.draw(1, '2027-03-14', 'w_trades_3', 'w_levels', 'w_kick_7');
select pg_temp.trade(1, pg_temp.uk('2027-03-08 10:00'));
select pg_temp.trade(1, pg_temp.uk('2027-03-09 10:00'));
select pg_temp.trade(1, pg_temp.uk('2027-03-10 10:00'));

do $$
declare r jsonb;
begin
  assert pg_temp.bal(1) = 2000, 'starts at 2,000';
  r := public.check_achievements(pg_temp.u(1), pg_temp.uk('2027-03-10 18:00'));
  -- w_trades_3 (10) and the First trade badge (10).
  assert pg_temp.codes(r) = array['b_first_trade', 'w_trades_3'], 'first check earns ' || r::text;
  assert (select e->>'title' from jsonb_array_elements(r->'earned') e where e->>'code' = 'w_trades_3') = 'Busy week',
    'earned carries the title';
  assert (select (e->>'reward')::int from jsonb_array_elements(r->'earned') e where e->>'code' = 'w_trades_3') = 10,
    'earned carries the reward';
  assert pg_temp.bal(1) = 2020, 'paid 20: ' || pg_temp.bal(1);
  -- Two more checks (also what two checks at once come to): nothing more.
  r := public.check_achievements(pg_temp.u(1), pg_temp.uk('2027-03-10 18:00'));
  assert pg_temp.codes(r) = '{}', 'second check earns nothing: ' || r::text;
  r := public.check_achievements(pg_temp.u(1), pg_temp.uk('2027-03-11 09:00'));
  assert pg_temp.codes(r) = '{}', 'third check earns nothing: ' || r::text;
  assert pg_temp.bal(1) = 2020, 'balance unchanged by re-checks: ' || pg_temp.bal(1);
  assert pg_temp.earned(1, 'w_trades_3', 'W2027-03-14') = 1, 'one earned row';
  assert (select reward from public.achievements_earned
          where user_id = pg_temp.u(1) and code = 'w_trades_3') = 10, 'reward recorded';
  assert pg_temp.notes(1) = 2, 'one notification each: ' || pg_temp.notes(1);
  assert (select count(*) from public.notifications
          where user_id = pg_temp.u(1) and kind = 'achievement' and team_name = 'Busy week'
            and threshold = 10 and price = 0 and team_id is null and not read) = 1, 'notification shape';
  -- The draw stays as it was.
  assert (select array_agg(code order by code) from public.achievement_week_draws
          where user_id = pg_temp.u(1) and week_end = '2027-03-14') = array['w_kick_7', 'w_levels', 'w_trades_3'],
    'draw unchanged';
end $$;

-- The insert-conflict path: a second award of the same key pays nothing.
do $$
begin
  assert not public.ach_award(pg_temp.u(1), 'w_trades_3', 'W2027-03-14'), 'already earned: not paid again';
  assert pg_temp.bal(1) = 2020 and pg_temp.notes(1) = 2, 'conflict pays and notifies nothing';
  assert public.ach_award(pg_temp.u(1), 'w_levels', 'W2027-03-14'), 'a new key pays';
  assert pg_temp.bal(1) = 2040 and pg_temp.notes(1) = 3, 'paid 20 once';
  assert not public.ach_award(pg_temp.u(1), 'w_levels', 'W2027-03-14'), 'then refused';
  assert pg_temp.bal(1) = 2040 and pg_temp.notes(1) = 3, 'still paid once';
  -- An earned row that is already there (as a check running at the same
  -- moment would leave it) means the other check pays nothing.
  insert into public.achievements_earned (user_id, code, period_key, reward)
  values (pg_temp.u(1), 'w_kick_7', 'W2027-03-14', 35);
  perform public.ach_award(pg_temp.u(1), 'w_kick_7', 'W2027-03-14');
  assert pg_temp.bal(1) = 2040 and pg_temp.notes(1) = 3, 'row already there: no payment';
end $$;

-- ---------- Week-score items pay after the week closes ----------

-- From here there's a season, from 1 Mar 2027.
insert into public.site_settings (key, value) values ('season', '{"start":"2027-03-01T00:00:00Z"}'::jsonb);

select pg_temp.draw(2, '2027-03-14', 'w_watch_2', 'w_beat_avg', 'w_up_3');
select pg_temp.draw(2, '2027-03-21', 'w_watch_2', 'w_levels', 'w_kick_7');
do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(2), pg_temp.uk('2027-03-12 18:00'));
  assert pg_temp.codes(r) = '{}', 'not decided midweek: ' || r::text;
end $$;

-- The week closes: player 2 up 4%, player 3 down 0, so player 2 beats
-- the average (2%).
insert into public.matchweeks (week_end, season_start, status) values ('2027-03-14', '2027-03-01T00:00:00Z', 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values
  ('2027-03-14', pg_temp.u(2), 4), ('2027-03-14', pg_temp.u(3), 0);

do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(2), pg_temp.uk('2027-03-16 09:00'));
  assert pg_temp.codes(r) = array['w_beat_avg', 'w_up_3'], 'decided after the week: ' || r::text;
  assert pg_temp.earned(2, 'w_up_3', 'W2027-03-14') = 1, 'kept under last week''s key';
  assert pg_temp.bal(2) = 2055, 'paid 20 + 35: ' || pg_temp.bal(2);
  r := public.check_achievements(pg_temp.u(2), pg_temp.uk('2027-03-17 09:00'));
  assert pg_temp.codes(r) = '{}', 'once: ' || r::text;
end $$;

-- ---------- Last week's draw is settled on the next check ----------

-- Player 3: 2 trades midweek, a 3rd at Sunday 23:30, no check until
-- Monday. Holds 5 clubs now, but last week's w_hold_5 isn't settled (it
-- reads the present).
select pg_temp.draw(3, '2027-03-14', 'w_trades_3', 'w_hold_5', 'w_kick_7');
select pg_temp.draw(3, '2027-03-21', 'w_watch_2', 'w_levels', 'w_kick_7');
select pg_temp.trade(3, pg_temp.uk('2027-03-09 10:00'));
select pg_temp.trade(3, pg_temp.uk('2027-03-10 10:00'));
do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(3), pg_temp.uk('2027-03-10 18:00'));
  assert not ('w_trades_3' = any (pg_temp.codes(r))), 'only 2 trades';
end $$;
select pg_temp.trade(3, pg_temp.uk('2027-03-14 23:30'));
insert into public.holdings (user_id, team_id, shares)
select pg_temp.u(3), id, 1 from tm limit 5;
do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(3), pg_temp.uk('2027-03-15 10:00'));
  assert 'w_trades_3' = any (pg_temp.codes(r)), 'last week settled: ' || r::text;
  assert pg_temp.earned(3, 'w_trades_3', 'W2027-03-14') = 1, 'under last week''s key';
  assert pg_temp.earned(3, 'w_hold_5', 'W2027-03-14') = 0, 'w_hold_5 not settled for a past week';
  assert pg_temp.earned(3, 'w_trades_3', 'W2027-03-21') = 0, 'not this week''s';
end $$;

-- ---------- Last month's draw is settled after it ends ----------

-- Player 4: 25 trades in March 2027, the last at 31 Mar 23:30 BST.
select pg_temp.trade(4, pg_temp.uk('2027-03-10 10:00') + n * interval '1 hour') from generate_series(1, 24) n;
select pg_temp.trade(4, pg_temp.uk('2027-03-31 23:30'));
select pg_temp.draw(4, '2027-04-04', 'w_watch_2', 'w_levels', 'w_kick_7');
do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(4), pg_temp.uk('2027-04-01 09:00'));
  assert 'm_trades_25' = any (pg_temp.codes(r)), 'March settled in April: ' || r::text;
  assert pg_temp.earned(4, 'm_trades_25', 'M2027-03') = 1, 'under March''s key';
  assert pg_temp.earned(4, 'm_trades_25', 'M2027-04') = 0, 'not April''s';
end $$;

-- m_up_5 is decided once its month is over, by the real clock, so this
-- uses last month as of now.
update public.site_settings set value = to_jsonb(now() - interval '100 days') where key = 'achievements_launch';
select pg_temp.draw(5, public.ach_week_end(now()), 'w_watch_2', 'w_levels', 'w_kick_7');
do $$
declare
  v_prev_at timestamptz := public.ach_uk_midnight(to_date(public.ach_month(now()) || '-01', 'YYYY-MM-DD'))
                           - interval '1 second';
  v_prev text := public.ach_month(v_prev_at);
  r jsonb;
begin
  perform pg_temp.month_draw(v_prev, 'm_up_5', 'm_kick_20', 'm_trades_25');
  perform pg_temp.month_draw(public.ach_month(now()), 'm_kick_20', 'm_trades_25', 'm_leagues_5');
  insert into public.portfolio_snapshots (user_id, day, value) values
    (pg_temp.u(5), to_date(v_prev || '-01', 'YYYY-MM-DD'), 2000),
    (pg_temp.u(5), (v_prev_at at time zone 'Europe/London')::date, 2120);
  r := public.check_achievements(pg_temp.u(5));
  assert 'm_up_5' = any (pg_temp.codes(r)), 'last month up 6% settled: ' || r::text;
  assert pg_temp.earned(5, 'm_up_5', 'M' || v_prev) = 1, 'under last month''s key';
  assert pg_temp.earned(5, 'm_up_5', 'M' || public.ach_month(now())) = 0, 'not this month''s';
end $$;

-- ---------- A failing rule or draw doesn't stop the rest ----------

-- The failures below raise warnings on purpose: hide them (until the
-- sweep's test is done) so any other warning stands out.
set local client_min_messages = error;

update public.site_settings set value = to_jsonb('2027-03-01T12:00:00Z'::timestamptz) where key = 'achievements_launch';
-- Player 9's week holds a code with no rule (a test-only catalogue row).
insert into public.achievements (code, kind, tier, title, description, target, reward, sort)
values ('w_test_broken', 'weekly', 'easy', 'Broken', 'Test only', 1, 10, 999);
select pg_temp.draw(9, '2027-03-14', 'w_test_broken', 'w_trades_8', 'w_kick_7');
select pg_temp.trade(9, pg_temp.uk('2027-03-09 10:00'));
do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(9), pg_temp.uk('2027-03-10 18:00'));
  assert pg_temp.codes(r) = array['b_first_trade'], 'the rest still checked: ' || r::text;
end $$;
delete from public.achievement_week_draws where code = 'w_test_broken';
delete from public.achievements where code = 'w_test_broken';

-- A draw that fails (here: no easy code left) is skipped; badges still pay.
update public.achievements set kind = 'monthly', tier = null where tier = 'easy';
select pg_temp.trade(10, pg_temp.uk('2027-03-09 10:00'));
do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(10), pg_temp.uk('2027-03-10 18:00'));
  assert pg_temp.codes(r) = array['b_first_trade'], 'badge paid without a draw: ' || r::text;
  assert not exists (select 1 from public.achievement_week_draws where user_id = pg_temp.u(10)), 'no partial draw';
end $$;
update public.achievements a set kind = 'weekly', tier = 'easy' where a.sort between 101 and 106;

-- ---------- Milestones ----------

-- Player 11 reaches 10 trades this season and 10,000 net worth: two
-- levels, and the season's Double up.
select pg_temp.trade(11, pg_temp.uk('2027-03-02 10:00') + n * interval '1 hour') from generate_series(1, 10) n;
update public.profiles set coin_balance = 10000 where id = pg_temp.u(11);
select pg_temp.draw(11, '2027-03-14', 'w_watch_2', 'w_levels', 'w_kick_7');
do $$
declare r jsonb;
begin
  r := public.check_achievements(pg_temp.u(11), pg_temp.uk('2027-03-10 18:00'));
  assert pg_temp.codes(r) = array['b_first_trade', 'ms_net_worth_10k', 'ms_trades_10', 's_double_up'],
    'levels earned: ' || r::text;
  assert pg_temp.earned(11, 'ms_trades_10', 'B') = 1, 'kept as a badge';
  assert pg_temp.earned(11, 's_double_up', 'S2027-03-01') = 1, 'under the season''s key';
  assert pg_temp.bal(11) = 10000 + 10 + 50 + 20 + 250, 'paid: ' || pg_temp.bal(11);
end $$;

-- ---------- The sweep ----------

-- At Wed 12 May 2027: player 12 fails, 13 has been away 20 days, 14 is
-- active. Players 1..11 were last active in March or April.
create function pg_temp.visit(n int, p_at timestamptz) returns void language sql as
$$ insert into public.site_visits (at, day, user_id)
   values (p_at, (p_at at time zone 'Europe/London')::date, pg_temp.u(n)) $$;
select pg_temp.visit(12, pg_temp.uk('2027-05-11 10:00'));
select pg_temp.trade(12, pg_temp.uk('2027-05-11 10:00'));
select pg_temp.visit(13, pg_temp.uk('2027-04-22 10:00'));
insert into public.game_plays (user_id, day, game, finished, won, updated_at)
values (pg_temp.u(13), '2027-04-22', 'pay-test', true, false, pg_temp.uk('2027-04-22 10:00'));
insert into public.game_plays (user_id, day, game, finished, won, updated_at)
values (pg_temp.u(14), '2027-05-10', 'pay-test', true, true, pg_temp.uk('2027-05-10 10:00'));
select pg_temp.draw(n, '2027-05-16', 'w_watch_2', 'w_levels', 'w_hit_target') from generate_series(12, 14) n;

-- A check that fails outright for player 12 (test-only replacement).
alter function public.check_achievements(uuid, timestamptz) rename to check_achievements_real;
create function public.check_achievements(p_user uuid, p_now timestamptz default now())
 returns jsonb language plpgsql security definer set search_path = public as $f$
begin
  if p_user = '000012ae-0000-0000-0000-00000000000c' then
    raise exception 'test failure';
  end if;
  return check_achievements_real(p_user, p_now);
end $f$;

do $$
declare n integer;
begin
  -- The nightly job's calls: the ids, then one player at a time.
  assert public.achievement_sweep_players(pg_temp.uk('2027-05-12 03:00')) = array[pg_temp.u(12), pg_temp.u(14)],
    'active players: ' || public.achievement_sweep_players(pg_temp.uk('2027-05-12 03:00'))::text;
  assert public.achievement_sweep_players(pg_temp.uk('2027-04-25 03:00')) = array[pg_temp.u(13)],
    'active on 25 Apr: ' || public.achievement_sweep_players(pg_temp.uk('2027-04-25 03:00'))::text;
  assert public.achievement_sweep_players(pg_temp.uk('2030-01-01 03:00')) = '{}', 'nobody active: empty';
  n := public.sweep_achievements_one(pg_temp.u(12), pg_temp.uk('2027-05-12 03:00'));
  assert n = 0, 'a failing check gives 0, not an error: ' || n;
  -- The manual sweep loops over the same functions.
  n := public.sweep_achievements(pg_temp.uk('2027-05-12 03:00'));
  assert n = 1, 'one item earned in the sweep: ' || n;
  n := public.sweep_achievements_one(pg_temp.u(14), pg_temp.uk('2027-05-12 03:00'));
  assert n = 0, 'already paid: ' || n;
  assert pg_temp.earned(14, 'b_first_kickabout', 'B') = 1, 'active player checked after the failure';
  assert not exists (select 1 from public.achievements_earned where user_id = pg_temp.u(13)), 'inactive player skipped';
  assert not exists (select 1 from public.achievements_earned where user_id = pg_temp.u(12)), 'failed player: nothing';
end $$;

drop function public.check_achievements(uuid, timestamptz);
alter function public.check_achievements_real(uuid, timestamptz) rename to check_achievements;
set local client_min_messages = warning;

-- ---------- my_achievements and check_my_achievements ----------

-- Player 6, now (the real clock), with no season yet: 2 trades this week.
update public.site_settings set value = to_jsonb(now()) where key = 'achievements_launch';
delete from public.site_settings where key = 'season';
select pg_temp.draw(6, public.ach_week_end(now()), 'w_trades_3', 'w_levels', 'w_up_3');
select pg_temp.month_draw(public.ach_month(now()), 'm_trades_25', 'm_kick_20', 'm_leagues_5');
select pg_temp.trade(6, now());
select pg_temp.trade(6, now(), 'laliga');
insert into public.achievements_earned (user_id, code, period_key, reward)
values (pg_temp.u(6), 't_top10', 'T2026-04-01', 0);

do $$
declare
  r jsonb;
  w jsonb;
  m jsonb;
begin
  perform pg_temp.as_user(6);
  r := public.my_achievements();
  assert (select array_agg(k order by k) from jsonb_object_keys(r) k)
         = array['badges', 'earned_now', 'milestones', 'monthly', 'season', 'trophies', 'weekly'], 'keys ' || r::text;
  assert (select array_agg(e->>'code') from jsonb_array_elements(r->'earned_now') e) = array['b_first_trade'],
    'earned now ' || (r->'earned_now')::text;

  -- Weekly: this week's draw, in tier order.
  assert r->'weekly'->>'week_end' = to_char(public.ach_week_end(now()), 'YYYY-MM-DD'), 'week_end';
  assert jsonb_array_length(r->'weekly'->'items') = 3, 'three weekly items';
  w := r->'weekly'->'items'->0;
  assert w->>'code' = 'w_trades_3' and w->>'title' = 'Busy week' and w->>'tier' = 'easy'
         and (w->>'reward')::int = 10 and (w->>'progress')::int = 2 and (w->>'target')::int = 3
         and not (w->>'done')::boolean and w->'earned_at' = 'null'::jsonb
         and not (w->>'decided_monday')::boolean and w->>'description' like 'Make 3%', 'weekly item ' || w::text;
  w := r->'weekly'->'items'->2;
  assert w->>'code' = 'w_up_3' and (w->>'decided_monday')::boolean, 'week score decided Monday ' || w::text;

  -- Monthly: the month's draw.
  assert r->'monthly'->>'month' = public.ach_month(now()), 'month';
  assert r->'monthly'->>'ends' = to_char((to_date(public.ach_month(now()) || '-01', 'YYYY-MM-DD')
                                          + interval '1 month' - interval '1 day'), 'YYYY-MM-DD'),
    'month ends ' || (r->'monthly'->>'ends');
  m := (select e from jsonb_array_elements(r->'monthly'->'items') e where e->>'code' = 'm_leagues_5');
  assert (m->>'progress')::int = 2 and (m->>'target')::int = 5 and m->>'tier' is null, 'monthly item ' || m::text;
  assert jsonb_array_length(r->'monthly'->'items') = 3, 'three monthly items';

  -- Season: not started.
  assert r->'season'->>'started' = 'false', 'season not started';
  assert jsonb_array_length(r->'season'->'items') = 6, 'six season items';
  assert not exists (select 1 from jsonb_array_elements(r->'season'->'items') e
                     where (e->>'progress')::int <> 0 or (e->>'done')::boolean), 'season items idle';

  -- Badges: the 7 getting-started ones; the earned one has its date.
  assert jsonb_array_length(r->'badges') = 7, 'seven badges';
  assert (select e->>'earned_at' from jsonb_array_elements(r->'badges') e where e->>'code' = 'b_first_trade') is not null,
    'earned badge dated';
  assert (select e->'earned_at' from jsonb_array_elements(r->'badges') e where e->>'code' = 'b_watchlist') = 'null'::jsonb,
    'unearned badge has no date';
  assert (select array_agg(k order by k) from jsonb_object_keys(r->'badges'->0) k)
         = array['code', 'description', 'earned_at', 'reward', 'title'], 'badge keys';

  -- Milestones: 9 ladders, with their value and next level.
  assert jsonb_array_length(r->'milestones') = 9, 'nine ladders';
  m := (select e from jsonb_array_elements(r->'milestones') e where e->>'ladder' = 'trades');
  assert m->>'title' = 'Trades' and (m->>'value')::int = 2 and (m->>'next_target')::int = 10
         and jsonb_array_length(m->'levels') = 3 and m->'levels'->0->>'code' = 'ms_trades_10'
         and (m->'levels'->0->>'reward')::int = 20 and m->'levels'->0->'earned_at' = 'null'::jsonb, 'trades ladder ' || m::text;
  m := (select e from jsonb_array_elements(r->'milestones') e where e->>'ladder' = 'login_streak');
  assert jsonb_array_length(m->'levels') = 4 and m->>'title' = 'Login streak', 'login ladder ' || m::text;
  m := (select e from jsonb_array_elements(r->'milestones') e where e->>'ladder' = 'net_worth');
  assert (m->>'value')::int = 2010, 'net worth (with the First trade coins) ' || m::text;

  -- Trophies: the earned ones.
  assert r->'trophies' = jsonb_build_array(jsonb_build_object(
    'code', 't_top10', 'title', 'Top 10', 'season_start', '2026-04-01',
    'earned_at', (select earned_at from public.achievements_earned where user_id = pg_temp.u(6) and code = 't_top10'))),
    'trophies ' || (r->'trophies')::text;

  -- A third trade: check_my_achievements pays it.
  perform pg_temp.trade(6, now(), 'seriea');
  r := public.check_my_achievements();
  assert pg_temp.codes(r) = array['w_trades_3'], 'check_my_achievements ' || r::text;
  r := public.my_achievements();
  w := r->'weekly'->'items'->0;
  assert (w->>'done')::boolean and w->>'earned_at' is not null and (w->>'progress')::int = 3, 'done item ' || w::text;
  assert r->'earned_now' = '[]'::jsonb, 'nothing new';

  -- With a season, season items are live.
  insert into public.site_settings (key, value) values ('season', jsonb_build_object('start', now() - interval '1 day'));
  r := public.my_achievements();
  assert r->'season'->>'started' = 'true', 'season started';
  assert (select (e->>'progress')::int from jsonb_array_elements(r->'season'->'items') e
          where e->>'code' = 's_all_leagues') = 3, 'season progress ' || (r->'season')::text;

  -- Signed out.
  perform pg_temp.as_anon();
  assert pg_temp.err('select public.my_achievements()') = 'Sign in required', 'my_achievements signed out';
  assert pg_temp.err('select public.check_my_achievements()') = 'Sign in required', 'check signed out';
end $$;

-- ---------- Who can call what ----------

do $$ begin
  assert not has_function_privilege('anon', 'public.my_achievements()', 'execute'), 'anon: no my_achievements';
  assert not has_function_privilege('anon', 'public.check_my_achievements()', 'execute'), 'anon: no check';
  assert has_function_privilege('authenticated', 'public.my_achievements()', 'execute'), 'players: my_achievements';
  assert has_function_privilege('authenticated', 'public.check_my_achievements()', 'execute'), 'players: check';
  assert not has_function_privilege('authenticated', 'public.check_achievements(uuid, timestamptz)', 'execute'), 'internal check';
  assert not has_function_privilege('anon', 'public.check_achievements(uuid, timestamptz)', 'execute'), 'internal check (anon)';
  assert not has_function_privilege('authenticated', 'public.ach_award(uuid, text, text)', 'execute'), 'internal award';
  assert not has_function_privilege('authenticated', 'public.ach_run_check(uuid, timestamptz)', 'execute'), 'internal run';
  assert not has_function_privilege('authenticated', 'public.sweep_achievements(timestamptz)', 'execute'), 'sweep: no players';
  assert not has_function_privilege('anon', 'public.sweep_achievements(timestamptz)', 'execute'), 'sweep: no anon';
  assert has_function_privilege('service_role', 'public.sweep_achievements(timestamptz)', 'execute'), 'sweep: service role';
  -- The nightly job's three calls: the service role only.
  assert not has_function_privilege('authenticated', 'public.ach_draw_month_now(timestamptz)', 'execute'), 'month draw: no players';
  assert not has_function_privilege('anon', 'public.ach_draw_month_now(timestamptz)', 'execute'), 'month draw: no anon';
  assert has_function_privilege('service_role', 'public.ach_draw_month_now(timestamptz)', 'execute'), 'month draw: service role';
  assert not has_function_privilege('authenticated', 'public.achievement_sweep_players(timestamptz)', 'execute'), 'ids: no players';
  assert not has_function_privilege('anon', 'public.achievement_sweep_players(timestamptz)', 'execute'), 'ids: no anon';
  assert has_function_privilege('service_role', 'public.achievement_sweep_players(timestamptz)', 'execute'), 'ids: service role';
  assert not has_function_privilege('authenticated', 'public.sweep_achievements_one(uuid, timestamptz)', 'execute'), 'one: no players';
  assert not has_function_privilege('anon', 'public.sweep_achievements_one(uuid, timestamptz)', 'execute'), 'one: no anon';
  assert has_function_privilege('service_role', 'public.sweep_achievements_one(uuid, timestamptz)', 'execute'), 'one: service role';
  assert (select bool_and(p.prosecdef and p.proconfig @> array['search_path=public'])
          from pg_proc p where p.oid in ('public.ach_draw_month_now(timestamptz)'::regprocedure,
                                         'public.achievement_sweep_players(timestamptz)'::regprocedure,
                                         'public.sweep_achievements_one(uuid, timestamptz)'::regprocedure)),
    'security definer, search_path public';
end $$;

-- The service role can run the nightly calls.
set role service_role;
do $$ begin
  perform public.ach_draw_month_now(pg_temp.uk('2046-02-10 03:00'));
  assert public.achievement_sweep_players(pg_temp.uk('2027-05-12 03:00')) = array[pg_temp.u(12), pg_temp.u(14)],
    'service role reads the ids';
  assert public.sweep_achievements_one(pg_temp.u(14), pg_temp.uk('2027-05-12 03:00')) = 0, 'service role checks one';
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.achievement_month_draws where month = '2046-02') = 3, 'month drawn by the service role';
end $$;

rollback;

-- ---------- A check takes no draw lock once the draws exist ----------

-- So a site check never queues behind (or deadlocks with) the nightly
-- sweep, which holds the locks it took until it ends.
begin;
insert into auth.users (id, email) values
  ('000001ae-0000-0000-0000-0000000000ff', 'lock1@example.com'),
  ('000002ae-0000-0000-0000-0000000000ff', 'lock2@example.com');
delete from public.achievement_month_draws where month = public.ach_month(now());
insert into public.achievement_month_draws (month, code)
values (public.ach_month(now()), 'm_trades_25'), (public.ach_month(now()), 'm_kick_20'),
       (public.ach_month(now()), 'm_leagues_5');
insert into public.achievement_week_draws (user_id, week_end, code)
select '000001ae-0000-0000-0000-0000000000ff', public.ach_week_end(now()), c
from unnest(array['w_trades_3', 'w_levels', 'w_kick_7']) c;
do $$ begin
  perform public.check_achievements('000001ae-0000-0000-0000-0000000000ff');
  assert not exists (select 1 from pg_locks where locktype = 'advisory' and pid = pg_backend_pid()),
    'no advisory lock when both draws exist';
  -- A player not drawn yet: the week lock is taken (and the month's isn't).
  perform public.check_achievements('000002ae-0000-0000-0000-0000000000ff');
  assert (select count(*) from pg_locks where locktype = 'advisory' and pid = pg_backend_pid()) = 1,
    'one lock for a new weekly draw';
end $$;
rollback;

-- ---------- Season reset (commits) ----------

-- Season from 1 Sep 2026 (UK), launched before it. 12 players with big
-- values: 1..11 visible (1 the richest, 11 the poorest of them), 12 hidden
-- and richest of all. Only 1..8 and 12 traded or bet this season (4 with a
-- bet only; 9 traded before it), so only they can be top 10. 13 and 14
-- never played and sit at 2,000. Classic league: 1 (up most) and 2. H2H
-- league: 3 beat 4. Player 5 holds a badge and a season item.
update public.site_settings set value = to_jsonb('2026-08-01T00:00:00Z'::timestamptz) where key = 'achievements_launch';
insert into public.site_settings (key, value) values ('season', '{"start":"2026-08-31T23:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;

insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'af-0000-0000-0000-00000000000d')::uuid, 'reset' || n || '@example.com'
from generate_series(1, 14) n;
update public.profiles p set coin_balance = 1000000 - n * 1000
from generate_series(1, 12) n
where p.id = (lpad(n::text, 6, '0') || 'af-0000-0000-0000-00000000000d')::uuid;
update public.profiles set coin_balance = 5000000, hidden_from_leaderboard = true
where id = '000012af-0000-0000-0000-00000000000d';
insert into public.teams (id, name, league, league_label, tier, price)
values ('00000000-0000-0000-0000-0000000000af', 'Reset club', 'epl', 'EPL', 'mid', 10);
insert into public.trades (user_id, team_id, side, qty, price, created_at)
select (lpad(n::text, 6, '0') || 'af-0000-0000-0000-00000000000d')::uuid, '00000000-0000-0000-0000-0000000000af',
       'buy', 1, 10, '2026-10-01T12:00:00Z'
from unnest(array[1, 2, 3, 5, 6, 7, 8, 12]) n;
insert into public.trades (user_id, team_id, side, qty, price, created_at)
values ('000009af-0000-0000-0000-00000000000d', '00000000-0000-0000-0000-0000000000af', 'buy', 1, 10,
        '2026-08-20T12:00:00Z');
insert into public.bets (user_id, team_id, direction, stake, entry_price, opened_at)
values ('000004af-0000-0000-0000-00000000000d', '00000000-0000-0000-0000-0000000000af', 'up', 50, 10,
        '2026-10-01T12:00:00Z');

insert into public.leagues (name, type, owner_id, invite_code) values
  ('Reset classic', 'classic', '000001af-0000-0000-0000-00000000000d', 'RSTCL1'),
  ('Reset h2h', 'h2h', '000003af-0000-0000-0000-00000000000d', 'RSTH21');
insert into public.league_members (league_id, user_id, joined_at, join_value)
select l.id, u::uuid, '2026-08-01T00:00:00Z', 2000
from public.leagues l, unnest(case l.invite_code
  when 'RSTCL1' then array['000001af-0000-0000-0000-00000000000d', '000002af-0000-0000-0000-00000000000d']
  else array['000003af-0000-0000-0000-00000000000d', '000004af-0000-0000-0000-00000000000d'] end) u
where l.invite_code in ('RSTCL1', 'RSTH21');
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status,
                                 home_pct, away_pct, home_points, away_points)
select id, '2026-08-31T23:00:00Z', '2026-09-13', 1, '000004af-0000-0000-0000-00000000000d',
       '000003af-0000-0000-0000-00000000000d', 'scored', 1, 2, 0, 3
from public.leagues where invite_code = 'RSTH21';
insert into public.achievements_earned (user_id, code, period_key, reward) values
  ('000005af-0000-0000-0000-00000000000d', 'b_first_trade', 'B', 10),
  ('000005af-0000-0000-0000-00000000000d', 's_targets_10', 'S2026-09-01', 150);

-- A second H2H league whose table fails (test-only replacement): only its
-- trophy is skipped. The caller's request.jwt.claims are put back.
insert into public.leagues (name, type, owner_id, invite_code)
values ('Reset broken', 'h2h', '000006af-0000-0000-0000-00000000000d', 'RSTBRK');
insert into public.league_members (league_id, user_id, joined_at, join_value)
select id, '000006af-0000-0000-0000-00000000000d', '2026-08-01T00:00:00Z', 2000
from public.leagues where invite_code = 'RSTBRK';
alter function public.league_h2h_table(bigint) rename to league_h2h_table_real;
create function public.league_h2h_table(p_league bigint)
 returns table(rank integer, member_id bigint, display_name text, tier text, played integer, won integer,
               drawn integer, lost integer, points integer, pct_total numeric)
 language plpgsql security definer set search_path = public as $f$
begin
  if (select invite_code from leagues where id = p_league) = 'RSTBRK' then
    raise exception 'test failure';
  end if;
  return query select * from league_h2h_table_real(p_league);
end $f$;
select set_config('request.jwt.claims', '{"role":"reset-test"}', false);
set client_min_messages = error;

\ir ../../supabase-season-reset.sql

set client_min_messages = warning;
drop function public.league_h2h_table(bigint);
alter function public.league_h2h_table_real(bigint) rename to league_h2h_table;
do $$ begin
  assert current_setting('request.jwt.claims', true) = '{"role":"reset-test"}',
    'claims put back: ' || current_setting('request.jwt.claims', true);
  assert not exists (select 1 from public.achievements_earned
                     where code = 't_h2h' and user_id = '000006af-0000-0000-0000-00000000000d'), 'failed league skipped';
end $$;
select set_config('request.jwt.claims', '', false);

do $$
declare
  v_new text := 'S' || to_char(public.season_start() at time zone 'Europe/London', 'YYYY-MM-DD');
begin
  -- Top 10: the visible players who traded or bet this season, 1..8; not 9,
  -- 10 or 11 (none this season), not the hidden 12, and not 13 or 14
  -- (untouched at 2,000, though fewer than 10 played).
  assert (select array_agg(substr(user_id::text, 5, 2)::int order by user_id) from public.achievements_earned
          where code = 't_top10' and period_key = 'T2026-09-01'
            and user_id::text like '%af-0000-0000-0000-00000000000d') = array[1, 2, 3, 4, 5, 6, 7, 8],
    'top 10 trophies';
  assert (select array_agg(user_id) from public.achievements_earned where code = 't_league' and period_key = 'T2026-09-01')
         = array['000001af-0000-0000-0000-00000000000d'::uuid], 'Classic league winner';
  assert (select array_agg(user_id) from public.achievements_earned where code = 't_h2h' and period_key = 'T2026-09-01')
         = array['000003af-0000-0000-0000-00000000000d'::uuid], 'H2H league winner';
  assert (select bool_and(reward = 0) from public.achievements_earned where code like 't\_%'), 'trophies pay 0';
  assert (select count(*) from public.notifications where kind = 'achievement' and team_name = 'League winner'
            and user_id = '000001af-0000-0000-0000-00000000000d') = 1, 'trophy notified';
  -- Kept: the badge and the old season's row.
  assert (select count(*) from public.achievements_earned
          where user_id = '000005af-0000-0000-0000-00000000000d' and code in ('b_first_trade', 's_targets_10')) = 2,
    'earned rows kept';
  -- Season codes restart under the new key.
  assert v_new <> 'S2026-09-01', 'new season key';
  assert (select period_key from public.ach_period('s_targets_10', now())) = v_new, 'period uses the new key';
  assert public.ach_award('000005af-0000-0000-0000-00000000000d', 's_targets_10', v_new), 'can be earned again';
  assert (select count(*) from public.profiles where coin_balance <> 2000 and id <> '000005af-0000-0000-0000-00000000000d') = 0,
    'balances reset (trophies pay nothing)';
end $$;

-- ---------- Fresh start (commits) ----------

insert into public.achievement_week_draws (user_id, week_end, code)
values ('000005af-0000-0000-0000-00000000000d', '2026-12-06', 'w_trades_3');
insert into public.achievement_month_draws (month, code) values ('2026-01', 'm_trades_25')
on conflict do nothing;
insert into public.notifications (user_id, kind, threshold, price, team_name)
values ('000005af-0000-0000-0000-00000000000d', 'cashout', 1, 1, 'Kept');
update public.site_settings set value = to_jsonb('2026-01-01T00:00:00Z'::timestamptz) where key = 'achievements_launch';

\ir ../../supabase-achievements-fresh-start.sql

do $$ begin
  assert (select count(*) from public.achievements_earned) = 0, 'earned rows cleared';
  assert (select count(*) from public.achievement_week_draws) = 0, 'week draws cleared';
  assert (select count(*) from public.achievement_month_draws) = 0, 'month draws cleared';
  assert (select count(*) from public.notifications where kind = 'achievement') = 0, 'achievement notes cleared';
  assert (select count(*) from public.notifications where team_name = 'Kept') = 1, 'other notes kept';
  assert public.achievements_launch() between now() - interval '1 minute' and now(), 'launch reset to now';
  assert (select count(*) from public.achievements) = 70, 'catalogue kept';
end $$;

-- Put things back.
delete from auth.users where id::text like '%af-0000-0000-0000-00000000000d';
delete from public.teams where id = '00000000-0000-0000-0000-0000000000af';
delete from public.site_settings where key in ('achievements_launch', 'season');
insert into public.site_settings (key, value) select key, value from saved_settings;
