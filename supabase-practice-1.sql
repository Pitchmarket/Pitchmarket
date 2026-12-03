-- PitchMarket practice games, part 1: the database limits, 3 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run).
-- Safe to run more than once. supabase-schema.sql already includes it.
--
-- Practice games are pretend-coin mini-seasons generated in the browser.
-- The database only counts how many a player has started this UK week
-- (Monday 00:00 to Sunday 23:59, Europe/London): free 1, pro 5,
-- ultimate 10 (by user_tier). It never touches real coins, holdings, bets
-- or the leaderboard.
--
-- What changes:
--   * New table practice_games: one row per game started. No one can read
--     or change it directly; it goes through the functions below.
--   * practice_limit(tier): games per week for a plan.
--   * my_practice(): {limit, used, left, resets} for the signed-in
--     player; resets is the date of the next UK Monday.
--   * start_practice(): records a game if one is left and returns
--     {ok: true, left}; otherwise {ok: false, left: 0, resets}. Locks the
--     player's profile row, so two starts at once can't both pass.
--   * Both functions: signed-in players only.

begin;

-- ---------- Practice games ----------

create table if not exists public.practice_games (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  started_at  timestamptz not null default now()
);
create index if not exists practice_games_user_started on public.practice_games (user_id, started_at);
alter table public.practice_games enable row level security;
revoke all on public.practice_games from anon, authenticated;
revoke all on sequence public.practice_games_id_seq from anon, authenticated;

-- Games per UK week for a plan.
create or replace function public.practice_limit(p_tier text)
 returns integer
 language sql
 immutable
 set search_path = public
as $function$
  select case p_tier when 'ultimate' then 10 when 'pro' then 5 else 1 end;
$function$;

-- The signed-in player's practice allowance this UK week.
create or replace function public.my_practice()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_week_start timestamptz;
  v_limit integer;
  v_used integer;
begin
  if v_user is null then
    raise exception 'Sign in required';
  end if;
  v_week_start := date_trunc('week', now() at time zone 'Europe/London') at time zone 'Europe/London';
  v_limit := practice_limit(user_tier(v_user));
  select count(*) into v_used from practice_games
  where user_id = v_user and started_at >= v_week_start;
  return jsonb_build_object(
    'limit', v_limit,
    'used', v_used,
    'left', greatest(v_limit - v_used, 0),
    'resets', to_char((date_trunc('week', now() at time zone 'Europe/London') + interval '7 days')::date, 'YYYY-MM-DD')
  );
end;
$function$;

-- Record the start of a practice game if the player has one left this week.
create or replace function public.start_practice()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_week_start timestamptz;
  v_limit integer;
  v_used integer;
begin
  if v_user is null then
    raise exception 'Sign in required';
  end if;
  -- The player's lock: two starts at once take turns.
  perform 1 from profiles where id = v_user for update;
  v_week_start := date_trunc('week', now() at time zone 'Europe/London') at time zone 'Europe/London';
  v_limit := practice_limit(user_tier(v_user));
  select count(*) into v_used from practice_games
  where user_id = v_user and started_at >= v_week_start;
  if v_used >= v_limit then
    return jsonb_build_object(
      'ok', false,
      'left', 0,
      'resets', to_char((date_trunc('week', now() at time zone 'Europe/London') + interval '7 days')::date, 'YYYY-MM-DD')
    );
  end if;
  insert into practice_games (user_id) values (v_user);
  return jsonb_build_object('ok', true, 'left', v_limit - v_used - 1);
end;
$function$;

revoke execute on function public.practice_limit(text) from public, anon, authenticated;
revoke execute on function public.my_practice() from public, anon;
revoke execute on function public.start_practice() from public, anon;
grant execute on function public.my_practice() to authenticated;
grant execute on function public.start_practice() to authenticated;

commit;
