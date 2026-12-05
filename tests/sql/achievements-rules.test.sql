-- Achievements part 2 (supabase-achievements-1.sql): the progress rules
-- (achievement_progress, ach_ladder_metric) and each code's current period
-- (ach_period). Fixtures are inserted directly. Runs in one transaction and
-- rolls back, so it leaves nothing behind.
begin;

-- Launch: Monday 1 Mar 2027 12:00 UK. Season from 1 Apr 2027.
update public.site_settings set value = to_jsonb('2027-03-01T12:00:00Z'::timestamptz)
where key = 'achievements_launch';
insert into public.site_settings (key, value) values ('season', '{"start":"2027-04-01T00:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;

-- Players 1..70 (profiles come from the on_auth_user_created trigger).
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ad-0000-0000-0000-00000000000b')::uuid, 'rules' || n || '@example.com'
from generate_series(1, 70) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ad-0000-0000-0000-00000000000b')::uuid $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
-- A London wall-clock time as a timestamptz.
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;
-- Progress on a code in its period at the UK time p_at.
create function pg_temp.prog(n int, p_code text, p_at text) returns integer language sql as
$$ select public.achievement_progress(pg_temp.u(n), p_code, p.starts, p.ends)
   from public.ach_period(p_code, pg_temp.uk(p_at)) p $$;
create function pg_temp.metric(n int, p_ladder text) returns bigint language sql as
$$ select public.ach_ladder_metric(pg_temp.u(n), p_ladder) $$;

-- One club per league: the nine club leagues and the Champions League.
create temp table tm (league text primary key, id uuid);
insert into tm
select l, gen_random_uuid()
from unnest(array['epl', 'laliga', 'seriea', 'bundesliga', 'ligue1', 'championship',
                  'portugal', 'eredivisie', 'brazil', 'ucl']) l;
insert into public.teams (id, name, league, league_label, tier, price)
select id, 'Club ' || league, league, upper(league), 'mid', 10 from tm;
create function pg_temp.t(p_league text) returns uuid language sql as
$$ select id from tm where league = p_league $$;
create function pg_temp.trade(n int, p_league text, p_at text, p_side text default 'buy',
                              p_price numeric default 10, p_qty numeric default 1) returns void language sql as
$$ insert into public.trades (user_id, team_id, side, qty, price, created_at)
   values (pg_temp.u(n), pg_temp.t(p_league), p_side, p_qty, p_price, pg_temp.uk(p_at)) $$;
create function pg_temp.bet(n int, p_league text, p_at text, p_dir text default 'up',
                            p_target numeric default null, p_stop numeric default null,
                            p_closed text default null, p_how text default null,
                            p_payout numeric default null) returns void language sql as
$$ insert into public.bets (user_id, team_id, direction, stake, entry_price, target, stop,
                            opened_at, closed_at, payout, closed_how)
   values (pg_temp.u(n), pg_temp.t(p_league), p_dir, 100, 10, p_target, p_stop, pg_temp.uk(p_at),
           case when p_closed is not null then pg_temp.uk(p_closed) end, p_payout, p_how) $$;
create function pg_temp.play(n int, p_day date, p_game text, p_finished boolean, p_won boolean) returns void
language sql as
$$ insert into public.game_plays (user_id, day, game, finished, won, updated_at)
   values (pg_temp.u(n), p_day, p_game, p_finished, p_won, pg_temp.uk(p_day || ' 12:00')) $$;
create function pg_temp.visit(n int, p_at text) returns void language sql as
$$ insert into public.site_visits (at, day, user_id)
   values (pg_temp.uk(p_at), (pg_temp.uk(p_at) at time zone 'Europe/London')::date, pg_temp.u(n)) $$;
create temp table l (k text primary key, id bigint);
create function pg_temp.league(p_key text, p_type text, p_owner int) returns bigint language plpgsql as $$
declare v_id bigint;
begin
  insert into public.leagues (name, type, owner_id, invite_code)
  values (p_key, p_type, pg_temp.u(p_owner), upper(substr(md5('rules' || p_key), 1, 6)))
  returning id into v_id;
  insert into l values (p_key, v_id);
  return v_id;
end $$;
create function pg_temp.member(p_key text, n int, p_joined text, p_left text default null) returns void
language sql as
$$ insert into public.league_members (league_id, user_id, joined_at, left_at, join_value)
   values ((select id from l where k = p_key), pg_temp.u(n), pg_temp.uk(p_joined),
           case when p_left is not null then pg_temp.uk(p_left) end, 2000) $$;

-- ---------- Periods ----------

do $$
declare r record;
begin
  -- Weekly: Monday 00:00 to the next Monday 00:00 (UK), in summer time.
  select * into r from public.ach_period('w_trades_3', pg_temp.uk('2027-06-10 12:00'));
  assert r.period_key = 'W2027-06-13', 'week key ' || r.period_key;
  assert r.starts = pg_temp.uk('2027-06-07 00:00'), 'week starts ' || r.starts;
  assert r.ends = pg_temp.uk('2027-06-14 00:00'), 'week ends ' || r.ends;
  -- Sunday 23:30 UK is still that week; Monday 00:10 is the next.
  assert (select period_key from public.ach_period('w_trades_3', pg_temp.uk('2027-06-13 23:30'))) = 'W2027-06-13',
    'Sunday 23:30 BST in its week';
  assert (select period_key from public.ach_period('w_trades_3', pg_temp.uk('2027-06-14 00:10'))) = 'W2027-06-20',
    'Monday 00:10 BST in the next week';
  -- The launch week starts at the launch.
  select * into r from public.ach_period('w_kick_3', pg_temp.uk('2027-03-03 12:00'));
  assert r.period_key = 'W2027-03-07' and r.starts = '2027-03-01T12:00:00Z'::timestamptz, 'launch week starts at launch';

  -- Monthly: from the 1st 00:00 (UK).
  select * into r from public.ach_period('m_trades_25', pg_temp.uk('2027-06-10 12:00'));
  assert r.period_key = 'M2027-06', 'month key ' || r.period_key;
  assert r.starts = pg_temp.uk('2027-06-01 00:00') and r.ends = pg_temp.uk('2027-07-01 00:00'), 'month bounds';
  select * into r from public.ach_period('m_trades_25', pg_temp.uk('2027-03-20 12:00'));
  assert r.period_key = 'M2027-03' and r.starts = '2027-03-01T12:00:00Z'::timestamptz, 'launch month starts at launch';
  assert (select period_key from public.ach_period('m_up_5', pg_temp.uk('2027-06-30 23:30'))) = 'M2027-06',
    '30 Jun 23:30 BST is June';

  -- Season: from the season start, keyed by its UK date.
  select * into r from public.ach_period('s_double_up', pg_temp.uk('2027-06-10 12:00'));
  assert r.period_key = 'S2027-04-01', 'season key ' || r.period_key;
  assert r.starts = '2027-04-01T00:00:00Z'::timestamptz and r.ends = 'infinity', 'season bounds';
  -- Not before the season has started.
  assert not exists (select 1 from public.ach_period('s_double_up', pg_temp.uk('2027-03-20 12:00'))),
    'no season period before it starts';

  -- Badges and milestones: 'B', from the launch, for ever.
  select * into r from public.ach_period('b_first_trade', pg_temp.uk('2027-06-10 12:00'));
  assert r.period_key = 'B' and r.starts = '2027-03-01T12:00:00Z'::timestamptz and r.ends = 'infinity', 'badge period';
  select * into r from public.ach_period('ms_net_worth_10k', pg_temp.uk('2027-06-10 12:00'));
  assert r.period_key = 'B' and r.starts = '2027-03-01T12:00:00Z'::timestamptz, 'milestone period';

  -- Trophies have none; an unknown code is refused.
  assert not exists (select 1 from public.ach_period('t_top10', pg_temp.uk('2027-06-10 12:00'))), 'no trophy period';
  assert pg_temp.err($q$ select * from public.ach_period('nope', now()) $q$) like 'Unknown achievement%', 'unknown period';
  assert pg_temp.err($q$ select public.achievement_progress(pg_temp.u(1), 'nope', now(), now()) $q$)
    like 'Unknown achievement%', 'unknown progress';
  assert pg_temp.err($q$ select public.ach_ladder_metric(pg_temp.u(1), 'nope') $q$)
    like 'Unknown milestone ladder%', 'unknown ladder';
end $$;

-- Without a season: no season period.
update public.site_settings set value = '{"start":""}'::jsonb where key = 'season';
do $$ begin
  assert not exists (select 1 from public.ach_period('s_all_leagues', pg_temp.uk('2027-06-10 12:00'))),
    'no season period without a season';
end $$;
update public.site_settings set value = '{"start":"2027-04-01T00:00:00Z"}'::jsonb where key = 'season';

-- ---------- Trades ----------

-- 1: two trades and a bet in the week to 13 Jun.
select pg_temp.trade(1, 'epl', '2027-06-08 10:00');
select pg_temp.trade(1, 'epl', '2027-06-09 10:00', 'sell');
select pg_temp.bet(1, 'laliga', '2027-06-10 10:00');
-- 2: a trade before the launch, in the launch week, and one after it.
select pg_temp.trade(2, 'epl', '2027-03-01 09:00');
select pg_temp.trade(2, 'epl', '2027-03-01 13:00');
-- 3: Sunday 23:30 and Monday 00:10 (UK, summer time).
select pg_temp.trade(3, 'epl', '2027-06-13 23:30');
select pg_temp.trade(3, 'epl', '2027-06-14 00:10');
-- 4: only before the launch.
select pg_temp.trade(4, 'epl', '2027-02-01 10:00');
select pg_temp.bet(4, 'epl', '2027-02-02 10:00', 'up', 12, 8);

do $$ begin
  assert pg_temp.prog(1, 'w_trades_3', '2027-06-13 12:00') = 3, 'w_trades_3: 2 trades + 1 bet';
  assert pg_temp.prog(1, 'w_trades_8', '2027-06-13 12:00') = 3, 'w_trades_8 counts the same';
  assert pg_temp.prog(1, 'w_trades_3', '2027-06-20 12:00') = 0, 'nothing the next week';
  assert pg_temp.prog(1, 'm_trades_25', '2027-06-20 12:00') = 3, 'm_trades_25 in June';
  assert pg_temp.prog(1, 'b_first_trade', '2027-06-20 12:00') = 3, 'b_first_trade';
  assert pg_temp.prog(2, 'w_trades_3', '2027-03-03 12:00') = 1, 'trade before launch not counted: '
    || pg_temp.prog(2, 'w_trades_3', '2027-03-03 12:00');
  assert pg_temp.prog(3, 'w_trades_3', '2027-06-13 12:00') = 1, 'Sunday 23:30 BST counts for its week';
  assert pg_temp.prog(3, 'w_trades_3', '2027-06-14 12:00') = 1, 'Monday 00:10 BST counts for the next week';
  assert pg_temp.prog(4, 'b_first_trade', '2027-06-14 12:00') = 0, 'no badge for a pre-launch trade';
  assert pg_temp.prog(4, 'b_first_levels', '2027-06-14 12:00') = 0, 'no badge for a pre-launch bet with levels';
end $$;

-- ---------- Leagues traded ----------

-- 5: epl twice, laliga, and a bet on a Champions League club.
select pg_temp.trade(5, 'epl', '2027-06-08 10:00');
select pg_temp.trade(5, 'epl', '2027-06-08 11:00');
select pg_temp.trade(5, 'laliga', '2027-06-09 10:00');
-- 6: all nine club leagues and the Champions League this season; 7: eight.
select pg_temp.trade(6, league, '2027-05-10 10:00') from tm;
select pg_temp.trade(7, league, '2027-05-10 10:00') from tm where league not in ('brazil', 'ucl');
select pg_temp.bet(7, 'ucl', '2027-05-11 10:00');

do $$ begin
  assert pg_temp.prog(5, 'w_leagues_2', '2027-06-13 12:00') = 2, 'w_leagues_2: epl and laliga';
end $$;
select pg_temp.bet(5, 'ucl', '2027-06-10 10:00');
do $$ begin
  assert pg_temp.prog(5, 'w_leagues_2', '2027-06-13 12:00') = 3, 'a bet counts its league';
  assert pg_temp.prog(5, 'm_leagues_5', '2027-06-13 12:00') = 3, 'm_leagues_5';
  assert pg_temp.prog(6, 's_all_leagues', '2027-06-13 12:00') = 9, 's_all_leagues: the nine, not the UCL';
  assert pg_temp.prog(7, 's_all_leagues', '2027-06-13 12:00') = 8, 's_all_leagues: eight of nine';
end $$;

-- ---------- Kickabout ----------

-- 8: two wins on 7 Jun (one win day), a loss on 8 Jun, an unfinished game on 9 Jun.
select pg_temp.play(8, '2027-06-07', 'scouted', true, true);
select pg_temp.play(8, '2027-06-07', 'journeyman', true, true);
select pg_temp.play(8, '2027-06-08', 'scouted', true, false);
select pg_temp.play(8, '2027-06-09', 'scouted', false, false);
-- 9: every day 7..13 Jun, a gap, then 15 and 16 Jun; and every day
-- 20..28 Feb, before the launch.
select pg_temp.play(9, d::date, 'scouted', true, false) from generate_series('2027-06-07'::date, '2027-06-13', '1 day') d;
select pg_temp.play(9, d::date, 'scouted', true, false) from generate_series('2027-06-15'::date, '2027-06-16', '1 day') d;
select pg_temp.play(9, d::date, 'linkup', true, false) from generate_series('2027-02-20'::date, '2027-02-28', '1 day') d;
-- 10: won Kickabout on 3 different days.
select pg_temp.play(10, d::date, 'linkup', true, true) from generate_series('2027-06-07'::date, '2027-06-11', '2 days') d;

do $$ begin
  assert pg_temp.prog(8, 'w_kick_win_3', '2027-06-13 12:00') = 1, '2 wins on one day = 1 win day';
  assert pg_temp.prog(8, 'w_kick_3', '2027-06-13 12:00') = 2, 'play days: finished games only';
  assert pg_temp.prog(8, 'b_first_kickabout', '2027-06-13 12:00') = 2, 'b_first_kickabout';
  assert pg_temp.prog(8, 'w_kick_7', '2027-06-13 12:00') = 2, 'w_kick_7 for 2 days in a row';
  assert pg_temp.prog(9, 'w_kick_7', '2027-06-13 12:00') = 7, 'every day this week';
  assert pg_temp.prog(9, 'w_kick_7', '2027-06-20 12:00') = 2, 'next week 2 days';
  assert pg_temp.prog(9, 's_kick_streak_30', '2027-06-20 12:00') = 7, 'season streak: 7, gap, 2';
  assert pg_temp.prog(9, 'm_kick_20', '2027-06-20 12:00') = 9, 'm_kick_20: 9 play days in June';
  assert pg_temp.prog(10, 'w_kick_win_3', '2027-06-13 12:00') = 3, '3 win days';
  assert pg_temp.metric(8, 'kick_wins') = 1, 'kick_wins ladder';
  assert pg_temp.metric(10, 'kick_wins') = 3, 'kick_wins ladder 3';
  assert pg_temp.metric(9, 'kick_streak') = 7, 'kick_streak ladder: best run since launch';
  assert pg_temp.prog(9, 'ms_kick_streak_7', '2027-06-20 12:00') = 7, 'ms_kick_streak_7 gives the ladder value';
end $$;

-- ---------- Visits and the login streak ----------

-- 11: 7 Jun twice, 8 Jun, 10 Jun. Login days 2..11 Mar (10 in a row) after
-- visits on 28 Feb and 1 Mar 09:00 (before the launch), a gap, then June.
select pg_temp.visit(11, '2027-06-07 09:00');
select pg_temp.visit(11, '2027-06-07 19:00');
select pg_temp.visit(11, '2027-06-08 09:00');
select pg_temp.visit(11, '2027-06-10 09:00');
select pg_temp.visit(11, '2027-02-28 09:00');
select pg_temp.visit(11, '2027-03-01 09:00');
select pg_temp.visit(11, d::text) from generate_series('2027-03-02 09:00'::timestamp, '2027-03-11 09:00', '1 day') d;
-- Anonymous visits count for nobody.
insert into public.site_visits (at, day) values (pg_temp.uk('2027-06-09 09:00'), '2027-06-09');

do $$ begin
  assert pg_temp.prog(11, 'w_visit_4', '2027-06-13 12:00') = 3, 'w_visit_4: 3 different days';
  assert pg_temp.metric(11, 'login_streak') = 10, 'login streak: best run kept after a gap, nothing before launch: '
    || pg_temp.metric(11, 'login_streak');
  assert pg_temp.prog(11, 'ms_login_streak_7', '2027-06-13 12:00') = 10, 'ms_login_streak_7 done';
  assert pg_temp.prog(11, 'ms_login_streak_30', '2027-06-13 12:00') = 10, 'same value for every level';
end $$;
-- Visiting on 12 Mar makes the run 11.
select pg_temp.visit(11, '2027-03-12 22:00');
do $$ begin
  assert pg_temp.metric(11, 'login_streak') = 11, 'login streak grows';
end $$;

-- ---------- Practice, watchlist, joining leagues ----------

-- 12: a practice game and 2 watchlist clubs this week; 13: a watchlist
-- club from before the launch only. The watchlist stamps created_at itself
-- (tested below), so the trigger is off while these dated rows go in.
alter table public.watchlist disable trigger watchlist_stamp_created_at;
insert into public.practice_games (user_id, started_at) values (pg_temp.u(12), pg_temp.uk('2027-06-08 10:00'));
insert into public.watchlist (user_id, team_id, created_at) values
  (pg_temp.u(12), pg_temp.t('epl'), pg_temp.uk('2027-06-08 10:00')),
  (pg_temp.u(12), pg_temp.t('laliga'), pg_temp.uk('2027-06-09 10:00')),
  (pg_temp.u(13), pg_temp.t('epl'), pg_temp.uk('2027-02-08 10:00'));
alter table public.watchlist enable trigger watchlist_stamp_created_at;
insert into public.practice_games (user_id, started_at) values (pg_temp.u(13), pg_temp.uk('2027-02-08 10:00'));
-- 14: joins a Classic league in May; 15: a Classic league before the launch.
select pg_temp.league('classic14', 'classic', 14);
select pg_temp.member('classic14', 14, '2027-05-01 10:00');
select pg_temp.league('classic15', 'classic', 15);
select pg_temp.member('classic15', 15, '2027-02-01 10:00');

do $$ begin
  assert pg_temp.prog(12, 'w_practice', '2027-06-13 12:00') = 1, 'w_practice';
  assert pg_temp.prog(12, 'w_practice', '2027-06-20 12:00') = 0, 'w_practice next week';
  assert pg_temp.prog(12, 'b_first_practice', '2027-06-20 12:00') = 1, 'b_first_practice from practice_games';
  assert pg_temp.prog(13, 'b_first_practice', '2027-06-20 12:00') = 0, 'no practice badge before launch';
  assert pg_temp.prog(12, 'w_watch_2', '2027-06-13 12:00') = 2, 'w_watch_2';
  assert pg_temp.prog(12, 'b_watchlist', '2027-06-13 12:00') = 2, 'b_watchlist from watchlist.created_at';
  assert pg_temp.prog(13, 'b_watchlist', '2027-06-13 12:00') = 0, 'no watchlist badge before launch';
  assert pg_temp.prog(14, 'b_join_league', '2027-06-13 12:00') = 1, 'b_join_league';
  assert pg_temp.prog(14, 'b_join_h2h', '2027-06-13 12:00') = 0, 'a Classic league is not H2H';
  assert pg_temp.prog(15, 'b_join_league', '2027-06-13 12:00') = 0, 'joined before launch';
end $$;
select pg_temp.league('h2h14', 'h2h', 14);
select pg_temp.member('h2h14', 14, '2027-06-02 10:00', '2027-06-03 10:00');
do $$ begin
  assert pg_temp.prog(14, 'b_join_h2h', '2027-06-13 12:00') = 1, 'b_join_h2h from an H2H stint (even one left)';
  assert pg_temp.prog(14, 'b_join_league', '2027-06-13 12:00') = 2, 'b_join_league counts every stint';
end $$;

-- ---------- Bets: levels, targets, called it ----------

-- 16: a bet with levels; one with a target only; target hit; stopped.
select pg_temp.bet(16, 'epl', '2027-06-08 10:00', 'up', 12, 8);
select pg_temp.bet(16, 'epl', '2027-06-08 11:00', 'up', 12, null);
select pg_temp.bet(16, 'laliga', '2027-05-20 10:00', 'up', 12, 8, '2027-06-09 10:00', 'target', 150);
select pg_temp.bet(16, 'seriea', '2027-06-08 10:00', 'up', 12, 8, '2027-06-09 11:00', 'stop', 60);
-- 17: Under bets: on target in profit, cashed out ahead, cashed out behind,
-- stopped, and an Over bet on target.
select pg_temp.bet(17, 'epl', '2027-06-01 10:00', 'down', 8, 12, '2027-06-08 10:00', 'target', 130);
select pg_temp.bet(17, 'epl', '2027-06-01 10:00', 'down', null, null, '2027-06-09 10:00', 'cashed_out', 110);
select pg_temp.bet(17, 'epl', '2027-06-01 10:00', 'down', null, null, '2027-06-10 10:00', 'cashed_out', 90);
select pg_temp.bet(17, 'epl', '2027-06-01 10:00', 'down', 8, 12, '2027-06-10 11:00', 'stop', 101);
select pg_temp.bet(17, 'epl', '2027-06-01 10:00', 'up', 12, 8, '2027-06-11 10:00', 'target', 150);

do $$ begin
  assert pg_temp.prog(16, 'w_levels', '2027-06-13 12:00') = 2, 'w_levels: target and stop: '
    || pg_temp.prog(16, 'w_levels', '2027-06-13 12:00');
  assert pg_temp.prog(16, 'b_first_levels', '2027-06-13 12:00') = 3, 'b_first_levels';
  assert pg_temp.prog(16, 'w_hit_target', '2027-06-13 12:00') = 1, 'w_hit_target: closed on target this week';
  assert pg_temp.prog(16, 'm_targets_3', '2027-06-13 12:00') = 1, 'm_targets_3';
  assert pg_temp.prog(16, 's_targets_10', '2027-06-13 12:00') = 1, 's_targets_10';
  assert pg_temp.metric(16, 'targets') = 1, 'targets ladder';
  assert pg_temp.prog(16, 'w_called_it', '2027-06-13 12:00') = 0, 'an Over bet is not called it';
  assert pg_temp.prog(17, 'w_called_it', '2027-06-13 12:00') = 2, 'w_called_it: target or cashed out ahead, not a stop';
  assert pg_temp.prog(17, 'm_called_it_3', '2027-06-13 12:00') = 2, 'm_called_it_3';
  assert pg_temp.metric(17, 'called_it') = 2, 'called_it ladder';
  assert pg_temp.prog(17, 'w_hit_target', '2027-06-13 12:00') = 2, 'both target closes count';
end $$;

-- ---------- Minimums for targets and called it ----------

-- A bet counts only with a stake of 25 or more and a target (if it has one)
-- 5% or more from the entry price (10 here). Each player has one bet,
-- closed on Tuesday 8 Jun.
create function pg_temp.bet_min(n int, p_dir text, p_stake numeric, p_target numeric, p_how text) returns void
language sql as
$$ insert into public.bets (user_id, team_id, direction, stake, entry_price, target, stop,
                            opened_at, closed_at, payout, closed_how)
   values (pg_temp.u(n), pg_temp.t('epl'), p_dir, p_stake, 10, p_target,
           case when p_target is not null then case when p_dir = 'up' then 5 else 15 end end,
           pg_temp.uk('2027-06-07 10:00'), pg_temp.uk('2027-06-08 10:00'), p_stake * 1.3, p_how) $$;
select pg_temp.bet_min(41, 'up', 25, 10.5, 'target');       -- both exactly at the minimum
select pg_temp.bet_min(42, 'up', 24.99, 10.5, 'target');    -- stake just under
select pg_temp.bet_min(43, 'up', 25, 10.49, 'target');      -- target just under 5%
select pg_temp.bet_min(44, 'down', 25, 9.5, 'target');      -- Under, exactly 5%
select pg_temp.bet_min(45, 'down', 25, 9.51, 'target');     -- Under, just under 5%
select pg_temp.bet_min(46, 'down', 24, 9, 'target');        -- Under, stake under
select pg_temp.bet_min(47, 'down', 25, null, 'cashed_out'); -- cashed out ahead, no target
select pg_temp.bet_min(48, 'down', 20, null, 'cashed_out'); -- the same, stake under
-- Called it also needs a payout of at least 1.05 times the stake, with or
-- without a target (stake 100 here). Players 61..64.
create function pg_temp.bet_gain(n int, p_target numeric, p_how text, p_payout numeric) returns void
language sql as
$$ insert into public.bets (user_id, team_id, direction, stake, entry_price, target, stop,
                            opened_at, closed_at, payout, closed_how)
   values (pg_temp.u(n), pg_temp.t('laliga'), 'down', 100, 10, p_target,
           case when p_target is not null then 15 end,
           pg_temp.uk('2027-06-07 10:00'), pg_temp.uk('2027-06-08 10:00'), p_payout, p_how) $$;
select pg_temp.bet_gain(61, null, 'cashed_out', 105);     -- exactly 5% up, no target
select pg_temp.bet_gain(62, null, 'cashed_out', 104.99);  -- just under 5%, no target
select pg_temp.bet_gain(63, 9, 'target', 105);            -- on target, exactly 5% up
select pg_temp.bet_gain(64, 9, 'target', 104.99);         -- on target, just under 5% up
do $$ begin
  assert pg_temp.prog(61, 'w_called_it', '2027-06-13 12:00') = 1, 'cashed out 5% up: called it';
  assert pg_temp.prog(61, 'm_called_it_3', '2027-06-13 12:00') = 1, 'cashed out 5% up: m_called_it_3';
  assert pg_temp.metric(61, 'called_it') = 1, 'cashed out 5% up: ladder';
  assert pg_temp.prog(62, 'w_called_it', '2027-06-13 12:00') = 0, 'cashed out 4.99% up: no';
  assert pg_temp.prog(62, 'm_called_it_3', '2027-06-13 12:00') = 0, 'cashed out 4.99% up: no m_called_it_3';
  assert pg_temp.metric(62, 'called_it') = 0, 'cashed out 4.99% up: no ladder';
  assert pg_temp.prog(63, 'w_called_it', '2027-06-13 12:00') = 1, 'target hit 5% up: called it';
  assert pg_temp.prog(64, 'w_called_it', '2027-06-13 12:00') = 0, 'target hit 4.99% up: not called it';
  assert pg_temp.metric(64, 'called_it') = 0, 'target hit 4.99% up: no ladder';
  assert pg_temp.prog(64, 'w_hit_target', '2027-06-13 12:00') = 1, 'still a target hit';
end $$;
do $$ begin
  assert pg_temp.prog(41, 'w_hit_target', '2027-06-13 12:00') = 1, 'stake 25, target 5%: counts';
  assert pg_temp.prog(41, 'm_targets_3', '2027-06-13 12:00') = 1, 'm_targets_3 at the minimum';
  assert pg_temp.prog(41, 's_targets_10', '2027-06-13 12:00') = 1, 's_targets_10 at the minimum';
  assert pg_temp.metric(41, 'targets') = 1, 'targets ladder at the minimum';
  assert pg_temp.prog(42, 'w_hit_target', '2027-06-13 12:00') = 0, 'stake 24.99: no';
  assert pg_temp.prog(42, 'm_targets_3', '2027-06-13 12:00') = 0, 'stake 24.99: no m_targets_3';
  assert pg_temp.prog(42, 's_targets_10', '2027-06-13 12:00') = 0, 'stake 24.99: no s_targets_10';
  assert pg_temp.metric(42, 'targets') = 0, 'stake 24.99: no ladder';
  assert pg_temp.prog(43, 'w_hit_target', '2027-06-13 12:00') = 0, 'target 4.9%: no';
  assert pg_temp.metric(43, 'targets') = 0, 'target 4.9%: no ladder';
  assert pg_temp.prog(44, 'w_hit_target', '2027-06-13 12:00') = 1, 'Under target 5%: a target hit';
  assert pg_temp.prog(44, 'w_called_it', '2027-06-13 12:00') = 1, 'Under target 5%: called it';
  assert pg_temp.prog(44, 'm_called_it_3', '2027-06-13 12:00') = 1, 'm_called_it_3 at the minimum';
  assert pg_temp.metric(44, 'called_it') = 1, 'called_it ladder at the minimum';
  assert pg_temp.prog(45, 'w_hit_target', '2027-06-13 12:00') = 0, 'Under target 4.9%: no target hit';
  assert pg_temp.prog(45, 'w_called_it', '2027-06-13 12:00') = 0, 'Under target 4.9%: not called it';
  assert pg_temp.metric(45, 'called_it') = 0, 'Under target 4.9%: no ladder';
  assert pg_temp.prog(46, 'w_called_it', '2027-06-13 12:00') = 0, 'Under stake 24: not called it';
  assert pg_temp.prog(46, 'm_called_it_3', '2027-06-13 12:00') = 0, 'Under stake 24: no m_called_it_3';
  assert pg_temp.prog(47, 'w_called_it', '2027-06-13 12:00') = 1, 'cashed out ahead, stake 25: called it';
  assert pg_temp.prog(48, 'w_called_it', '2027-06-13 12:00') = 0, 'cashed out ahead, stake 20: no';
end $$;

-- ---------- Selling in profit, holding 5 ----------

-- 18: buys epl at 10 and 20 (average 15); sells at 14, then at 16.
select pg_temp.trade(18, 'epl', '2027-06-01 10:00', 'buy', 10, 10);
select pg_temp.trade(18, 'epl', '2027-06-02 10:00', 'buy', 20, 10);
select pg_temp.trade(18, 'epl', '2027-06-08 10:00', 'sell', 14, 5);
do $$ begin
  assert pg_temp.prog(18, 'w_sell_profit', '2027-06-13 12:00') = 0, 'sold below the average buy price';
end $$;
select pg_temp.trade(18, 'epl', '2027-06-09 10:00', 'sell', 16, 5);
-- 19: 5 clubs held, one emptied.
insert into public.holdings (user_id, team_id, shares)
select pg_temp.u(19), id, case when league = 'brazil' then 0 else 3 end
from tm where league in ('epl', 'laliga', 'seriea', 'bundesliga', 'ligue1', 'brazil');
do $$ begin
  assert pg_temp.prog(18, 'w_sell_profit', '2027-06-13 12:00') = 1, 'sold above the average buy price';
  assert pg_temp.prog(19, 'w_hold_5', '2027-06-13 12:00') = 5, 'w_hold_5: 5 clubs held now';
end $$;
-- 40: buys 10 at 10, sells all at 12 (profit), buys 10 at 30, sells 5 at
-- 25: a loss on the shares held, though 25 is above the average of all
-- buys (20). The cost starts again once the player holds none.
select pg_temp.trade(40, 'laliga', '2027-06-07 10:00', 'buy', 10, 10);
select pg_temp.trade(40, 'laliga', '2027-06-08 10:00', 'sell', 12, 10);
select pg_temp.trade(40, 'laliga', '2027-06-09 10:00', 'buy', 30, 10);
select pg_temp.trade(40, 'laliga', '2027-06-10 10:00', 'sell', 25, 5);
do $$ begin
  assert pg_temp.prog(40, 'w_sell_profit', '2027-06-13 12:00') = 1, 'only the sell at 12 is in profit: '
    || pg_temp.prog(40, 'w_sell_profit', '2027-06-13 12:00');
end $$;
-- Selling the rest at 31 is above the 30 they cost.
select pg_temp.trade(40, 'laliga', '2027-06-11 10:00', 'sell', 31, 5);
do $$ begin
  assert pg_temp.prog(40, 'w_sell_profit', '2027-06-13 12:00') = 2, 'sell at 31 above a cost of 30';
end $$;

-- A sale counts only when it brings in 25 or more and its price is 2% or
-- more above the average cost. 49, 50, 51 and 52 each buy 10 at 10.
select pg_temp.trade(n, 'epl', '2027-06-07 10:00', 'buy', 10, 10) from generate_series(49, 52) n;
select pg_temp.trade(49, 'epl', '2027-06-08 10:00', 'sell', 10.2, 3);    -- 2%, 30.60 in: counts
select pg_temp.trade(50, 'epl', '2027-06-08 10:00', 'sell', 10.19, 5);   -- 1.9%: no
select pg_temp.trade(51, 'epl', '2027-06-08 10:00', 'sell', 12.5, 2);    -- 25.00 in: counts
select pg_temp.trade(52, 'epl', '2027-06-08 10:00', 'sell', 12.49, 2);   -- 24.98 in: no
do $$ begin
  assert pg_temp.prog(49, 'w_sell_profit', '2027-06-13 12:00') = 1, 'sold 2% above cost for 30.60';
  assert pg_temp.prog(50, 'w_sell_profit', '2027-06-13 12:00') = 0, 'sold 1.9% above cost';
  assert pg_temp.prog(51, 'w_sell_profit', '2027-06-13 12:00') = 1, 'a sale bringing in 25';
  assert pg_temp.prog(52, 'w_sell_profit', '2027-06-13 12:00') = 0, 'a sale bringing in 24.98';
end $$;

-- ---------- Week scores ----------

-- League P (Classic): 20..24 from April, 25 joined Wednesday 9 Jun.
-- League H (H2H): 20 v 21 each week.
select pg_temp.league('P', 'classic', 20);
select pg_temp.member('P', n, '2027-04-02 10:00') from generate_series(20, 24) n;
select pg_temp.member('P', 25, '2027-06-09 10:00');
select pg_temp.league('H', 'h2h', 20);
select pg_temp.member('H', n, '2027-04-02 10:00') from generate_series(20, 21) n;
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status) values
  ((select id from l where k = 'H'), public.season_start(), '2027-06-13', 1, pg_temp.u(20), pg_temp.u(21), 'pending');

do $$ begin
  assert pg_temp.prog(20, 'w_beat_avg', '2027-06-13 12:00') = 0, 'beat avg 0 before close';
  assert pg_temp.prog(20, 'w_up_3', '2027-06-13 12:00') = 0, 'up 3 0 before close';
  assert pg_temp.prog(20, 'w_h2h_win', '2027-06-13 12:00') = 0, 'h2h 0 before close';
  assert pg_temp.prog(20, 'w_top3', '2027-06-13 12:00') = 0, 'top 3 0 before close';
end $$;

-- The week to 13 Jun closes: 20 +5, 21 +1, 22 +4, 23 -2, 24 +4.5, 25 +10
-- (average 3.75).
insert into public.matchweeks (week_end, season_start, status) values ('2027-06-13', public.season_start(), 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values
  ('2027-06-13', pg_temp.u(20), 5), ('2027-06-13', pg_temp.u(21), 1), ('2027-06-13', pg_temp.u(22), 4),
  ('2027-06-13', pg_temp.u(23), -2), ('2027-06-13', pg_temp.u(24), 4.5), ('2027-06-13', pg_temp.u(25), 10);
update public.h2h_fixtures set status = 'scored', home_pct = 5, away_pct = 1, home_points = 3, away_points = 0
where week_end = '2027-06-13';

do $$ begin
  assert pg_temp.prog(20, 'w_beat_avg', '2027-06-13 12:00') = 1, '20 beats the average';
  assert pg_temp.prog(22, 'w_beat_avg', '2027-06-13 12:00') = 1, '22 beats the average';
  assert pg_temp.prog(21, 'w_beat_avg', '2027-06-13 12:00') = 0, '21 below the average';
  assert pg_temp.prog(20, 'w_up_3', '2027-06-13 12:00') = 1, '20 up 3%';
  assert pg_temp.prog(21, 'w_up_3', '2027-06-13 12:00') = 0, '21 not up 3%';
  assert pg_temp.prog(20, 'w_h2h_win', '2027-06-13 12:00') = 1, '20 won H2H';
  assert pg_temp.prog(21, 'w_h2h_win', '2027-06-13 12:00') = 0, '21 lost H2H';
  -- League P counts 20 (5), 24 (4.5), 22 (4), 21 (1), 23 (-2): 25 joined midweek.
  assert pg_temp.prog(20, 'w_top3', '2027-06-13 12:00') = 1, '20 top 3';
  assert pg_temp.prog(22, 'w_top3', '2027-06-13 12:00') = 1, '22 third';
  assert pg_temp.prog(23, 'w_top3', '2027-06-13 12:00') = 0, '23 fifth';
  -- 21 is fourth in P and second of two in H: a league needs 4 members who count.
  assert pg_temp.prog(21, 'w_top3', '2027-06-13 12:00') = 0, '21 not top 3 in a 2-member league';
  assert pg_temp.prog(25, 'w_top3', '2027-06-13 12:00') = 0, '25 not counted (joined midweek)';
  -- Not for another week.
  assert pg_temp.prog(20, 'w_up_3', '2027-06-20 12:00') = 0, 'next week not closed';
end $$;

-- The week to 20 Jun: 20 +3 and top again, and wins H2H; a void week to 27 Jun.
insert into public.matchweeks (week_end, season_start, status) values
  ('2027-06-20', public.season_start(), 'scored'), ('2027-06-27', public.season_start(), 'void');
insert into public.player_week_scores (week_end, user_id, pct) values
  ('2027-06-20', pg_temp.u(20), 3), ('2027-06-20', pg_temp.u(21), 2), ('2027-06-20', pg_temp.u(22), 3);
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status,
                                 home_pct, away_pct, home_points, away_points) values
  ((select id from l where k = 'H'), public.season_start(), '2027-06-20', 1, pg_temp.u(21), pg_temp.u(20), 'scored',
   2, 3, 0, 3),
  ((select id from l where k = 'H'), public.season_start(), '2027-06-27', 1, pg_temp.u(20), pg_temp.u(21), 'void',
   null, null, null, null);

do $$ begin
  assert pg_temp.prog(20, 'w_h2h_win', '2027-06-20 12:00') = 1, 'won as the away side';
  assert pg_temp.prog(20, 'w_up_3', '2027-06-20 12:00') = 1, 'exactly 3% counts';
  assert pg_temp.prog(20, 'w_up_3', '2027-06-27 12:00') = 0, 'void week: nothing';
  assert pg_temp.prog(20, 'w_h2h_win', '2027-06-27 12:00') = 0, 'void week: no H2H win';
  -- Player of the week: 20 both weeks (tied with 22 on 20 Jun: both).
  assert pg_temp.prog(20, 'm_potw', '2027-06-20 12:00') = 2, 'm_potw: 2 weeks in June';
  assert pg_temp.prog(22, 'm_potw', '2027-06-20 12:00') = 1, 'm_potw: a tie shares it';
  assert pg_temp.prog(25, 'm_potw', '2027-06-20 12:00') = 0, 'not counted in its joining week';
  assert pg_temp.prog(20, 's_potw_3', '2027-06-20 12:00') = 2, 's_potw_3';
  assert pg_temp.metric(20, 'potw') = 2, 'potw ladder';
  assert pg_temp.prog(20, 'm_h2h_3', '2027-06-20 12:00') = 2, 'm_h2h_3';
  assert pg_temp.prog(20, 's_h2h_10', '2027-06-20 12:00') = 2, 's_h2h_10';
  assert pg_temp.metric(20, 'h2h_wins') = 2, 'h2h_wins ladder';
  assert pg_temp.metric(21, 'h2h_wins') = 0, 'h2h_wins ladder for the loser';
end $$;

-- A week ending on the last Sunday of a month is decided on the Monday,
-- so it counts in the next month: week to Sunday 31 Oct 2027.
insert into public.matchweeks (week_end, season_start, status) values ('2027-10-31', public.season_start(), 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values
  ('2027-10-31', pg_temp.u(20), 3), ('2027-10-31', pg_temp.u(21), 2), ('2027-10-31', pg_temp.u(22), 1);
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status,
                                 home_pct, away_pct, home_points, away_points) values
  ((select id from l where k = 'H'), public.season_start(), '2027-10-31', 2, pg_temp.u(20), pg_temp.u(21), 'scored',
   3, 2, 3, 0);
do $$ begin
  assert pg_temp.prog(20, 'm_h2h_3', '2027-10-20 12:00') = 0, 'decided in November, not October';
  assert pg_temp.prog(20, 'm_h2h_3', '2027-11-01 12:00') = 1, 'counts in November';
  assert pg_temp.prog(20, 'm_potw', '2027-11-01 12:00') = 1, 'potw in November';
  assert pg_temp.prog(20, 'w_h2h_win', '2027-10-31 12:00') = 1, 'its own week';
end $$;

-- ---------- Small leagues ----------

-- Week to 4 Jul: 35 alone in S and with 36 in D; 37, 38, 39 in T.
select pg_temp.league('S', 'classic', 35);
select pg_temp.member('S', 35, '2027-04-02 10:00');
select pg_temp.league('D', 'classic', 35);
select pg_temp.member('D', n, '2027-04-02 10:00') from generate_series(35, 36) n;
select pg_temp.league('T', 'classic', 37);
select pg_temp.member('T', n, '2027-04-02 10:00') from generate_series(37, 39) n;
insert into public.matchweeks (week_end, season_start, status) values ('2027-07-04', public.season_start(), 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values
  ('2027-07-04', pg_temp.u(35), 50), ('2027-07-04', pg_temp.u(36), 1), ('2027-07-04', pg_temp.u(37), 40),
  ('2027-07-04', pg_temp.u(38), 1), ('2027-07-04', pg_temp.u(39), 0);
do $$ begin
  assert pg_temp.prog(35, 'm_potw', '2027-07-10 12:00') = 0, 'no Player of the week alone or with 2';
  assert pg_temp.metric(35, 'potw') = 0, 'no potw ladder in small leagues';
  assert pg_temp.prog(37, 'm_potw', '2027-07-10 12:00') = 1, 'Player of the week with 3 members';
  assert pg_temp.prog(37, 's_potw_3', '2027-07-10 12:00') = 1, 's_potw_3 with 3 members';
  assert pg_temp.prog(37, 'w_top3', '2027-07-04 12:00') = 0, 'no top 3 with 3 members';
  assert pg_temp.prog(35, 'w_top3', '2027-07-04 12:00') = 0, 'no top 3 alone';
  assert pg_temp.prog(36, 'w_top3', '2027-07-04 12:00') = 0, 'no top 3 with 2';
end $$;

-- ---------- Wins against your own last week ----------

-- A past-self win (no opponent) counts only in an H2H league with at least
-- 3 members who count that week. Week to Sunday 5 Sep 2027 (decided
-- Monday 6 Sep): 53 alone in H2H league H1; 54 and 55 in H2; 56, 57 and 58
-- in H3. 53, 54 and 56 each beat their own last week.
select pg_temp.league('H1', 'h2h', 53);
select pg_temp.member('H1', 53, '2027-04-02 10:00');
select pg_temp.league('H2', 'h2h', 54);
select pg_temp.member('H2', n, '2027-04-02 10:00') from generate_series(54, 55) n;
select pg_temp.league('H3', 'h2h', 56);
select pg_temp.member('H3', n, '2027-04-02 10:00') from generate_series(56, 58) n;
insert into public.matchweeks (week_end, season_start, status) values
  ('2027-09-05', public.season_start(), 'scored'), ('2027-09-12', public.season_start(), 'scored');
insert into public.player_week_scores (week_end, user_id, pct)
select '2027-09-05', pg_temp.u(n), 2 from generate_series(53, 58) n;
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status,
                                 home_pct, away_pct, home_points, away_points)
select (select id from l where k = x.k), public.season_start(), '2027-09-05', 1, pg_temp.u(x.n), null, 'scored',
       2, 1, 3, 0
from (values ('H1', 53), ('H2', 54), ('H3', 56)) x(k, n);
-- The week to 12 Sep: 55 beats 54, a real opponent in the league of 2.
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status,
                                 home_pct, away_pct, home_points, away_points) values
  ((select id from l where k = 'H2'), public.season_start(), '2027-09-12', 1, pg_temp.u(55), pg_temp.u(54), 'scored',
   3, 1, 3, 0);
do $$ begin
  assert pg_temp.prog(53, 'w_h2h_win', '2027-09-05 12:00') = 0, 'solo league: no past-self win';
  assert pg_temp.prog(54, 'w_h2h_win', '2027-09-05 12:00') = 0, 'league of 2: no past-self win';
  assert pg_temp.prog(56, 'w_h2h_win', '2027-09-05 12:00') = 1, 'league of 3: past-self win counts';
  assert pg_temp.prog(53, 'm_h2h_3', '2027-09-10 12:00') = 0, 'solo league: no m_h2h_3';
  assert pg_temp.prog(54, 'm_h2h_3', '2027-09-10 12:00') = 0, 'league of 2: no m_h2h_3';
  assert pg_temp.prog(56, 'm_h2h_3', '2027-09-10 12:00') = 1, 'league of 3: m_h2h_3';
  assert pg_temp.prog(53, 's_h2h_10', '2027-09-10 12:00') = 0, 'solo league: no s_h2h_10';
  assert pg_temp.prog(54, 's_h2h_10', '2027-09-10 12:00') = 0, 'league of 2: no s_h2h_10';
  assert pg_temp.prog(56, 's_h2h_10', '2027-09-10 12:00') = 1, 'league of 3: s_h2h_10';
  assert pg_temp.metric(53, 'h2h_wins') = 0, 'solo league: no ladder';
  assert pg_temp.metric(54, 'h2h_wins') = 0, 'league of 2: no ladder';
  assert pg_temp.metric(56, 'h2h_wins') = 1, 'league of 3: ladder';
  assert pg_temp.prog(55, 'w_h2h_win', '2027-09-12 12:00') = 1, 'league of 2: a real opponent still counts';
  assert pg_temp.metric(55, 'h2h_wins') = 1, 'league of 2: real win on the ladder';
end $$;
-- Only members who count that week: if 58 had joined H3 midweek, 56's
-- past-self win wouldn't count.
update public.league_members set joined_at = pg_temp.uk('2027-09-01 10:00')
where user_id = pg_temp.u(58) and league_id = (select id from l where k = 'H3');
do $$ begin
  assert pg_temp.prog(56, 'w_h2h_win', '2027-09-05 12:00') = 0, 'third member joined midweek: no';
  assert pg_temp.metric(56, 'h2h_wins') = 0, 'third member joined midweek: no ladder';
end $$;

-- ---------- A void week with scores ----------

-- Week to 11 Jul is void, yet has week scores and a scored H2H fixture
-- (the foreign keys allow it): the week-score codes still give 0.
insert into public.matchweeks (week_end, season_start, status) values ('2027-07-11', public.season_start(), 'void');
insert into public.player_week_scores (week_end, user_id, pct)
select '2027-07-11', pg_temp.u(n), case when n = 20 then 10 else 0 end from generate_series(20, 24) n;
insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user, status,
                                 home_pct, away_pct, home_points, away_points) values
  ((select id from l where k = 'H'), public.season_start(), '2027-07-11', 2, pg_temp.u(20), pg_temp.u(21), 'scored',
   10, 0, 3, 0);
do $$ begin
  assert pg_temp.prog(20, 'w_up_3', '2027-07-11 12:00') = 0, 'void week: no up 3%';
  assert pg_temp.prog(20, 'w_beat_avg', '2027-07-11 12:00') = 0, 'void week: no beat average';
  assert pg_temp.prog(20, 'w_top3', '2027-07-11 12:00') = 0, 'void week: no top 3';
  assert pg_temp.prog(20, 'w_h2h_win', '2027-07-11 12:00') = 0, 'void week: no H2H win';
  assert pg_temp.prog(20, 'm_potw', '2027-07-20 12:00') = 0, 'void week: no Player of the week';
end $$;
delete from public.h2h_fixtures where week_end = '2027-07-11';

-- ---------- Month up 5% (decided once the month is over) ----------

-- These depend on the real clock: "over" means before now(). November
-- 2026 is over from 1 Dec 2026 on, and "this month" is built from now().
-- So the launch moves to 1 Oct 2026 here.
update public.site_settings set value = to_jsonb('2026-10-01T00:00:00Z'::timestamptz)
where key = 'achievements_launch';
-- November 2026. 26: up 6% mid-month, finishes up 2%. 27: finishes up
-- exactly 5%. 28: one snapshot. 26 also had 500 in October.
insert into public.portfolio_snapshots (user_id, day, value) values
  (pg_temp.u(26), '2026-10-31', 500), (pg_temp.u(26), '2026-11-01', 1000), (pg_temp.u(26), '2026-11-15', 1060),
  (pg_temp.u(26), '2026-11-30', 1020),
  (pg_temp.u(27), '2026-11-01', 1000), (pg_temp.u(27), '2026-11-15', 980), (pg_temp.u(27), '2026-11-30', 1050),
  (pg_temp.u(28), '2026-11-30', 5000);
-- This month (not over): 27 up 10% so far.
insert into public.portfolio_snapshots (user_id, day, value)
select pg_temp.u(27), d, v
from (select to_date(public.ach_month(now()) || '-01', 'YYYY-MM-DD') as d0) x,
     lateral (values (x.d0, 1000), (x.d0 + 20, 1100)) s(d, v);
do $$
declare r record;
begin
  -- Last month's period: one second before this month's start.
  select * into r from public.ach_period('m_up_5', public.ach_uk_midnight('2026-12-01') - interval '1 second');
  assert r.period_key = 'M2026-11' and r.ends = public.ach_uk_midnight('2026-12-01'), 'last month period';
  assert public.achievement_progress(pg_temp.u(26), 'm_up_5', r.starts, r.ends) = 0, 'up 6% mid-month, finished up 2%';
  assert public.achievement_progress(pg_temp.u(27), 'm_up_5', r.starts, r.ends) = 1, 'finished up 5% after the month';
  assert public.achievement_progress(pg_temp.u(28), 'm_up_5', r.starts, r.ends) = 0, 'one snapshot';
  select * into r from public.ach_period('m_up_5', public.ach_uk_midnight('2026-11-01') - interval '1 second');
  assert r.period_key = 'M2026-10' and public.achievement_progress(pg_temp.u(26), 'm_up_5', r.starts, r.ends) = 0,
    'October has one snapshot';
  -- This month isn't over: nothing yet, however far up.
  select * into r from public.ach_period('m_up_5', now());
  assert public.achievement_progress(pg_temp.u(27), 'm_up_5', r.starts, r.ends) = 0, 'not before the month ends';
end $$;
update public.site_settings set value = to_jsonb('2027-03-01T12:00:00Z'::timestamptz)
where key = 'achievements_launch';

-- ---------- Value ----------

update public.profiles set coin_balance = 3999.5 where id = pg_temp.u(29);
update public.profiles set coin_balance = 4000 where id = pg_temp.u(30);
update public.profiles set coin_balance = 9999.99 where id = pg_temp.u(31);
update public.profiles set coin_balance = 10000.7 where id = pg_temp.u(32);
update public.profiles set coin_balance = 90000 where id = pg_temp.u(33);
-- 33 also holds 10,000 coins of shares (1,000 at 10).
insert into public.holdings (user_id, team_id, shares) values (pg_temp.u(33), pg_temp.t('epl'), 1000);
do $$ begin
  assert pg_temp.prog(29, 's_double_up', '2027-06-20 12:00') = 0, 'just under 4,000';
  assert pg_temp.prog(30, 's_double_up', '2027-06-20 12:00') = 1, '4,000 doubles up';
  assert pg_temp.metric(31, 'net_worth') = 9999, 'net worth floored';
  assert pg_temp.metric(32, 'net_worth') = 10000, 'net worth 10k';
  assert pg_temp.prog(32, 'ms_net_worth_10k', '2027-06-20 12:00') >= 10000, '10k level done';
  assert pg_temp.prog(32, 'ms_net_worth_100k', '2027-06-20 12:00') < 100000, '100k level not done';
  assert pg_temp.metric(33, 'net_worth') = 100000, 'net worth 100k with holdings';
  assert pg_temp.prog(33, 'ms_net_worth_100k', '2027-06-20 12:00') >= 100000, '100k level done';
end $$;

-- ---------- Season counts restart with a new season ----------

-- 34: 2 trades and a bet in May (season from 1 Apr), 1 trade on 2 Aug; a
-- target hit and a called-it in May, another target in August.
select pg_temp.trade(34, 'epl', '2027-05-03 10:00');
select pg_temp.trade(34, 'epl', '2027-05-04 10:00');
select pg_temp.bet(34, 'epl', '2027-05-05 10:00', 'down', 8, 12, '2027-05-06 10:00', 'target', 130);
select pg_temp.trade(34, 'epl', '2027-08-02 10:00');
select pg_temp.bet(34, 'epl', '2027-08-02 11:00', 'up', 12, 8, '2027-08-03 10:00', 'target', 130);
-- Kickabout win days and H2H wins are all time: 34 won on 2 May and 2 Aug.
select pg_temp.play(34, '2027-05-02', 'scouted', true, true);
select pg_temp.play(34, '2027-08-02', 'scouted', true, true);
do $$ begin
  assert pg_temp.metric(34, 'trades') = 5, 'trades this season: 5';
  assert pg_temp.metric(34, 'targets') = 2, 'targets this season: 2';
  assert pg_temp.metric(34, 'called_it') = 1, 'called it this season: 1';
  assert pg_temp.metric(34, 'kick_wins') = 2, 'kick wins: 2';
  assert pg_temp.prog(34, 's_targets_10', '2027-08-05 12:00') = 2, 's_targets_10 old season';
end $$;
update public.site_settings set value = '{"start":"2027-08-01T00:00:00Z"}'::jsonb where key = 'season';
do $$ begin
  assert pg_temp.metric(34, 'trades') = 2, 'trades restart with the new season: ' || pg_temp.metric(34, 'trades');
  assert pg_temp.metric(34, 'targets') = 1, 'targets restart';
  assert pg_temp.metric(34, 'called_it') = 0, 'called it restarts';
  assert pg_temp.metric(34, 'kick_wins') = 2, 'kick wins are all time';
  assert pg_temp.metric(20, 'h2h_wins') = 3, 'H2H wins are all time';
  assert pg_temp.metric(20, 'potw') = 3, 'potw is all time';
  assert pg_temp.prog(34, 's_targets_10', '2027-08-05 12:00') = 1, 's_targets_10 restarts';
  assert (select period_key from public.ach_period('s_targets_10', pg_temp.uk('2027-08-05 12:00'))) = 'S2027-08-01',
    'new season key';
  -- Season codes in the new season: 20's old H2H wins and POTW don't count,
  -- the October week does.
  assert pg_temp.prog(20, 's_h2h_10', '2027-11-05 12:00') = 1, 's_h2h_10 new season';
  assert pg_temp.prog(20, 's_potw_3', '2027-11-05 12:00') = 1, 's_potw_3 new season';
  assert pg_temp.prog(6, 's_all_leagues', '2027-11-05 12:00') = 0, 's_all_leagues new season';
  assert pg_temp.prog(9, 's_kick_streak_30', '2027-11-05 12:00') = 0, 's_kick_streak_30 new season';
end $$;
-- Without a season, season ladders count from the launch.
update public.site_settings set value = '{"start":""}'::jsonb where key = 'season';
do $$ begin
  assert pg_temp.metric(34, 'trades') = 5, 'no season: trades from the launch';
end $$;
-- A season start still ahead (after every fixture here): season ladders
-- read 0 and there's no season period, until it starts.
update public.site_settings set value = '{"start":"2030-01-01T00:00:00Z"}'::jsonb where key = 'season';
do $$ begin
  assert pg_temp.metric(34, 'trades') = 0, 'future season: trades 0';
  assert pg_temp.metric(34, 'targets') = 0, 'future season: targets 0';
  assert pg_temp.metric(17, 'called_it') = 0, 'future season: called it 0';
  assert pg_temp.metric(34, 'kick_wins') = 2, 'future season: all-time ladders unchanged';
  assert not exists (select 1 from public.ach_period('s_targets_10', pg_temp.uk('2029-06-01 12:00'))),
    'future season: no season period';
end $$;
update public.site_settings set value = '{"start":"2027-04-01T00:00:00Z"}'::jsonb where key = 'season';

-- ---------- Watchlist dates can't be changed ----------

-- 59 adds a club claiming last year and another claiming next year: both
-- get now. Re-dating a row (as the player, through RLS) keeps its time.
grant select on tm to authenticated;
set role authenticated;
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(59), 'role', 'authenticated')::text, true);
insert into public.watchlist (user_id, team_id, created_at) values
  (pg_temp.u(59), pg_temp.t('epl'), '2026-01-01T00:00:00Z'),
  (pg_temp.u(59), pg_temp.t('laliga'), '2030-01-01T00:00:00Z');
update public.watchlist set created_at = '2027-06-08T10:00:00Z', alert_below = 5 where user_id = pg_temp.u(59);
reset role;
select set_config('request.jwt.claims', '', true);
do $$ begin
  assert (select count(*) from public.watchlist where user_id = pg_temp.u(59)) = 2, 'both added';
  assert (select bool_and(created_at = now()) from public.watchlist where user_id = pg_temp.u(59)),
    'created_at stamped on insert and kept on update';
  assert (select bool_and(alert_below = 5) from public.watchlist where user_id = pg_temp.u(59)), 'the update went through';
  assert not has_function_privilege('authenticated', 'public.watchlist_stamp_created_at()', 'execute'),
    'trigger function not callable';
end $$;

-- ---------- Every code has a rule ----------

do $$
declare r record; v integer;
begin
  for r in select code from public.achievements order by code loop
    v := public.achievement_progress(pg_temp.u(1), r.code, '2027-03-01T12:00:00Z', 'infinity');
    assert v is not null and v >= 0, 'progress for ' || r.code;
  end loop;
end $$;

-- ---------- Players can't call these ----------

do $$
declare f text;
begin
  foreach f in array array['achievement_progress(uuid,text,timestamptz,timestamptz)', 'ach_period(text,timestamptz)',
                           'ach_ladder_metric(uuid,text)', 'ach_count(uuid,text,timestamptz,timestamptz)',
                           'ach_uk_midnight(date)', 'ach_longest_run(date[])', 'ach_week_league_ranks(date,uuid)'] loop
    assert not has_function_privilege('anon', 'public.' || f, 'execute'), 'anon cannot run ' || f;
    assert not has_function_privilege('authenticated', 'public.' || f, 'execute'), 'authenticated cannot run ' || f;
  end loop;
end $$;

rollback;
