-- PitchMarket fair league scores, 7 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-chat-1.sql. Safe to run more than once. Works with or without
-- supabase-achievements-1.sql. supabase-schema.sql already includes it.
--
-- What changes:
--   * Kickabout pays 5 Fan Coins a win instead of 25 (still once per game
--     per day, so at most 20 a day). Coins already paid stay.
--   * Bonus coins are Kickabout wins and achievement rewards. League
--     results no longer count them as gains; the overall leaderboard still
--     does.
--   * Weekly scores: pct = (week-end value - bonus earned that week) /
--     week-start value - 1. A trigger on player_week_scores sets it when a
--     week closes, so close_matchweeks is unchanged, and running
--     supabase-leagues-2.sql or supabase-chat-1.sql again keeps it. Weeks
--     already scored are not recalculated.
--   * portfolio_snapshots gets taken_at, the time each value was read, so
--     each bonus coin is placed by its own time. A coin paid while the
--     snapshot is being taken can move to the next or previous week, but is
--     never counted twice (for snapshots saved before this, a coin in an
--     unclear span is left out of both weeks).
--   * The Classic table: pct = (value - bonus earned since joining) /
--     join value - 1. Same columns, order and access as before.
--   * bonus_coins(user, from, to) is internal; players can't call it.

begin;

-- Make a guess (a player's Wikidata ID, or for Ball Knowledge the chosen
-- option, 0 to 3). Pays 5 Fan Coins for a win, once per game per day, so
-- at most 20 a day (four games).
create or replace function public.kickabout_guess(p_game text, p_player_id text)
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_day date := kickabout_day();
  v_puzzle daily_puzzles;
  v_play game_plays;
  v_count integer;
  v_won boolean := false;
  v_done boolean := false;
  v_state jsonb;
begin
  if auth.uid() is null then raise exception 'Sign in to play.'; end if;
  if p_game not in ('scouted', 'journeyman', 'linkup', 'ballknowledge') then raise exception 'Unknown game'; end if;
  if p_game = 'ballknowledge' then
    if p_player_id is null or p_player_id !~ '^[0-3]$' then raise exception 'Pick one of the four answers.'; end if;
  elsif not exists (select 1 from players where id = p_player_id) then
    raise exception 'Pick a player from the list.';
  end if;

  v_puzzle := daily_puzzle(p_game);
  insert into game_plays (user_id, day, game) values (auth.uid(), v_day, p_game) on conflict do nothing;
  -- Locked, so two guesses sent at once are handled one after the other.
  select * into v_play from game_plays where user_id = auth.uid() and day = v_day and game = p_game for update;

  if v_play.finished then raise exception 'You''ve finished today''s game. A new one starts at midnight UK time.'; end if;
  if p_game <> 'ballknowledge' and p_player_id = any(v_play.guesses) then raise exception 'You''ve already guessed that player.'; end if;
  if p_game = 'linkup' and p_player_id = v_puzzle.player_id then raise exception 'That''s the player you start from.'; end if;
  -- Refused without using a go: someone no longer in any squad, whose
  -- teammates we can't check.
  if p_game = 'linkup' and p_player_id <> v_puzzle.player2_id
     and not exists (select 1 from players where id = p_player_id and active) then
    raise exception 'That player isn''t in a squad in our leagues any more, so Link-Up can''t check their teammates. Try someone else.';
  end if;

  update game_plays set guesses = guesses || p_player_id, updated_at = now()
  where user_id = auth.uid() and day = v_day and game = p_game;
  v_count := coalesce(array_length(v_play.guesses, 1), 0) + 1;

  if p_game = 'scouted' then
    v_won := p_player_id = v_puzzle.player_id;
    v_done := v_won or v_count >= 10;
  elsif p_game = 'journeyman' then
    v_won := p_player_id = v_puzzle.player_id;
    v_done := v_won or v_count >= (select count(*) from player_careers where player_id = v_puzzle.player_id);
  elsif p_game = 'linkup' then
    -- Won once the last player in the chain was a teammate of the target
    -- (or the target was guessed as the final link).
    v_state := kickabout_state(p_game);
    select coalesce(bool_or(e->>'target' = 'true'), false) into v_won
    from jsonb_array_elements(v_state->'chain') e;
    if not v_won then
      v_won := teammate_club(coalesce(v_state->'chain'->-1->>'id', v_puzzle.player_id), v_puzzle.player2_id) is not null;
    end if;
    v_done := v_won or v_count >= 6;
  else -- ballknowledge
    v_done := v_count >= 4;
    if v_done then
      v_won := (select count(*) from unnest(v_play.guesses || p_player_id) with ordinality u(c, n)
                where u.c::int = (v_puzzle.data->'questions'->(u.n::int - 1)->>'answer')::int) >= 3;
    end if;
  end if;

  update game_plays set won = v_won, finished = v_done, coins = case when v_won then 5 else 0 end
  where user_id = auth.uid() and day = v_day and game = p_game;
  if v_won then
    update profiles set coin_balance = coin_balance + 5 where id = auth.uid();
  end if;
  return kickabout_state(p_game);
end;
$function$;

-- A league's Classic table: current members ranked by % gained since they
-- joined (this season); ties share a rank. Empty until the season has
-- started (as league_detail's season_started). Bonus coins (Kickabout and
-- achievements, see bonus_coins) earned since the join don't count as a
-- gain: pct = (value - bonus since the join) / join value - 1. The join is
-- the stint league_season_join_value uses: its join time, or the season
-- start for a stint already running then (its value is 2000). Bonus coins
-- from before the join are already in the join value, so they stay.
create or replace function public.league_classic_table(p_league bigint)
 returns table(rank integer, member_id bigint, display_name text, tier text, pct numeric)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
  v_start timestamptz := season_start();
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  if not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null) then
    raise exception 'You''re not in this league.';
  end if;
  if v_start is null or v_start > now() then return; end if;
  return query
  select (rank() over (order by x.pct desc))::integer, x.id, x.display_name, x.tier, x.pct
  from (
    select m.id, coalesce(p.display_name, 'Trader') as display_name, user_tier(m.user_id) as tier,
           case when coalesce(j.v, 0) = 0 then 0::numeric
                else round(((coalesce(player_value(m.user_id), 0)
                             - bonus_coins(m.user_id, s.since, 'infinity')) / j.v - 1) * 100, 2) end as pct
    from league_members m
    left join profiles p on p.id = m.user_id
    cross join lateral (select league_season_join_value(p_league, m.user_id, v_start) as v) j
    -- When that join value was taken: the same stint as
    -- league_season_join_value picks (same filter and order).
    cross join lateral (
      select greatest(f.joined_at, v_start) as since
      from league_members f
      where f.league_id = p_league and f.user_id = m.user_id
        and (f.left_at is null or f.left_at > v_start)
      order by f.joined_at, f.id
      limit 1) s
    where m.league_id = p_league and m.left_at is null
  ) x
  order by x.pct desc, x.display_name, x.id;
end;
$function$;

-- =====================================================================
-- Fair league scores (supabase-fair-1.sql): weekly scores and the Classic
-- table leave out bonus coins (Kickabout wins and achievement rewards), so
-- only trading moves a player up a league. The overall leaderboard still
-- counts them. Kickabout's 5-coin payout is in kickabout_guess and the
-- Classic % in league_classic_table, above.
-- =====================================================================

-- ---------- When each snapshot was taken ----------

-- The time each snapshot's value was read, so a bonus coin can be placed
-- before or after it. A coin paid while a snapshot is being taken can move
-- to the next or previous week, but is never counted twice. Set on insert (the default) and again each
-- time take_portfolio_snapshots re-reads the same trading day (the trigger
-- below; an update that sets taken_at itself keeps that). Snapshots saved
-- before this column existed have none.
alter table public.portfolio_snapshots add column if not exists taken_at timestamptz;
alter table public.portfolio_snapshots alter column taken_at set default now();

create or replace function public.portfolio_snapshot_taken_at()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if new.taken_at is not distinct from old.taken_at then
    new.taken_at := now();
  end if;
  return new;
end;
$function$;

drop trigger if exists portfolio_snapshot_taken_at on public.portfolio_snapshots;
create trigger portfolio_snapshot_taken_at
  before update on public.portfolio_snapshots
  for each row execute function public.portfolio_snapshot_taken_at();

-- ---------- Bonus coins ----------

-- The window rule. take_portfolio_snapshots reads each player's value
-- (coins, holdings, open bets) at the moment it runs and stamps it with
-- the UK date 6 hours earlier, so the snapshot for day D is read some time
-- from D 06:00 to D+1 06:00 UK. The nightly job (backup-data.js, ~03:23
-- UTC) reads Sunday's snapshot early on Monday, closes the week straight
-- after, and only then runs the achievement check. So a snapshot holds
-- every coin paid before it was read, and none paid after: a Kickabout win
-- at 01:00 on Monday (Monday's Kickabout day) is in Sunday's snapshot, and
-- the reward the nightly check pays at 03:25 is in the next one. A
-- Kickabout day therefore doesn't map onto a snapshot day, so a win is
-- placed by game_plays.updated_at (the time of the winning guess; a
-- finished game takes no more guesses) and a reward by
-- achievements_earned.earned_at.
-- A bonus counts in week W when it landed after the week-start snapshot
-- (day W-7) was read and no later than the week-end snapshot (day W) was
-- read: the window (start taken_at, end taken_at]. Consecutive weeks share
-- the snapshot between them, so each coin falls in at most one week (a coin
-- paid while the snapshot is being taken can move to the next or previous
-- week, but is never counted twice). A
-- snapshot with no taken_at (saved before it was recorded) is treated as
-- read as late as it could have been for a start (D+1 06:00 UK) and as
-- early as it could have been for an end (D 06:00 UK): a coin in that
-- uncertain span is left out of both weeks, never counted twice.
-- This returns the bonus coins p_user was paid in (p_from, p_to]. Before
-- supabase-achievements-1.sql (no achievements_earned), Kickabout only.
create or replace function public.bonus_coins(p_user uuid, p_from timestamptz, p_to timestamptz)
 returns numeric
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_kickabout numeric;
  v_achievements numeric := 0;
begin
  select coalesce(sum(coins), 0) into v_kickabout
  from game_plays
  where user_id = p_user and coins <> 0 and updated_at > p_from and updated_at <= p_to;
  if to_regclass('public.achievements_earned') is not null then
    execute 'select coalesce(sum(reward), 0) from achievements_earned
             where user_id = $1 and earned_at > $2 and earned_at <= $3'
      into v_achievements using p_user, p_from, p_to;
  end if;
  return v_kickabout + v_achievements;
end;
$function$;

-- ---------- Weekly scores ----------

-- Sets each new week score from the same two snapshots close_matchweeks
-- uses (the week's Sunday and the Sunday before), with the week's bonus
-- coins taken off the end value: pct = (end - bonus) / start - 1, with
-- close_matchweeks' rounding, clamp and zero-start rule. A trigger rather
-- than a change to close_matchweeks, so running supabase-leagues-2.sql or
-- supabase-chat-1.sql again (each redefines it) keeps fair scores. A row
-- without both snapshots keeps the pct it was given. Saved scores are
-- never recalculated.
create or replace function public.player_week_scores_fair()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_start portfolio_snapshots;
  v_end portfolio_snapshots;
  v_bonus numeric;
begin
  select * into v_start from portfolio_snapshots where user_id = new.user_id and day = new.week_end - 7;
  if not found then return new; end if;
  select * into v_end from portfolio_snapshots where user_id = new.user_id and day = new.week_end;
  if not found then return new; end if;
  v_bonus := bonus_coins(new.user_id,
    coalesce(v_start.taken_at, ((v_start.day + 1) + time '06:00') at time zone 'Europe/London'),
    coalesce(v_end.taken_at, (v_end.day + time '06:00') at time zone 'Europe/London'));
  new.pct := case when v_start.value = 0 then 0
                  else least(greatest(round(((v_end.value - v_bonus) / v_start.value - 1) * 100, 2),
                                      -99999999.99), 99999999.99)
             end;
  return new;
end;
$function$;

drop trigger if exists player_week_scores_fair on public.player_week_scores;
create trigger player_week_scores_fair
  before insert on public.player_week_scores
  for each row execute function public.player_week_scores_fair();

-- ---------- Who can call what ----------

revoke execute on function public.portfolio_snapshot_taken_at() from public, anon, authenticated;
revoke execute on function public.bonus_coins(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke execute on function public.player_week_scores_fair() from public, anon, authenticated;
revoke execute on function public.league_classic_table(bigint) from public, anon;
grant execute on function public.league_classic_table(bigint) to authenticated;

commit;
