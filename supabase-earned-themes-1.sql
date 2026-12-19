-- PitchMarket earned themes, 19 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-fair-1.sql. Safe to run more than once. supabase-schema.sql
-- already includes it.
--
-- What changes:
--   * The Gold theme is earned: finish a week in the top 10% of all players'
--     week scores (the same fair, trading-only score leagues use), with a
--     score above 0. With few players the top 10% is at least the week's
--     best player. Ties share a place.
--   * Hidden accounts (the organiser's) are left out of the count, but can
--     still earn Gold against everyone else.
--   * Weeks already scored count, so players who qualified before this
--     file ran get Gold the next time they open the site.
--   * Once earned, Gold stays, including across season resets.
--   * New private table earned_themes, and my_earned_themes(), which the
--     site calls to unlock the theme. Until this runs, Gold stays free for
--     everyone, as before.

begin;

create table if not exists public.earned_themes (
  user_id    uuid not null references auth.users(id) on delete cascade,
  theme      text not null check (theme in ('gold')),
  week_end   date not null,            -- the week that earned it
  earned_at  timestamptz not null default now(),
  primary key (user_id, theme)
);
alter table public.earned_themes enable row level security;
-- No policies: only my_earned_themes() reads or writes it.
revoke all on public.earned_themes from anon, authenticated;

-- Fast lookups of one week's scores, best first.
create index if not exists player_week_scores_week_pct on public.player_week_scores (week_end, pct desc);

-- A player's place in each of the given weeks (all their weeks when p_weeks
-- is null), among visible players. rank: 1 + those strictly above (ties
-- share the best place: used to earn Gold). last_place: 1 + the others at
-- or above (ties share the worst place: used for "you were in the top N%",
-- so a week where most players scored 0 doesn't tell them all they were near
-- the top). players: visible players that week. pct: the player's own score.
drop function if exists public.top_tenth_weeks(uuid);
drop function if exists public.top_tenth_weeks(uuid, date[]);
create function public.top_tenth_weeks(p_user uuid, p_weeks date[] default null)
 returns table(week_end date, rank integer, last_place integer, players integer, pct numeric)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  with mine as (
    select s.week_end, s.pct from player_week_scores s
    where s.user_id = p_user and (p_weeks is null or s.week_end = any(p_weeks))
  ), others as (
    select o.week_end, o.pct
    from player_week_scores o
    join mine m on m.week_end = o.week_end
    join profiles p on p.id = o.user_id
    where not p.hidden_from_leaderboard and o.user_id <> p_user
  )
  select m.week_end,
         (1 + count(o.pct) filter (where o.pct > m.pct))::integer,
         (1 + count(o.pct) filter (where o.pct >= m.pct))::integer,
         -- visible players: the others, plus the player when they're visible
         (count(o.pct) + case when exists (select 1 from profiles p where p.id = p_user and p.hidden_from_leaderboard) then 0 else 1 end)::integer,
         m.pct
  from mine m
  left join others o on o.week_end = m.week_end
  group by m.week_end, m.pct
  order by m.week_end;
$function$;

-- The site's call. Signed out: { themes: [], last: null } (so the site
-- knows earned themes are on). Signed in: earns Gold if a week qualifies,
-- then { themes: [{ theme, week_end, new }], last }. new is true for a
-- theme earned in this call. last, only while Gold isn't earned, is the
-- player's most recent scored week: { week_end, top_pct, pct }, top_pct the
-- smallest "top N%" that includes them however ties fall (1 to 100), pct
-- their week score.
create or replace function public.my_earned_themes()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_new text := null;
  v_week date;
  v_last_week date;
  v_last_place integer;
  v_players integer;
  v_pct numeric;
begin
  if v_user is null then
    return jsonb_build_object('themes', '[]'::jsonb, 'last', null);
  end if;

  if not exists (select 1 from earned_themes where user_id = v_user and theme = 'gold') then
    -- Only weeks with a gain can qualify, so only those are ranked.
    insert into earned_themes (user_id, theme, week_end)
    select v_user, 'gold', w.week_end
    from top_tenth_weeks(v_user, array(select s.week_end from player_week_scores s where s.user_id = v_user and s.pct > 0)) w
    where w.players > 0 and w.rank <= greatest(1, ceil(w.players * 0.10))
    order by w.week_end
    limit 1
    on conflict do nothing
    returning theme into v_new;

    if v_new is null then
      select max(s.week_end) into v_week from player_week_scores s where s.user_id = v_user;
      if v_week is not null then
        select w.week_end, w.last_place, w.players, w.pct into v_last_week, v_last_place, v_players, v_pct
        from top_tenth_weeks(v_user, array[v_week]) w;
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'themes', coalesce((select jsonb_agg(jsonb_build_object('theme', e.theme, 'week_end', e.week_end, 'new', coalesce(e.theme = v_new, false)) order by e.theme)
                        from earned_themes e where e.user_id = v_user), '[]'::jsonb),
    'last', case when v_last_week is null or coalesce(v_players, 0) < 1 then null
                 else jsonb_build_object('week_end', v_last_week, 'pct', v_pct,
                                         'top_pct', least(100, greatest(1, ceil(least(v_last_place, v_players) * 100.0 / v_players)))::integer) end
  );
end;
$function$;

revoke execute on function public.top_tenth_weeks(uuid, date[]) from public, anon, authenticated;
revoke execute on function public.my_earned_themes() from public;
grant execute on function public.my_earned_themes() to anon, authenticated;

commit;
