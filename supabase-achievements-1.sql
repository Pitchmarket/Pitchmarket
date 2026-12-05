-- PitchMarket achievements, part 1: the catalogue, the earned records, the
-- launch time and the weekly and monthly draws, 5 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-practice-1.sql. Safe to run more than once. supabase-schema.sql
-- already includes it.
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
--     ach_draw_month(month), which draw a set once and then leave it alone.

begin;

-- ---------- The catalogue ----------

-- kind: weekly (with a tier), monthly, season, start (getting-started
-- badge), milestone (one row per level of a ladder; target = the level) or
-- trophy (given at the season reset, 0 coins).
-- needs_season: left out of draws until season_start() is set.
-- needs_h2h: left out of a player's weekly draw unless they're in an H2H
-- league; needs_league likewise unless they're in any league. Either way the
-- stint must be open and have started before that week's Monday 00:00 (UK),
-- as for league scoring and H2H pairings.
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
  ('m_up_5',           'monthly', null, null, 'Strong month',      'Finish the month up 5% or more',                               1, 50, false, false, false, 201),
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

-- Draws a player's weekly set once: one random code per tier. Codes that
-- need a season are left out before one exists, the H2H code unless the
-- player has an H2H stint, and the league code unless they have any league
-- stint (open, and begun before the week's Monday 00:00 UK). A code from the previous week is
-- only drawn when its tier has nothing else. Once drawn, the set never
-- changes. The advisory lock makes two calls at once take turns.
create or replace function public.ach_draw_week(p_user uuid, p_week_end date)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_season boolean;
  v_h2h boolean;
  v_league boolean;
  v_monday timestamptz;
  v_n integer;
begin
  if p_week_end is null or extract(isodow from p_week_end) <> 7 then
    raise exception 'Weekly draw needs a Sunday, got %', p_week_end;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ach-week:' || p_user::text || ':' || p_week_end::text, 0));
  if exists (select 1 from achievement_week_draws where user_id = p_user and week_end = p_week_end) then
    return;
  end if;
  v_season := season_start() is not null;
  -- Leagues count from a stint that's open and began before the week's
  -- Monday 00:00 (UK), as for league scoring and H2H pairings.
  v_monday := ((p_week_end - 6) + time '00:00') at time zone 'Europe/London';
  v_league := exists (
    select 1 from league_members m
    where m.user_id = p_user and m.left_at is null and m.joined_at < v_monday);
  v_h2h := exists (
    select 1 from league_members m join leagues l on l.id = m.league_id
    where m.user_id = p_user and l.type = 'h2h' and m.left_at is null and m.joined_at < v_monday);

  insert into achievement_week_draws (user_id, week_end, code)
  select p_user, p_week_end, c.code
  from (
    select a.code,
           row_number() over (partition by a.tier order by (p.code is not null), random()) as rn
    from achievements a
    left join achievement_week_draws p
      on p.user_id = p_user and p.week_end = p_week_end - 7 and p.code = a.code
    where a.kind = 'weekly'
      and (v_season or not a.needs_season)
      and (v_h2h or not a.needs_h2h)
      and (v_league or not a.needs_league)
  ) c
  where c.rn = 1;

  get diagnostics v_n = row_count;
  if v_n <> 3 then
    raise exception 'Weekly draw needs one code per tier, got %', v_n;
  end if;
end;
$function$;

-- Draws the month's 3 codes once, the same for everyone. Codes that need a
-- season are left out before one exists.
create or replace function public.ach_draw_month(p_month text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_season boolean;
begin
  if p_month is null or p_month !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'Bad month %', p_month;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ach-month:' || p_month, 0));
  if exists (select 1 from achievement_month_draws where month = p_month) then
    return;
  end if;
  v_season := season_start() is not null;
  insert into achievement_month_draws (month, code)
  select p_month, a.code
  from achievements a
  where a.kind = 'monthly' and (v_season or not a.needs_season)
  order by random()
  limit 3;
end;
$function$;

-- ---------- Who can call what ----------

revoke execute on function public.achievements_launch() from public, anon, authenticated;
revoke execute on function public.ach_week_end(timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_month(timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_draw_week(uuid, date) from public, anon, authenticated;
revoke execute on function public.ach_draw_month(text) from public, anon, authenticated;

commit;
