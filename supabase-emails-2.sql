-- PitchMarket weekly emails, part 2: the recap's achievements box.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-emails-1.sql. Safe to run more than once. supabase-schema.sql
-- already includes it.
--
-- What changes: email_facts gets an "achievements" part for the Monday
-- recap, from the UK week before the current one: the start badges and
-- milestone levels earned, how many of the player's weekly challenges were
-- done, and the coins earned from achievements. It is left out when there
-- is nothing to show, and the function still works before
-- supabase-achievements-1.sql has run.

begin;

create or replace function public.email_facts(p_user uuid, p_kind text)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_today date := (now() at time zone 'Europe/London')::date;
  v_until timestamptz;
  v_profile profiles;
  v_week matchweeks;
  v_holdings jsonb;
  v_fixtures jsonb;
  v_leagues jsonb;
  v_ach jsonb;
  v_from timestamptz;
  v_to timestamptz;
  v_sunday date;
begin
  if p_kind is null or p_kind not in ('recap', 'preview') then raise exception 'Unknown email kind'; end if;
  select * into v_profile from profiles where id = p_user;
  if not found then return null; end if;
  -- Fixtures: the next 7 days for the recap; to the coming Sunday 23:59 UK
  -- for the preview.
  v_until := case when p_kind = 'recap' then now() + interval '7 days'
                  else ((v_today + (7 - extract(isodow from v_today)::integer) % 7 + 1) + time '00:00')
                       at time zone 'Europe/London' end;
  -- The latest closed matchweek (scored or void) of the current season,
  -- if it ended in the last 7 days: an older one is stale news.
  select * into v_week from matchweeks
  where season_start = season_start() and week_end >= v_today - 7
  order by week_end desc limit 1;

  select coalesce(jsonb_agg(jsonb_build_object(
           'team', t.name, 'league', t.league, 'shares', h.shares,
           'price', round(t.price, 2), 'price_week_ago', round(w.price, 2),
           'chg_week_pct', case when w.price = 0 then 0 else round((t.price / w.price - 1) * 100, 1) end,
           'closed', t.closed)
         order by h.shares * t.price desc, t.name), '[]'::jsonb)
  into v_holdings
  from holdings h
  join teams t on t.id = h.team_id
  cross join lateral (
    select coalesce((select ph.price from price_history ph
                     where ph.team_id = t.id and ph.changed_at <= now() - interval '7 days'
                     order by ph.changed_at desc limit 1), t.price) as price) w
  where h.user_id = p_user and h.shares > 0;

  select coalesce(jsonb_agg(jsonb_build_object(
           'team', t.name,
           'opponent', case when f.home_team_id is not distinct from t.id then f.away_team_name else f.home_team_name end,
           'home', f.home_team_id is not distinct from t.id,
           'kickoff', to_char(f.kickoff at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
           'competition', f.competition,
           'match_id', f.source_match_id)
         order by f.kickoff, t.name), '[]'::jsonb)
  into v_fixtures
  from holdings h
  join teams t on t.id = h.team_id
  join fixtures f on f.home_team_id = t.id or f.away_team_id = t.id
  where h.user_id = p_user and h.shares > 0
    and f.kickoff >= now() and f.kickoff < v_until
    and coalesce(f.feed_status, '') not in ('POSTPONED', 'CANCELLED', 'SUSPENDED');

  -- The player's current leagues. With a closed week this season: their
  -- rank and score that week among current members, the members just above
  -- and below, and Player of the week (ties share it).
  select coalesce(jsonb_agg(
           jsonb_build_object('name', l.name, 'members', mc.n)
           || case when v_week.week_end is null then '{}'::jsonb else jsonb_build_object(
                'week_end', to_char(v_week.week_end, 'YYYY-MM-DD'),
                'void', v_week.status = 'void',
                'my_rank', s.my_rank, 'my_pct', s.my_pct,
                'above', s.above, 'below', s.below, 'potw', s.potw) end
         order by m.joined_at, m.id), '[]'::jsonb)
  into v_leagues
  from league_members m
  join leagues l on l.id = m.league_id
  cross join lateral (select count(*)::integer as n from league_members c
                      where c.league_id = l.id and c.left_at is null) mc
  cross join lateral (
    with r as (
      select sc.user_id, coalesce(p.display_name, 'Trader') as name, sc.pct,
             rank() over (order by sc.pct desc) as rk,
             row_number() over (order by sc.pct desc, coalesce(p.display_name, 'Trader'), sc.user_id) as rn
      from league_members c
      join player_week_scores sc on sc.user_id = c.user_id and sc.week_end = v_week.week_end
      left join profiles p on p.id = c.user_id
      where c.league_id = l.id and c.left_at is null
    ), me as (select * from r where r.user_id = p_user)
    select (select me.rk::integer from me) as my_rank,
           (select round(me.pct, 1) from me) as my_pct,
           (select jsonb_build_object('name', r.name, 'pct', round(r.pct, 1)) from r, me where r.rn = me.rn - 1) as above,
           (select jsonb_build_object('name', r.name, 'pct', round(r.pct, 1)) from r, me where r.rn = me.rn + 1) as below,
           coalesce((select jsonb_agg(r.name order by r.name) from r where r.rk = 1), '[]'::jsonb) as potw
  ) s
  where m.user_id = p_user and m.left_at is null;

  -- The recap's achievements box: last week is the UK Monday-to-Sunday
  -- week before the current one. Only where achievements are installed
  -- (dynamic SQL, so this compiles and runs without those tables), and
  -- left out when there is nothing to show: no badges, no weekly challenge
  -- done and no coins (draws alone don't count).
  if p_kind = 'recap' and to_regclass('public.achievements_earned') is not null then
    v_sunday := v_today - extract(isodow from v_today)::integer;
    v_to := ((v_sunday + 1) + time '00:00') at time zone 'Europe/London';
    v_from := ((v_sunday - 6) + time '00:00') at time zone 'Europe/London';
    execute $q$
      select case when jsonb_array_length(x.badges) = 0 and x.weekly_done = 0 and x.coins = 0 then null
                  else jsonb_build_object('badges', x.badges, 'weekly_done', x.weekly_done,
                                          'weekly_of', x.weekly_of, 'coins', x.coins) end
      from (select
        (select coalesce(jsonb_agg(jsonb_build_object(
                  'title', case when a.kind = 'start' then 'Getting started: ' || a.title else a.title end,
                  'reward', e.reward) order by e.earned_at, a.sort), '[]'::jsonb)
         from achievements_earned e join achievements a on a.code = e.code
         where e.user_id = $1 and a.kind in ('start', 'milestone')
           and e.earned_at >= $2 and e.earned_at < $3) as badges,
        (select count(*)::integer from achievement_week_draws d
         where d.user_id = $1 and d.week_end = $4
           and exists (select 1 from achievements_earned e
                       where e.user_id = $1 and e.code = d.code
                         and e.period_key = 'W' || to_char($4, 'YYYY-MM-DD'))) as weekly_done,
        (select count(*)::integer from achievement_week_draws d
         where d.user_id = $1 and d.week_end = $4) as weekly_of,
        (select coalesce(sum(e.reward), 0)::integer from achievements_earned e
         where e.user_id = $1 and e.earned_at >= $2 and e.earned_at < $3) as coins) x
    $q$ into v_ach using p_user, v_from, v_to, v_sunday;
  end if;

  return jsonb_build_object(
    'display_name', v_profile.display_name,
    'last_seen_at', to_char(v_profile.last_seen_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'value_now', round(coalesce(player_value(p_user), 0), 2),
    'holdings', v_holdings,
    'fixtures', v_fixtures,
    'leagues', v_leagues,
    'kickabout_won_today', (select count(*)::integer from game_plays
                            where user_id = p_user and day = kickabout_day() and won),
    'best_value_before', coalesce((select round(max(value), 2) from portfolio_snapshots
                                   where user_id = p_user and day < v_today - 7), 2000))
    || case when v_ach is null then '{}'::jsonb else jsonb_build_object('achievements', v_ach) end;
end;
$function$;

revoke execute on function public.email_facts(uuid, text) from public, anon, authenticated;
grant execute on function public.email_facts(uuid, text) to service_role;

commit;
