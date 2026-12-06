-- PitchMarket achievements, part 1: the catalogue, the earned records, the
-- launch time and the weekly and monthly draws, 5 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-leagues-2.sql. Safe to run more than once. supabase-schema.sql
-- already includes it. Deploy the site first: a page from before it shows
-- an achievement's bell note as a price alert.
--
-- What changes:
--   * New table achievements: every weekly, monthly and season challenge,
--     getting-started badge, milestone level and season trophy, with its
--     tier, title, target and reward in coins. The list lives here, so it's
--     easy to change: a re-run adds new codes and updates every listed row
--     from this file. It never removes one: to retire a code, delete its
--     row (and any rows that refer to it) by hand. Anyone can read it;
--     nobody can change it from the site.
--   * New table achievements_earned: one row per player, code and period
--     ('W' + week's Sunday, 'M' + YYYY-MM, 'S' + season start, 'B' for a
--     badge, 'T' + season start for a trophy). The unique key means nothing
--     is ever paid twice. Players can read their own rows only.
--   * New private tables achievement_week_draws (each player's 3 weekly
--     challenges: one easy, one medium, one hard) and
--     achievement_month_draws (the month's 3 challenges, the same for
--     everyone). Nobody can read or write them directly.
--   * site_settings 'achievements_launch': the time this file first ran.
--     Nothing done before it counts. A re-run never changes it.
--   * Internal functions (not callable by players): achievements_launch(),
--     ach_week_end(time) (the UK Sunday that ends its week), ach_month(time)
--     ('YYYY-MM' in UK time), ach_draw_week(player, week) and
--     ach_draw_month(month), which draw a set once and then leave it alone;
--     achievement_progress(player, code, from, to), a player's progress on
--     one code, worked out from the records the game already keeps (with
--     ach_count, the counting rules, and ach_ladder_metric(player, ladder),
--     a milestone ladder's value); ach_period(code, time), a code's current
--     period key, start and end.
--   * Checking and paying: check_achievements(player) (internal) works out
--     the player's progress and pays what's newly done, once: the coins go
--     into the balance and a bell notification (new kind 'achievement') is
--     added. Players call my_achievements() (the Achievements section,
--     after a check) and check_my_achievements() (after a trade, bet or
--     game). The nightly job (backup-data.js) checks everyone active in the
--     last 8 days, each player in a short call of their own:
--     ach_draw_month_now(), then achievement_sweep_players() for the ids
--     and sweep_achievements_one(player) for each. sweep_achievements()
--     does the same in one call, for a manual run. Only the service role
--     can call these.
--   * Watchlist: a trigger stamps created_at with the time a club is added,
--     and an update keeps it, so a player can't re-date a row.
--   * Indexes for the nightly job's "active in the last 8 days" query.

begin;

-- ---------- The catalogue ----------

-- kind: weekly (with a tier), monthly, season, start (getting-started
-- badge), milestone (one row per level of a ladder; target = the level) or
-- trophy (given at the season reset, 0 coins).
-- needs_season: left out of draws until season_start() is set; the
-- week-score codes and the monthly H2H and Player of the week codes wait
-- longer, until the period holds a matchweek (see ach_draw_week and
-- ach_draw_month).
-- needs_h2h: left out of a player's weekly draw unless they're in an H2H
-- league with at least 3 members; needs_league likewise unless they're in a
-- league of any type with at least 4 (the fewest a top 3 counts in). The
-- player's stint and the members counted must be open and have started
-- before that week's Monday 00:00 (UK), as for league scoring and H2H
-- pairings.
create table if not exists public.achievements (
  code          text primary key,
  kind          text not null check (kind in ('weekly', 'monthly', 'season', 'start', 'milestone', 'trophy')),
  ladder        text,
  tier          text check (tier in ('easy', 'medium', 'hard')),
  title         text not null,
  description   text not null,
  target        integer not null default 1,
  reward        integer not null,
  needs_season  boolean not null default false,
  needs_h2h     boolean not null default false,
  needs_league  boolean not null default false,
  sort          integer not null,
  check ((kind = 'weekly') = (tier is not null)),
  check ((kind = 'milestone') = (ladder is not null))
);
-- For databases that loaded an earlier draft without it.
alter table public.achievements add column if not exists needs_league boolean not null default false;
alter table public.achievements enable row level security;
revoke all on public.achievements from anon, authenticated;
grant select on public.achievements to anon, authenticated;
drop policy if exists "achievements are publicly readable" on public.achievements;
create policy "achievements are publicly readable" on public.achievements
  for select using (true);

insert into public.achievements (code, kind, ladder, tier, title, description, target, reward, needs_season, needs_h2h, needs_league, sort) values
  -- Weekly, easy (10).
  ('w_trades_3',       'weekly', null, 'easy',   'Busy week',        'Make 3 trades this week',                                     3, 10, false, false, false, 101),
  ('w_kick_3',         'weekly', null, 'easy',   'Kickabout regular', 'Play Kickabout on 3 days this week',                         3, 10, false, false, false, 102),
  ('w_visit_4',        'weekly', null, 'easy',   'Regular visitor',  'Visit PitchMarket on 4 different days this week',             4, 10, false, false, false, 103),
  ('w_leagues_2',      'weekly', null, 'easy',   'Spread out',       'Trade clubs from 2 different leagues this week',              2, 10, false, false, false, 104),
  ('w_practice',       'weekly', null, 'easy',   'Practice makes perfect', 'Play a practice game this week',                        1, 10, false, false, false, 105),
  ('w_watch_2',        'weekly', null, 'easy',   'Scouting',         'Add 2 clubs to your watchlist this week',                     2, 10, false, false, false, 106),
  -- Weekly, medium (20).
  ('w_kick_win_3',     'weekly', null, 'medium', 'On form',          'Win Kickabout on 3 days this week',                           3, 20, false, false, false, 111),
  ('w_levels',         'weekly', null, 'medium', 'Planned trade',    'Place a trade with levels (a target and a stop) this week',   1, 20, false, false, false, 112),
  ('w_trades_8',       'weekly', null, 'medium', 'Market mover',     'Make 8 trades this week',                                     8, 20, false, false, false, 113),
  ('w_hold_5',         'weekly', null, 'medium', 'Squad depth',      'Hold 5 different clubs at once',                              5, 20, false, false, false, 114),
  ('w_sell_profit',    'weekly', null, 'medium', 'Sold high',        'Sell a club for more than you paid',                          1, 20, false, false, false, 115),
  ('w_beat_avg',       'weekly', null, 'medium', 'Above average',    'Beat the average week score of all players',                  1, 20, true,  false, false, 116),
  -- Weekly, hard (35).
  ('w_kick_7',         'weekly', null, 'hard',   'Every single day', 'Play Kickabout every day this week',                          7, 35, false, false, false, 121),
  ('w_hit_target',     'weekly', null, 'hard',   'Bang on target',   'Hit the target on a trade with levels',                       1, 35, false, false, false, 122),
  ('w_called_it',      'weekly', null, 'hard',   'Called it',        'Close an Under bet in profit',                                1, 35, false, false, false, 123),
  ('w_up_3',           'weekly', null, 'hard',   'Good week',        'Finish the week up 3% or more',                               1, 35, true,  false, false, 124),
  ('w_h2h_win',        'weekly', null, 'hard',   'Head to head',     'Win your H2H match this week',                                1, 35, true,  true, false,  125),
  ('w_top3',           'weekly', null, 'hard',   'Podium',           'Get a top 3 week score in one of your leagues',               1, 35, true,  false, true, 126),
  -- Monthly (50).
  ('m_up_5',           'monthly', null, null, 'Strong month',      'Finish the month up 5% or more',                               1, 50, true,  false, false, 201),
  ('m_trades_25',      'monthly', null, null, 'Trader of the month', 'Make 25 trades this month',                                  25, 50, false, false, false, 202),
  ('m_kick_20',        'monthly', null, null, 'Kickabout devotee', 'Play Kickabout on 20 days this month',                         20, 50, false, false, false, 203),
  ('m_targets_3',      'monthly', null, null, 'Sharpshooter',      'Hit 3 targets on trades with levels this month',               3, 50, false, false, false, 204),
  ('m_h2h_3',          'monthly', null, null, 'H2H hat-trick',     'Win 3 H2H matches this month',                                 3, 50, true,  false, false, 205),
  ('m_potw',           'monthly', null, null, 'Star player',       'Be Player of the week in any league this month',               1, 50, true,  false, false, 206),
  ('m_called_it_3',    'monthly', null, null, 'Called it three times', 'Close 3 Under bets in profit this month',                  3, 50, false, false, false, 207),
  ('m_leagues_5',      'monthly', null, null, 'Globetrotter',      'Trade clubs from 5 different leagues this month',              5, 50, false, false, false, 208),
  -- Season.
  ('s_double_up',      'season', null, null, 'Double up',          'Reach a total value of 4,000 coins this season',               1, 250, true, false, false, 301),
  ('s_all_leagues',    'season', null, null, 'Around the world',   'Trade clubs from all 9 club leagues this season',              9, 100, true, false, false, 302),
  ('s_kick_streak_30', 'season', null, null, 'Kickabout marathon', 'Play Kickabout 30 days in a row this season',                 30, 150, true, false, false, 303),
  ('s_targets_10',     'season', null, null, 'Marksman',           'Hit 10 targets on trades with levels this season',            10, 150, true, false, false, 304),
  ('s_h2h_10',         'season', null, null, 'H2H champion',       'Win 10 H2H matches this season',                              10, 150, true, false, false, 305),
  ('s_potw_3',         'season', null, null, 'Player of the season', 'Be Player of the week 3 times this season',                  3, 150, true, false, false, 306),
  -- Getting started (10 each).
  ('b_first_trade',    'start', null, null, 'First trade',          'Make your first trade',                                       1, 10, false, false, false, 401),
  ('b_first_kickabout','start', null, null, 'First Kickabout',      'Finish your first Kickabout game',                            1, 10, false, false, false, 402),
  ('b_first_levels',   'start', null, null, 'First trade with levels', 'Place your first trade with a target and a stop',          1, 10, false, false, false, 403),
  ('b_first_practice', 'start', null, null, 'First practice game',  'Start your first practice game',                              1, 10, false, false, false, 404),
  ('b_join_league',    'start', null, null, 'League player',        'Join a league',                                               1, 10, false, false, false, 405),
  ('b_join_h2h',       'start', null, null, 'Head-to-head player',  'Join an H2H league',                                          1, 10, false, false, false, 406),
  ('b_watchlist',      'start', null, null, 'Watching',             'Add a club to your watchlist',                                1, 10, false, false, false, 407),
  -- Milestones: each level is its own badge.
  ('ms_login_streak_7',   'milestone', 'login_streak', null, 'Login streak: 7 days',   'Visit the site 7 days in a row',            7,  20, false, false, false, 501),
  ('ms_login_streak_30',  'milestone', 'login_streak', null, 'Login streak: 30 days',  'Visit the site 30 days in a row',          30,  50, false, false, false, 502),
  ('ms_login_streak_100', 'milestone', 'login_streak', null, 'Login streak: 100 days', 'Visit the site 100 days in a row',        100, 100, false, false, false, 503),
  ('ms_login_streak_365', 'milestone', 'login_streak', null, 'Login streak: 365 days', 'Visit the site 365 days in a row',        365, 200, false, false, false, 504),
  ('ms_net_worth_10k',    'milestone', 'net_worth', null, 'Net worth: 10,000',         'Reach a total value of 10,000 coins',    10000,  50, false, false, false, 511),
  ('ms_net_worth_100k',   'milestone', 'net_worth', null, 'Net worth: 100,000',        'Reach a total value of 100,000 coins',  100000, 100, false, false, false, 512),
  ('ms_net_worth_1m',     'milestone', 'net_worth', null, 'Net worth: 1,000,000',      'Reach a total value of 1,000,000 coins', 1000000, 250, false, false, false, 513),
  ('ms_trades_10',        'milestone', 'trades', null, 'Trades: 10',                   'Make 10 trades in a season',              10,  20, false, false, false, 521),
  ('ms_trades_100',       'milestone', 'trades', null, 'Trades: 100',                  'Make 100 trades in a season',            100,  50, false, false, false, 522),
  ('ms_trades_1000',      'milestone', 'trades', null, 'Trades: 1,000',                'Make 1,000 trades in a season',         1000, 100, false, false, false, 523),
  ('ms_kick_wins_10',     'milestone', 'kick_wins', null, 'Kickabout wins: 10',        'Win Kickabout on 10 days',                10,  20, false, false, false, 531),
  ('ms_kick_wins_50',     'milestone', 'kick_wins', null, 'Kickabout wins: 50',        'Win Kickabout on 50 days',                50,  50, false, false, false, 532),
  ('ms_kick_wins_250',    'milestone', 'kick_wins', null, 'Kickabout wins: 250',       'Win Kickabout on 250 days',              250, 100, false, false, false, 533),
  ('ms_kick_streak_7',    'milestone', 'kick_streak', null, 'Kickabout streak: 7 days',   'Play Kickabout 7 days in a row',        7,  20, false, false, false, 541),
  ('ms_kick_streak_30',   'milestone', 'kick_streak', null, 'Kickabout streak: 30 days',  'Play Kickabout 30 days in a row',      30,  50, false, false, false, 542),
  ('ms_kick_streak_100',  'milestone', 'kick_streak', null, 'Kickabout streak: 100 days', 'Play Kickabout 100 days in a row',    100, 100, false, false, false, 543),
  ('ms_targets_1',        'milestone', 'targets', null, 'Targets hit: 1',              'Hit a target on a trade with levels in a season',   1,  20, false, false, false, 551),
  ('ms_targets_10',       'milestone', 'targets', null, 'Targets hit: 10',             'Hit 10 targets on trades with levels in a season', 10,  50, false, false, false, 552),
  ('ms_targets_50',       'milestone', 'targets', null, 'Targets hit: 50',             'Hit 50 targets on trades with levels in a season', 50, 100, false, false, false, 553),
  ('ms_called_it_1',      'milestone', 'called_it', null, 'Called it: 1',              'Close an Under bet in profit in a season',          1,  20, false, false, false, 561),
  ('ms_called_it_10',     'milestone', 'called_it', null, 'Called it: 10',             'Close 10 Under bets in profit in a season',        10,  50, false, false, false, 562),
  ('ms_called_it_50',     'milestone', 'called_it', null, 'Called it: 50',             'Close 50 Under bets in profit in a season',        50, 100, false, false, false, 563),
  ('ms_h2h_wins_1',       'milestone', 'h2h_wins', null, 'H2H wins: 1',                'Win an H2H match',                         1,  20, false, false, false, 571),
  ('ms_h2h_wins_10',      'milestone', 'h2h_wins', null, 'H2H wins: 10',               'Win 10 H2H matches',                      10,  50, false, false, false, 572),
  ('ms_h2h_wins_50',      'milestone', 'h2h_wins', null, 'H2H wins: 50',               'Win 50 H2H matches',                      50, 100, false, false, false, 573),
  ('ms_potw_1',           'milestone', 'potw', null, 'Player of the week: 1',          'Be Player of the week in a league',        1,  30, false, false, false, 581),
  ('ms_potw_5',           'milestone', 'potw', null, 'Player of the week: 5',          'Be Player of the week 5 times',            5,  75, false, false, false, 582),
  ('ms_potw_20',          'milestone', 'potw', null, 'Player of the week: 20',         'Be Player of the week 20 times',          20, 150, false, false, false, 583),
  -- Season trophies, given at the season reset (no coins: balances reset).
  ('t_top10',          'trophy', null, null, 'Top 10',             'Finish a season in the overall top 10',                        1, 0, false, false, false, 601),
  ('t_league',         'trophy', null, null, 'League winner',      'Finish a season top of a private league',                      1, 0, false, false, false, 602),
  ('t_h2h',            'trophy', null, null, 'H2H league winner',  'Finish a season top of an H2H league',                          1, 0, false, false, false, 603)
on conflict (code) do update set
  kind = excluded.kind, ladder = excluded.ladder, tier = excluded.tier,
  title = excluded.title, description = excluded.description,
  target = excluded.target, reward = excluded.reward,
  needs_season = excluded.needs_season, needs_h2h = excluded.needs_h2h,
  needs_league = excluded.needs_league,
  sort = excluded.sort;

-- ---------- What players have earned ----------

-- period_key: 'W' || week_end, 'M' || 'YYYY-MM', 'S' || season start,
-- 'B' for a badge, 'T' || season start for a trophy. The unique key is
-- what stops a second payment.
create table if not exists public.achievements_earned (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  code        text not null references public.achievements(code),
  period_key  text not null,
  reward      integer not null,
  earned_at   timestamptz not null default now(),
  unique (user_id, code, period_key)
);
alter table public.achievements_earned enable row level security;
revoke all on public.achievements_earned from anon, authenticated;
revoke all on sequence public.achievements_earned_id_seq from anon, authenticated;
grant select on public.achievements_earned to authenticated;
drop policy if exists "players read own achievements" on public.achievements_earned;
create policy "players read own achievements" on public.achievements_earned
  for select using ((select auth.uid()) = user_id);

-- ---------- The draws ----------

-- Each player's weekly set: one easy, one medium and one hard code.
create table if not exists public.achievement_week_draws (
  user_id   uuid not null references auth.users(id) on delete cascade,
  week_end  date not null,
  code      text not null references public.achievements(code),
  primary key (user_id, week_end, code)
);
alter table public.achievement_week_draws enable row level security;
revoke all on public.achievement_week_draws from anon, authenticated;

-- The month's 3 codes, the same for everyone.
create table if not exists public.achievement_month_draws (
  month  text not null,
  code   text not null references public.achievements(code),
  primary key (month, code)
);
alter table public.achievement_month_draws enable row level security;
revoke all on public.achievement_month_draws from anon, authenticated;

-- ---------- Launch time ----------

-- Set the first time this file runs; a re-run leaves it alone.
insert into public.site_settings (key, value)
values ('achievements_launch', to_jsonb(now()))
on conflict (key) do nothing;

-- When achievements went live. Nothing done before it counts. If the row
-- is missing, now (so nothing is backdated).
create or replace function public.achievements_launch()
 returns timestamptz
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select coalesce(
    (select (value #>> '{}')::timestamptz from site_settings where key = 'achievements_launch'),
    now());
$function$;

-- ---------- UK periods ----------

-- The Sunday (UK time) that ends the Monday-to-Sunday week holding p_at.
create or replace function public.ach_week_end(p_at timestamptz)
 returns date
 language sql
 stable
 set search_path = public
as $function$
  select d + (7 - extract(isodow from d)::int)
  from (select (p_at at time zone 'Europe/London')::date as d) x;
$function$;

-- The UK month holding p_at, as 'YYYY-MM'.
create or replace function public.ach_month(p_at timestamptz)
 returns text
 language sql
 stable
 set search_path = public
as $function$
  select to_char(p_at at time zone 'Europe/London', 'YYYY-MM');
$function$;

-- ---------- Drawing ----------

-- The Sunday that ends the season's first matchweek: the first Sunday at
-- least 7 days after the season start's UK date, the same rule as
-- close_matchweeks (no week before it is ever scored or H2H-paired). Null
-- before a season.
create or replace function public.ach_first_matchweek()
 returns date
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select d + (7 - extract(isodow from d)::integer) % 7
  from (select (season_start() at time zone 'Europe/London')::date + 7 as d) x;
$function$;

-- Draws a player's weekly set once: one random code per tier. Left out:
--   * the week-score codes (the weekly needs_season ones) unless the week
--     is the season's first matchweek or later, so a week that is never
--     scored (before a season, the reset week, or before a recorded start)
--     never offers them;
--   * w_h2h_win unless the player is in an H2H league with 3 or more
--     members (past-self wins count only there; see ach_count);
--   * w_top3 unless the player is in a league with 4 or more members (a
--     top 3 counts only there);
--   * w_visit_4 for hidden and admin accounts, whose visits aren't logged.
-- Leagues and members count from a stint that's open and began before the
-- week's Monday 00:00 UK. A code from the previous week is only drawn when
-- its tier has nothing else. Once drawn, the set never changes. The
-- advisory lock makes two calls at once take turns; it's only taken when
-- the set isn't there yet, so a check that finds it drawn never waits on
-- (or holds) the lock.
create or replace function public.ach_draw_week(p_user uuid, p_week_end date)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_scored boolean;
  v_h2h boolean;
  v_league boolean;
  v_visits boolean;
  v_monday timestamptz;
  v_n integer;
begin
  if p_week_end is null or extract(isodow from p_week_end) <> 7 then
    raise exception 'Weekly draw needs a Sunday, got %', p_week_end;
  end if;
  if exists (select 1 from achievement_week_draws where user_id = p_user and week_end = p_week_end) then
    return;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ach-week:' || p_user::text || ':' || p_week_end::text, 0));
  if exists (select 1 from achievement_week_draws where user_id = p_user and week_end = p_week_end) then
    return;
  end if;
  v_scored := coalesce(p_week_end >= ach_first_matchweek(), false);
  -- Leagues count from a stint that's open and began before the week's
  -- Monday 00:00 (UK), as for league scoring and H2H pairings.
  v_monday := ((p_week_end - 6) + time '00:00') at time zone 'Europe/London';
  v_league := exists (
    select 1 from league_members m
    where m.user_id = p_user and m.left_at is null and m.joined_at < v_monday
      and (select count(*) from league_members o
           where o.league_id = m.league_id and o.left_at is null and o.joined_at < v_monday) >= 4);
  v_h2h := exists (
    select 1 from league_members m join leagues l on l.id = m.league_id
    where m.user_id = p_user and l.type = 'h2h' and m.left_at is null and m.joined_at < v_monday
      and (select count(*) from league_members o
           where o.league_id = m.league_id and o.left_at is null and o.joined_at < v_monday) >= 3);
  -- log_visit records nothing for hidden and admin accounts.
  v_visits := not exists (select 1 from profiles where id = p_user and hidden_from_leaderboard)
              and not exists (select 1 from auth.users where id = p_user and email = 'pitchmarketadmin@gmail.com');

  insert into achievement_week_draws (user_id, week_end, code)
  select p_user, p_week_end, c.code
  from (
    select a.code,
           row_number() over (partition by a.tier order by (p.code is not null), random()) as rn
    from achievements a
    left join achievement_week_draws p
      on p.user_id = p_user and p.week_end = p_week_end - 7 and p.code = a.code
    where a.kind = 'weekly'
      and (v_scored or not a.needs_season)
      and (v_h2h or not a.needs_h2h)
      and (v_league or not a.needs_league)
      and (v_visits or a.code <> 'w_visit_4')
  ) c
  where c.rn = 1;

  get diagnostics v_n = row_count;
  if v_n <> 3 then
    raise exception 'Weekly draw needs one code per tier, got %', v_n;
  end if;
end;
$function$;

-- Draws the month's 3 codes once, the same for everyone. Codes that need a
-- season are left out unless the season has started by the month's end;
-- m_h2h_3 and m_potw (counted by the Monday a week is decided) also unless
-- the first matchweek is decided by then, so a month with no matchweek
-- never offers them. As for the weekly draw, the lock is only taken when
-- the month isn't drawn yet.
create or replace function public.ach_draw_month(p_month text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_next date;
  v_season boolean;
  v_scored boolean;
begin
  if p_month is null or p_month !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'Bad month %', p_month;
  end if;
  if exists (select 1 from achievement_month_draws where month = p_month) then
    return;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ach-month:' || p_month, 0));
  if exists (select 1 from achievement_month_draws where month = p_month) then
    return;
  end if;
  v_next := (to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month')::date;
  v_season := coalesce(season_start() < ach_uk_midnight(v_next), false);
  v_scored := coalesce(ach_first_matchweek() + 1 < v_next, false);
  insert into achievement_month_draws (month, code)
  select p_month, a.code
  from achievements a
  where a.kind = 'monthly' and (v_season or not a.needs_season)
    and (v_scored or a.code not in ('m_h2h_3', 'm_potw'))
  order by random()
  limit 3;
end;
$function$;

-- The month holding p_now, drawn in its own call by the nightly job before
-- it checks each player.
create or replace function public.ach_draw_month_now(p_now timestamptz default now())
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  perform ach_draw_month(ach_month(p_now));
end;
$function$;

-- ---------- Progress ----------

-- Midnight (UK) at the start of p_day.
create or replace function public.ach_uk_midnight(p_day date)
 returns timestamptz
 language sql
 stable
 set search_path = public
as $function$
  select (p_day + time '00:00') at time zone 'Europe/London';
$function$;

-- The longest run of consecutive days in p_days (0 when empty).
create or replace function public.ach_longest_run(p_days date[])
 returns integer
 language sql
 immutable
 set search_path = public
as $function$
  select coalesce(max(n), 0)::integer
  from (
    select count(*) as n
    from (select d, d - (row_number() over (order by d))::integer as g
          from (select distinct unnest(p_days) as d) x
          where d is not null) y
    group by g
  ) z;
$function$;

-- Indexes for the progress rules: a player's league stints (left ones
-- too), a league's stints, a player's week scores and H2H matches.
create index if not exists league_members_user_joined on public.league_members (user_id, joined_at);
create index if not exists league_members_league on public.league_members (league_id);
create index if not exists player_week_scores_user on public.player_week_scores (user_id, week_end);
create index if not exists h2h_fixtures_home_user on public.h2h_fixtures (home_user);
create index if not exists h2h_fixtures_away_user on public.h2h_fixtures (away_user);

-- A player's place in each of their leagues for a closed week. Only the
-- leagues where p_user counts that week (in the league from before its
-- Monday 00:00 to after its Sunday 23:59:59, UK time, as
-- league_player_of_week) are ranked, among the members who count and have
-- a week score: rank is 1 + those strictly above (ties share it), members
-- how many there are. No rows when p_user has no week score.
drop function if exists public.ach_week_league_ranks(date);
create or replace function public.ach_week_league_ranks(p_week date, p_user uuid)
 returns table(league_id bigint, rank integer, members integer)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select ml.league_id, (1 + r.above)::integer, r.members::integer
  from player_week_scores me
  join league_members ml on ml.user_id = me.user_id
    and ml.joined_at < ach_uk_midnight(p_week - 6)
    and (ml.left_at is null or ml.left_at > (p_week + time '23:59:59.999') at time zone 'Europe/London')
  cross join lateral (
    select count(*) filter (where o.pct > me.pct) as above, count(*) as members
    from league_members om
    join player_week_scores o on o.week_end = p_week and o.user_id = om.user_id
    where om.league_id = ml.league_id
      and om.joined_at < ach_uk_midnight(p_week - 6)
      and (om.left_at is null or om.left_at > (p_week + time '23:59:59.999') at time zone 'Europe/London')
  ) r
  where me.week_end = p_week and me.user_id = p_user;
$function$;

-- One counting rule for a player between p_from (included) and p_to (not
-- included). Each action counts by when it happened:
--   trades           trades rows plus bets placed
--   leagues          different teams.league traded (trades or bets placed)
--   club_leagues     the same, counting only the nine club leagues
--   play_days        UK days with a finished Kickabout game
--   win_days         UK days with a won Kickabout game
--   play_streak      the longest run of consecutive play days
--   visit_days       UK days with a signed-in visit
--   visit_streak     the longest run of consecutive visit days
--   practice         practice games started
--   watch            clubs added to the watchlist
--   league_joins     league stints begun (any type); h2h_joins: H2H only
--   levels           bets placed with a target and a stop
--   targets          bets closed on their target
--   called_it        Under bets closed in profit on the target or cashed
--                    out ahead (never a stop)
--   sell_profit      sells above the average cost of the shares held at
--                    that moment (a sell takes shares off at average cost;
--                    the cost starts again once the player holds none)
--   For targets and called_it a bet counts only with a stake of at least
--   c_min_stake and a target (if it has one) at least c_min_target_move
--   from the entry price, and for called_it a payout of at least
--   c_min_called_gain times the stake (with or without a target); for
--   sell_profit a sale counts only when it brings in at least c_min_sale and
--   its price is at least c_min_sell_gain above the average cost. Tiny or
--   near-certain bets and sales don't count.
--   h2h_wins         H2H matches won, by when the week was decided (the
--                    Monday 00:00 UK after its Sunday). A win against the
--                    player's own last week (no opponent) counts only in a
--                    league with at least 3 members who count that week
--                    (as potw), so a one- or two-player league earns none.
--   potw             weeks the player was Player of the week (rank 1, ties
--                    share it) in any league with at least 3 members who
--                    count that week (ach_week_league_ranks), likewise by
--                    when decided
--   month_up_5       1 when the period has ended (p_to is past) and its
--                    last snapshot is 5% or more above its first
-- These ignore the window: holdings (clubs held now), value (whole coins
-- of player_value), double_up (1 at 4,000 or more).
-- Week-score rules are for the week ending in p_to and give 0 until that
-- week has a scored matchweeks row: week_beat_avg (above the average week
-- score of all players), week_up_3 (3% or more), week_h2h_win (won an H2H
-- match that week, past-self wins as for h2h_wins), week_top3 (rank 3 or
-- better in one of the player's leagues with at least 4 members who count
-- that week).
create or replace function public.ach_count(p_user uuid, p_rule text, p_from timestamptz, p_to timestamptz)
 returns bigint
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  -- The minimums (see above). Change them here.
  c_min_stake constant numeric := 25;          -- coins staked on a bet
  c_min_target_move constant numeric := 0.05;  -- 5%: target's distance from the entry price
  c_min_sale constant numeric := 25;           -- coins a sale brings in
  c_min_sell_gain constant numeric := 0.02;    -- 2%: sale price above the average cost
  c_min_called_gain constant numeric := 1.05;  -- Called it: payout at least stake x 1.05
  v_week date;
  v_n bigint;
  v_team uuid;
  v_shares numeric;
  v_cost numeric;
  v_avg numeric;
  v_t record;
begin
  if p_rule = 'trades' then
    return (select count(*) from trades where user_id = p_user and created_at >= p_from and created_at < p_to)
         + (select count(*) from bets where user_id = p_user and opened_at >= p_from and opened_at < p_to);

  elsif p_rule in ('leagues', 'club_leagues') then
    select count(distinct t.league) into v_n
    from (select team_id from trades where user_id = p_user and created_at >= p_from and created_at < p_to
          union all
          select team_id from bets where user_id = p_user and opened_at >= p_from and opened_at < p_to) x
    join teams t on t.id = x.team_id
    where p_rule = 'leagues'
       or t.league in ('epl', 'laliga', 'seriea', 'bundesliga', 'ligue1', 'championship', 'portugal', 'eredivisie', 'brazil');
    return v_n;

  elsif p_rule in ('play_days', 'win_days', 'play_streak') then
    -- updated_at is when the last guess was made, i.e. when it finished.
    return (
      select case when p_rule = 'play_streak' then ach_longest_run(array_agg(day))
                  else count(distinct day) end
      from game_plays
      where user_id = p_user and finished and (won or p_rule <> 'win_days')
        and updated_at >= p_from and updated_at < p_to);

  elsif p_rule in ('visit_days', 'visit_streak') then
    return (
      select case when p_rule = 'visit_streak' then ach_longest_run(array_agg(day))
                  else count(distinct day) end
      from site_visits
      where user_id = p_user and at >= p_from and at < p_to);

  elsif p_rule = 'practice' then
    return (select count(*) from practice_games where user_id = p_user and started_at >= p_from and started_at < p_to);

  elsif p_rule = 'watch' then
    return (select count(*) from watchlist where user_id = p_user and created_at >= p_from and created_at < p_to);

  elsif p_rule in ('league_joins', 'h2h_joins') then
    return (select count(*) from league_members m join leagues l on l.id = m.league_id
            where m.user_id = p_user and m.joined_at >= p_from and m.joined_at < p_to
              and (p_rule = 'league_joins' or l.type = 'h2h'));

  elsif p_rule = 'levels' then
    return (select count(*) from bets where user_id = p_user and target is not null and stop is not null
              and opened_at >= p_from and opened_at < p_to);

  elsif p_rule = 'targets' then
    return (select count(*) from bets where user_id = p_user and closed_how = 'target'
              and stake >= c_min_stake
              and abs(target - entry_price) >= entry_price * c_min_target_move
              and closed_at >= p_from and closed_at < p_to);

  elsif p_rule = 'called_it' then
    return (select count(*) from bets where user_id = p_user and direction = 'down'
              and closed_how in ('target', 'cashed_out') and payout >= stake * c_min_called_gain
              and stake >= c_min_stake
              and (target is null or abs(target - entry_price) >= entry_price * c_min_target_move)
              and closed_at >= p_from and closed_at < p_to);

  elsif p_rule = 'sell_profit' then
    -- Replays the player's trades in each club they sold in the window.
    v_n := 0;
    for v_t in
      select t.team_id, t.side, t.qty, t.price, t.created_at
      from trades t
      where t.user_id = p_user and t.created_at < p_to
        and t.team_id in (select s.team_id from trades s
                          where s.user_id = p_user and s.side = 'sell'
                            and s.created_at >= p_from and s.created_at < p_to)
      order by t.team_id, t.created_at, (t.side = 'sell')
    loop
      if v_team is distinct from v_t.team_id then
        v_team := v_t.team_id; v_shares := 0; v_cost := 0;
      end if;
      if v_t.side = 'buy' then
        v_shares := v_shares + v_t.qty;
        v_cost := v_cost + v_t.qty * v_t.price;
      elsif v_shares > 0 then
        v_avg := v_cost / v_shares;
        if v_t.created_at >= p_from and v_t.price >= v_avg * (1 + c_min_sell_gain)
           and v_t.qty * v_t.price >= c_min_sale then
          v_n := v_n + 1;
        end if;
        v_shares := v_shares - v_t.qty;
        v_cost := v_cost - v_t.qty * v_avg;
        if v_shares <= 0 then
          v_shares := 0; v_cost := 0;
        end if;
      end if;
    end loop;
    return v_n;

  elsif p_rule = 'holdings' then
    return (select count(*) from holdings where user_id = p_user and shares > 0);

  elsif p_rule = 'value' then
    return coalesce(floor(player_value(p_user)), 0);

  elsif p_rule = 'double_up' then
    return case when coalesce(player_value(p_user), 0) >= 4000 then 1 else 0 end;

  elsif p_rule = 'h2h_wins' then
    return (select count(*) from h2h_fixtures f
            where f.status = 'scored'
              and ((f.home_user = p_user and f.home_points = 3) or (f.away_user = p_user and f.away_points = 3))
              and ach_uk_midnight(f.week_end + 1) >= p_from and ach_uk_midnight(f.week_end + 1) < p_to
              and (f.away_user is not null
                   or exists (select 1 from ach_week_league_ranks(f.week_end, p_user) r
                              where r.league_id = f.league_id and r.members >= 3)));

  elsif p_rule = 'potw' then
    -- Only weeks the player has a score for, ranking only their leagues.
    return (
      select count(*)
      from player_week_scores me
      join matchweeks w on w.week_end = me.week_end and w.status = 'scored'
      where me.user_id = p_user
        and ach_uk_midnight(me.week_end + 1) >= p_from and ach_uk_midnight(me.week_end + 1) < p_to
        and exists (select 1 from ach_week_league_ranks(me.week_end, p_user) r
                    where r.rank = 1 and r.members >= 3));

  elsif p_rule = 'month_up_5' then
    -- Decided only once the month is over.
    if p_to > now() then
      return 0;
    end if;
    return (
      select case when count(*) >= 2
                       and (array_agg(value order by day))[1] > 0
                       and (array_agg(value order by day desc))[1] >= (array_agg(value order by day))[1] * 1.05
                  then 1 else 0 end
      from portfolio_snapshots
      where user_id = p_user
        and day >= (p_from at time zone 'Europe/London')::date
        and day < (p_to at time zone 'Europe/London')::date);

  elsif p_rule in ('week_beat_avg', 'week_up_3', 'week_h2h_win', 'week_top3') then
    v_week := ach_week_end(p_to - interval '1 microsecond');
    if p_from >= p_to
       or not exists (select 1 from matchweeks where week_end = v_week and status = 'scored') then
      return 0;
    end if;
    if p_rule = 'week_h2h_win' then
      return case when exists (
        select 1 from h2h_fixtures f
        where f.week_end = v_week and f.status = 'scored'
          and ((f.home_user = p_user and f.home_points = 3) or (f.away_user = p_user and f.away_points = 3))
          and (f.away_user is not null
               or exists (select 1 from ach_week_league_ranks(v_week, p_user) r
                          where r.league_id = f.league_id and r.members >= 3)))
        then 1 else 0 end;
    end if;
    return coalesce((
      select case
        when p_rule = 'week_beat_avg' then
          me.pct > (select avg(a.pct) from player_week_scores a where a.week_end = v_week)
        when p_rule = 'week_up_3' then me.pct >= 3
        else exists (select 1 from ach_week_league_ranks(v_week, p_user) r
                     where r.rank <= 3 and r.members >= 4)
        end::integer
      from player_week_scores me
      where me.week_end = v_week and me.user_id = p_user), 0);
  end if;

  raise exception 'Unknown achievement rule %', p_rule;
end;
$function$;

-- A milestone ladder's value for a player, the same for every level:
-- all-time counts start at the launch, season counts at the later of the
-- season start and the launch. With no season they count from the launch
-- (counts the reset wipes anyway). While a recorded season start is still
-- ahead they read 0, since they count from it and nothing has happened
-- after it yet: the same as ach_period, which has no season period until
-- then. The value is the same for every level, so a check should work it
-- out once per ladder.
create or replace function public.ach_ladder_metric(p_user uuid, p_ladder text)
 returns bigint
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_launch timestamptz := achievements_launch();
  v_season timestamptz := greatest(coalesce(season_start(), achievements_launch()), achievements_launch());
begin
  if p_ladder is null or p_ladder not in ('login_streak', 'net_worth', 'trades', 'kick_wins', 'kick_streak',
                                          'targets', 'called_it', 'h2h_wins', 'potw') then
    raise exception 'Unknown milestone ladder %', p_ladder;
  end if;
  return case p_ladder
    when 'login_streak' then ach_count(p_user, 'visit_streak', v_launch, 'infinity')
    when 'net_worth'    then ach_count(p_user, 'value', v_launch, 'infinity')
    when 'trades'       then ach_count(p_user, 'trades', v_season, 'infinity')
    when 'kick_wins'    then ach_count(p_user, 'win_days', v_launch, 'infinity')
    when 'kick_streak'  then ach_count(p_user, 'play_streak', v_launch, 'infinity')
    when 'targets'      then ach_count(p_user, 'targets', v_season, 'infinity')
    when 'called_it'    then ach_count(p_user, 'called_it', v_season, 'infinity')
    when 'h2h_wins'     then ach_count(p_user, 'h2h_wins', v_launch, 'infinity')
    when 'potw'         then ach_count(p_user, 'potw', v_launch, 'infinity')
  end;
end;
$function$;

-- A player's progress on one code between p_from (already the later of
-- the period start and the launch) and p_to (the period's end); done when
-- it reaches the code's target. Milestones give their ladder's value and
-- ignore the window. Trophies (given at the season reset) give 0.
create or replace function public.achievement_progress(p_user uuid, p_code text, p_from timestamptz, p_to timestamptz)
 returns integer
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_kind text;
  v_ladder text;
  v_rule text;
begin
  select kind, ladder into v_kind, v_ladder from achievements where code = p_code;
  if not found then
    raise exception 'Unknown achievement %', p_code;
  end if;
  if v_kind = 'milestone' then
    return least(ach_ladder_metric(p_user, v_ladder), 2147483647);
  elsif v_kind = 'trophy' then
    return 0;
  end if;
  v_rule := case p_code
    when 'w_trades_3' then 'trades'         when 'w_trades_8' then 'trades'
    when 'm_trades_25' then 'trades'        when 'b_first_trade' then 'trades'
    when 'w_leagues_2' then 'leagues'       when 'm_leagues_5' then 'leagues'
    when 's_all_leagues' then 'club_leagues'
    when 'w_kick_3' then 'play_days'        when 'm_kick_20' then 'play_days'
    when 'b_first_kickabout' then 'play_days'
    when 'w_kick_win_3' then 'win_days'
    when 'w_kick_7' then 'play_streak'      when 's_kick_streak_30' then 'play_streak'
    when 'w_visit_4' then 'visit_days'
    when 'w_practice' then 'practice'       when 'b_first_practice' then 'practice'
    when 'w_watch_2' then 'watch'           when 'b_watchlist' then 'watch'
    when 'b_join_league' then 'league_joins' when 'b_join_h2h' then 'h2h_joins'
    when 'w_levels' then 'levels'           when 'b_first_levels' then 'levels'
    when 'w_hit_target' then 'targets'      when 'm_targets_3' then 'targets'
    when 's_targets_10' then 'targets'
    when 'w_called_it' then 'called_it'     when 'm_called_it_3' then 'called_it'
    when 'w_sell_profit' then 'sell_profit'
    when 'w_hold_5' then 'holdings'
    when 'm_h2h_3' then 'h2h_wins'          when 's_h2h_10' then 'h2h_wins'
    when 'm_potw' then 'potw'               when 's_potw_3' then 'potw'
    when 'm_up_5' then 'month_up_5'
    when 's_double_up' then 'double_up'
    when 'w_beat_avg' then 'week_beat_avg'  when 'w_up_3' then 'week_up_3'
    when 'w_h2h_win' then 'week_h2h_win'    when 'w_top3' then 'week_top3'
  end;
  if v_rule is null then
    raise exception 'No progress rule for %', p_code;
  end if;
  return least(ach_count(p_user, v_rule, p_from, p_to), 2147483647);
end;
$function$;

-- A code's current period at p_now: its key in achievements_earned, and
-- when it starts (the later of the period start and the launch) and ends
-- (not included). Weekly 'W' + the UK Sunday, Monday 00:00 to the next
-- Monday 00:00 (UK); monthly 'M' + 'YYYY-MM', from the 1st 00:00 (UK);
-- season 'S' + the season start's UK date, open-ended, and no row before
-- the season has started; badges and milestones 'B', from the launch,
-- open-ended. Trophies have no period here (the season reset gives them).
-- Last month's period (to settle m_up_5 once the month is over): call with
-- p_now one second before this month's start, i.e.
-- ach_uk_midnight(to_date(ach_month(now()) || '-01', 'YYYY-MM-DD')) - interval '1 second'.
create or replace function public.ach_period(p_code text, p_now timestamptz)
 returns table(period_key text, starts timestamptz, ends timestamptz)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_kind text;
  v_launch timestamptz := achievements_launch();
  v_week date;
  v_month date;
  v_season timestamptz;
begin
  select kind into v_kind from achievements where code = p_code;
  if not found then
    raise exception 'Unknown achievement %', p_code;
  end if;
  if v_kind = 'weekly' then
    v_week := ach_week_end(p_now);
    return query select 'W' || to_char(v_week, 'YYYY-MM-DD'),
                        greatest(ach_uk_midnight(v_week - 6), v_launch), ach_uk_midnight(v_week + 1);
  elsif v_kind = 'monthly' then
    v_month := to_date(ach_month(p_now) || '-01', 'YYYY-MM-DD');
    return query select 'M' || ach_month(p_now),
                        greatest(ach_uk_midnight(v_month), v_launch),
                        ach_uk_midnight((v_month + interval '1 month')::date);
  elsif v_kind = 'season' then
    v_season := season_start();
    if v_season is null or v_season > p_now then
      return;
    end if;
    return query select 'S' || to_char(v_season at time zone 'Europe/London', 'YYYY-MM-DD'),
                        greatest(v_season, v_launch), 'infinity'::timestamptz;
  elsif v_kind in ('start', 'milestone') then
    return query select 'B'::text, v_launch, 'infinity'::timestamptz;
  end if;
end;
$function$;

-- ---------- Checking and paying ----------

-- Achievement notifications: threshold is the reward, price 0, team_name
-- the title, no club.
alter table public.notifications drop constraint if exists notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
  check (kind in ('below', 'above', 'cashout', 'refund', 'bet_target', 'bet_stop', 'achievement'));

-- Records that p_user earned p_code in period p_key and pays its reward,
-- once: the unique key turns a second insert (another check at the same
-- moment, or a re-check) into nothing, and only an insert that happened
-- pays and notifies. Returns whether it paid.
create or replace function public.ach_award(p_user uuid, p_code text, p_key text)
 returns boolean
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_title text;
  v_reward integer;
  v_id bigint;
begin
  select title, reward into v_title, v_reward from achievements where code = p_code;
  if not found then
    raise exception 'Unknown achievement %', p_code;
  end if;
  insert into achievements_earned (user_id, code, period_key, reward)
  values (p_user, p_code, p_key, v_reward)
  on conflict (user_id, code, period_key) do nothing
  returning id into v_id;
  if v_id is null then
    return false;
  end if;
  update profiles set coin_balance = coin_balance + v_reward where id = p_user;
  insert into notifications (user_id, team_id, kind, threshold, price, team_name)
  values (p_user, null, 'achievement', v_reward, 0, v_title);
  return true;
end;
$function$;

-- The check behind check_achievements and my_achievements, at p_now.
-- Draws this week's and this month's sets if missing, then works out and
-- pays: this week's draw, this month's, the season codes (once a season
-- has started), the getting-started badges and the milestone levels; and
-- settles last week's draw and last month's (a week score is only known
-- once the week has closed, an action late on Sunday may come after the
-- nightly check, and m_up_5 is decided at the month's end). Codes that read
-- the present rather than a period (w_hold_5, s_double_up) are never
-- settled for a past period. Each draw, item and ladder is tried on its
-- own: one that fails is skipped with a warning and the rest go on.
-- Only last week is looked at: if the matchweeks job doesn't close a week
-- before the next one ends, that week's week-score items are never paid.
-- The month is drawn before the week, always in that order: a manual
-- sweep_achievements is one transaction, and two checks taking the two
-- draw locks in opposite orders could deadlock.
-- Returns {"earned": [{code, title, reward}], "progress": {code: n} for
-- this week, month, season and badges, "ladders": {ladder: value}}.
create or replace function public.ach_run_check(p_user uuid, p_now timestamptz)
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_week date := ach_week_end(p_now);
  v_month text := ach_month(p_now);
  v_last_week_at timestamptz := ach_uk_midnight(v_week - 6) - interval '1 second';
  v_last_month_at timestamptz := ach_uk_midnight(to_date(v_month || '-01', 'YYYY-MM-DD')) - interval '1 second';
  v_earned jsonb := '[]'::jsonb;
  v_progress jsonb := '{}'::jsonb;
  v_ladders jsonb := '{}'::jsonb;
  v_item record;
  v_level record;
  v_n bigint;
begin
  if p_user is null or not exists (select 1 from profiles where id = p_user) then
    return jsonb_build_object('earned', v_earned, 'progress', v_progress, 'ladders', v_ladders);
  end if;

  begin
    perform ach_draw_month(v_month);
  exception when others then
    raise warning 'Achievements: monthly draw failed for %: %', p_user, sqlerrm;
  end;
  begin
    perform ach_draw_week(p_user, v_week);
  exception when others then
    raise warning 'Achievements: weekly draw failed for %: %', p_user, sqlerrm;
  end;

  for v_item in
    with items as (
      select d.code, true as current, p.period_key, p.starts, p.ends
      from achievement_week_draws d cross join lateral ach_period(d.code, p_now) p
      where d.user_id = p_user and d.week_end = v_week
      union all
      select d.code, false, p.period_key, p.starts, p.ends
      from achievement_week_draws d cross join lateral ach_period(d.code, v_last_week_at) p
      where d.user_id = p_user and d.week_end = v_week - 7 and d.code not in ('w_hold_5')
      union all
      select m.code, true, p.period_key, p.starts, p.ends
      from achievement_month_draws m cross join lateral ach_period(m.code, p_now) p
      where m.month = v_month
      union all
      select m.code, false, p.period_key, p.starts, p.ends
      from achievement_month_draws m cross join lateral ach_period(m.code, v_last_month_at) p
      where m.month = ach_month(v_last_month_at)
      union all
      select a.code, true, p.period_key, p.starts, p.ends
      from achievements a cross join lateral ach_period(a.code, p_now) p
      where a.kind in ('season', 'start')
    )
    select i.code, i.current, i.period_key, i.starts, i.ends, a.title, a.reward, a.target, a.sort
    from items i join achievements a on a.code = i.code
    where not exists (select 1 from achievements_earned e
                      where e.user_id = p_user and e.code = i.code and e.period_key = i.period_key)
    order by a.sort, i.current
  loop
    begin
      v_n := achievement_progress(p_user, v_item.code, v_item.starts, v_item.ends);
      if v_item.current then
        v_progress := v_progress || jsonb_build_object(v_item.code, v_n);
      end if;
      if v_n >= v_item.target and ach_award(p_user, v_item.code, v_item.period_key) then
        v_earned := v_earned || jsonb_build_array(jsonb_build_object(
          'code', v_item.code, 'title', v_item.title, 'reward', v_item.reward));
      end if;
    exception when others then
      raise warning 'Achievements: % failed for %: %', v_item.code, p_user, sqlerrm;
    end;
  end loop;

  -- Milestones: each ladder's value once, then every level it reaches.
  for v_item in
    select ladder from achievements where kind = 'milestone' group by ladder order by min(sort)
  loop
    begin
      v_n := ach_ladder_metric(p_user, v_item.ladder);
    exception when others then
      raise warning 'Achievements: ladder % failed for %: %', v_item.ladder, p_user, sqlerrm;
      continue;
    end;
    v_ladders := v_ladders || jsonb_build_object(v_item.ladder, v_n);
    for v_level in
      select a.code, a.title, a.reward
      from achievements a
      where a.ladder = v_item.ladder and a.target <= v_n
        and not exists (select 1 from achievements_earned e
                        where e.user_id = p_user and e.code = a.code and e.period_key = 'B')
      order by a.target
    loop
      begin
        if ach_award(p_user, v_level.code, 'B') then
          v_earned := v_earned || jsonb_build_array(jsonb_build_object(
            'code', v_level.code, 'title', v_level.title, 'reward', v_level.reward));
        end if;
      exception when others then
        raise warning 'Achievements: % failed for %: %', v_level.code, p_user, sqlerrm;
      end;
    end loop;
  end loop;

  return jsonb_build_object('earned', v_earned, 'progress', v_progress, 'ladders', v_ladders);
end;
$function$;

-- Checks p_user at p_now and pays whatever is newly done (see
-- ach_run_check). Returns {"earned": [{code, title, reward}]}.
create or replace function public.check_achievements(p_user uuid, p_now timestamptz default now())
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  return jsonb_build_object('earned', ach_run_check(p_user, p_now)->'earned');
end;
$function$;

-- The signed-in player's check, for the site after a trade, bet, cash-out,
-- Kickabout play or practice start. Returns {"earned": [...]}.
create or replace function public.check_my_achievements()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Sign in required';
  end if;
  return check_achievements(v_uid);
end;
$function$;

-- The signed-in player's Achievements section, after a check:
--   earned_now  what that check just paid, [{code, title, reward}]
--   weekly      {week_end, items}: this week's draw
--   monthly     {month, ends (its last day), items}: this month's draw
--   season      {started, items}: every season code (idle before a season)
--   badges      the getting-started badges, [{code, title, description,
--               reward, earned_at}]
--   milestones  [{ladder, title, value, levels: [{code, target, reward,
--               earned_at}], next_target}] (next_target null once all are
--               earned)
--   trophies    the trophies earned, [{code, title, season_start, earned_at}]
-- Items are {code, title, description, tier, reward, progress, target,
-- done, earned_at, decided_monday}; a done item shows progress = target;
-- decided_monday marks a week-score code whose week hasn't closed yet.
create or replace function public.my_achievements()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := now();
  v_week date := ach_week_end(v_now);
  v_month text := ach_month(v_now);
  v_check jsonb;
  v_started boolean;
begin
  if v_uid is null then
    raise exception 'Sign in required';
  end if;
  v_check := ach_run_check(v_uid, v_now);
  v_started := exists (select 1 from achievements a cross join lateral ach_period(a.code, v_now) p
                       where a.kind = 'season');

  return jsonb_build_object(
    'earned_now', v_check->'earned',
    'weekly', jsonb_build_object(
      'week_end', to_char(v_week, 'YYYY-MM-DD'),
      'items', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'code', a.code, 'title', a.title, 'description', a.description, 'tier', a.tier,
                 'reward', a.reward,
                 'progress', case when e.id is not null then a.target
                                  else coalesce((v_check->'progress'->>a.code)::bigint, 0) end,
                 'target', a.target, 'done', e.id is not null, 'earned_at', e.earned_at,
                 'decided_monday', e.id is null
                                   and a.code in ('w_beat_avg', 'w_up_3', 'w_h2h_win', 'w_top3')
                                   and not exists (select 1 from matchweeks w where w.week_end = v_week))
               order by a.sort), '[]'::jsonb)
        from achievement_week_draws d
        join achievements a on a.code = d.code
        cross join lateral ach_period(a.code, v_now) p
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = p.period_key
        where d.user_id = v_uid and d.week_end = v_week)),
    'monthly', jsonb_build_object(
      'month', v_month,
      'ends', to_char(to_date(v_month || '-01', 'YYYY-MM-DD') + interval '1 month' - interval '1 day', 'YYYY-MM-DD'),
      'items', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'code', a.code, 'title', a.title, 'description', a.description, 'tier', a.tier,
                 'reward', a.reward,
                 'progress', case when e.id is not null then a.target
                                  else coalesce((v_check->'progress'->>a.code)::bigint, 0) end,
                 'target', a.target, 'done', e.id is not null, 'earned_at', e.earned_at,
                 'decided_monday', false)
               order by a.sort), '[]'::jsonb)
        from achievement_month_draws m
        join achievements a on a.code = m.code
        cross join lateral ach_period(a.code, v_now) p
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = p.period_key
        where m.month = v_month)),
    'season', jsonb_build_object(
      'started', v_started,
      'items', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'code', a.code, 'title', a.title, 'description', a.description, 'tier', a.tier,
                 'reward', a.reward,
                 'progress', case when e.id is not null then a.target
                                  else coalesce((v_check->'progress'->>a.code)::bigint, 0) end,
                 'target', a.target, 'done', e.id is not null, 'earned_at', e.earned_at,
                 'decided_monday', false)
               order by a.sort), '[]'::jsonb)
        from achievements a
        left join lateral ach_period(a.code, v_now) p on true
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = p.period_key
        where a.kind = 'season')),
    'badges', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'code', a.code, 'title', a.title, 'description', a.description, 'reward', a.reward,
               'earned_at', e.earned_at)
             order by a.sort), '[]'::jsonb)
      from achievements a
      left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = 'B'
      where a.kind = 'start'),
    'milestones', (
      select coalesce(jsonb_agg(x.j order by x.sort), '[]'::jsonb)
      from (
        select min(a.sort) as sort,
               jsonb_build_object(
                 'ladder', a.ladder,
                 'title', split_part(min(a.title), ':', 1),
                 'value', coalesce((v_check->'ladders'->>a.ladder)::bigint, 0),
                 'levels', jsonb_agg(jsonb_build_object(
                             'code', a.code, 'target', a.target, 'reward', a.reward, 'earned_at', e.earned_at)
                           order by a.target),
                 'next_target', min(a.target) filter (where e.id is null)) as j
        from achievements a
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = 'B'
        where a.kind = 'milestone'
        group by a.ladder
      ) x),
    'trophies', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'code', a.code, 'title', a.title, 'season_start', substr(e.period_key, 2),
               'earned_at', e.earned_at)
             order by e.period_key desc, a.sort), '[]'::jsonb)
      from achievements_earned e
      join achievements a on a.code = e.code
      where e.user_id = v_uid and a.kind = 'trophy'));
end;
$function$;

-- ---------- The nightly check ----------

-- For the "active in the last 8 days" query below: everyone's recent
-- visits, trades, bets and Kickabout games, by time.
create index if not exists site_visits_at on public.site_visits (at);
create index if not exists trades_created on public.trades (created_at);
create index if not exists bets_opened on public.bets (opened_at);
create index if not exists game_plays_updated on public.game_plays (updated_at);

-- The players the nightly check looks at: everyone active in the 8 days to
-- p_now (a visit, trade, bet or Kickabout game), as an array (an RPC's set
-- of rows would be cut off at the API's row limit).
create or replace function public.achievement_sweep_players(p_now timestamptz default now())
 returns uuid[]
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select coalesce(array_agg(x.user_id order by x.user_id), '{}')
  from (select user_id from site_visits where at >= p_now - interval '8 days' and at <= p_now and user_id is not null
        union
        select user_id from trades where created_at >= p_now - interval '8 days' and created_at <= p_now
        union
        select user_id from bets where opened_at >= p_now - interval '8 days' and opened_at <= p_now
        union
        select user_id from game_plays where updated_at >= p_now - interval '8 days' and updated_at <= p_now) x
  where exists (select 1 from profiles p where p.id = x.user_id);
$function$;

-- Checks one player for the nightly job and returns how many items were
-- earned. A failure is a warning and returns 0. backup-data.js calls it
-- once per player, each its own short transaction, so no player's locks
-- (their draw, their balance row) are held while the others are checked.
create or replace function public.sweep_achievements_one(p_user uuid, p_now timestamptz default now())
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  return coalesce(jsonb_array_length(check_achievements(p_user, p_now)->'earned'), 0);
exception when others then
  raise warning 'Achievements: check failed for %: %', p_user, sqlerrm;
  return 0;
end;
$function$;

-- The whole nightly check in one call, for a manual run in the SQL Editor:
-- the month's draw, then every active player. It's one transaction, so
-- each player's locks are held until it ends; the nightly job uses the
-- three functions above instead. Returns how many items were earned.
create or replace function public.sweep_achievements(p_now timestamptz default now())
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid;
  v_n integer := 0;
begin
  begin
    perform ach_draw_month_now(p_now);
  exception when others then
    raise warning 'Achievements: monthly draw failed: %', sqlerrm;
  end;
  foreach v_user in array achievement_sweep_players(p_now) loop
    v_n := v_n + sweep_achievements_one(v_user, p_now);
  end loop;
  return v_n;
end;
$function$;

-- ---------- Watchlist dates ----------

-- created_at is when the club was added (w_watch_2 and b_watchlist count
-- by it): stamped on insert, kept on update, whatever the player sends.
create or replace function public.watchlist_stamp_created_at()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if tg_op = 'INSERT' then
    new.created_at := now();
  else
    new.created_at := old.created_at;
  end if;
  return new;
end;
$function$;

drop trigger if exists watchlist_stamp_created_at on public.watchlist;
create trigger watchlist_stamp_created_at
  before insert or update on public.watchlist
  for each row execute function public.watchlist_stamp_created_at();

-- ---------- Who can call what ----------

revoke execute on function public.achievements_launch() from public, anon, authenticated;
revoke execute on function public.ach_week_end(timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_month(timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_draw_week(uuid, date) from public, anon, authenticated;
revoke execute on function public.ach_draw_month(text) from public, anon, authenticated;
revoke execute on function public.ach_first_matchweek() from public, anon, authenticated;
revoke execute on function public.ach_draw_month_now(timestamptz) from public, anon, authenticated;
revoke execute on function public.achievement_sweep_players(timestamptz) from public, anon, authenticated;
revoke execute on function public.sweep_achievements_one(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.watchlist_stamp_created_at() from public, anon, authenticated;
revoke execute on function public.ach_uk_midnight(date) from public, anon, authenticated;
revoke execute on function public.ach_longest_run(date[]) from public, anon, authenticated;
revoke execute on function public.ach_week_league_ranks(date, uuid) from public, anon, authenticated;
revoke execute on function public.ach_count(uuid, text, timestamptz, timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_ladder_metric(uuid, text) from public, anon, authenticated;
revoke execute on function public.achievement_progress(uuid, text, timestamptz, timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_period(text, timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_award(uuid, text, text) from public, anon, authenticated;
revoke execute on function public.ach_run_check(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.check_achievements(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.sweep_achievements(timestamptz) from public, anon, authenticated;
grant execute on function public.sweep_achievements(timestamptz) to service_role;
grant execute on function public.ach_draw_month_now(timestamptz) to service_role;
grant execute on function public.achievement_sweep_players(timestamptz) to service_role;
grant execute on function public.sweep_achievements_one(uuid, timestamptz) to service_role;
revoke execute on function public.check_my_achievements() from public, anon;
revoke execute on function public.my_achievements() from public, anon;
grant execute on function public.check_my_achievements() to authenticated;
grant execute on function public.my_achievements() to authenticated;

commit;
