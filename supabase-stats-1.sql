-- PitchMarket visitor stats, 1 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-emails-1.sql. Safe to run more than once. supabase-schema.sql
-- already includes it.
--
-- What changes:
--   * New private table site_visits: one row per visit, with the UK day,
--     the country worked out in the visitor's browser from its time zone
--     (no IP address is stored), and the player's account when signed in.
--   * log_visit(country): called by the site once per tab every 30 minutes.
--     Admin accounts and accounts hidden from the leaderboard aren't
--     counted; a signed-in player counts at most once per 30 minutes.
--   * admin_visitor_stats(): everything the admin Stats tab shows.

begin;

-- ---------- Visitor stats ----------

-- One row per visit. country: a 2-letter code worked out from the visitor's
-- time zone, or null when it couldn't be told. user_id: the player, when
-- signed in; signed-out visitors are never identified.
create table if not exists public.site_visits (
  id       bigserial primary key,
  at       timestamptz not null default now(),
  day      date not null,
  country  text,
  user_id  uuid references auth.users(id) on delete cascade
);
create index if not exists site_visits_day on public.site_visits (day);
create index if not exists site_visits_user_at on public.site_visits (user_id, at);
alter table public.site_visits enable row level security;
revoke all on public.site_visits from anon, authenticated;
revoke all on sequence public.site_visits_id_seq from anon, authenticated;

-- Record a visit. Ignored for admin and hidden accounts; a signed-in player
-- counts at most once per 30 minutes; anonymous visits stop counting past
-- 300 a minute (a script hammering the site). Returns the new row's id (null
-- when nothing was stored), so a tab that signs in can link its visit.
drop function if exists public.log_visit(text);
create or replace function public.log_visit(p_country text)
 returns bigint
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_id bigint;
begin
  if is_admin() then
    return null;
  end if;
  if v_user is not null then
    if exists (select 1 from profiles where id = v_user and hidden_from_leaderboard) then
      return null;
    end if;
    if exists (select 1 from site_visits where user_id = v_user and at > now() - interval '30 minutes') then
      return null;
    end if;
  end if;
  if v_user is null and (select count(*) from site_visits
                         where user_id is null and at > now() - interval '1 minute') >= 300 then
    return null;
  end if;
  insert into site_visits (day, country, user_id)
  values ((now() at time zone 'Europe/London')::date,
          case when p_country ~ '^[A-Z]{2}$' then p_country end,
          v_user)
  returning id into v_id;
  return v_id;
end;
$function$;

-- A tab that was counted signed out and then signs in: the visit becomes the
-- player's instead of counting twice. Only an anonymous row from the last
-- 30 minutes, and only if the player hasn't a visit of their own since.
create or replace function public.link_visit(p_id bigint)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or is_admin()
     or exists (select 1 from profiles where id = v_user and hidden_from_leaderboard) then
    return;
  end if;
  if exists (select 1 from site_visits where user_id = v_user and at > now() - interval '30 minutes') then
    return;
  end if;
  update site_visits set user_id = v_user
  where id = p_id and user_id is null and at > now() - interval '30 minutes';
end;
$function$;

-- Everything the admin Stats tab shows: totals for today, 7 and 30 days,
-- the last 30 days one by one, countries and players (last 30 days).
-- Regular: active on 3+ of the last 7 days. Drifting: no visit for 7+ days.
create or replace function public.admin_visitor_stats()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_today date := (now() at time zone 'Europe/London')::date;
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  return jsonb_build_object(
    'totals', (
      select jsonb_object_agg(k, jsonb_build_object('visits', visits, 'players', players))
      from (
        select k,
               (select count(*) from site_visits where day > v_today - n) as visits,
               (select count(distinct user_id) from site_visits where day > v_today - n) as players
        from (values ('today', 1), ('d7', 7), ('d30', 30)) w(k, n)
      ) t
    ),
    'daily', (
      select jsonb_agg(jsonb_build_object('day', day, 'visits', visits, 'players', players) order by day)
      from (
        select g::date as day, count(v.id) as visits, count(distinct v.user_id) as players
        from generate_series(v_today - 29, v_today, interval '1 day') g
        left join site_visits v on v.day = g::date
        group by g::date
      ) d
    ),
    'countries', coalesce((
      select jsonb_agg(jsonb_build_object('country', country, 'visits', visits) order by visits desc, country)
      from (select country, count(*) as visits from site_visits where day > v_today - 30 group by country) c
    ), '[]'::jsonb),
    'players', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.display_name, 'last_visit', s.last_visit,
                                          'days_7', s.days_7, 'days_30', s.days_30,
                                          'tag', case when s.days_7 >= 3 then 'regular'
                                                      when s.last_visit < now() - interval '7 days' then 'drifting' end)
                       order by s.days_30 desc, s.last_visit desc)
      from (
        select user_id, max(at) as last_visit,
               count(distinct day) filter (where day > v_today - 7) as days_7,
               count(distinct day) as days_30
        from site_visits
        where user_id is not null and day > v_today - 30
        group by user_id
      ) s
      join profiles p on p.id = s.user_id
    ), '[]'::jsonb)
  );
end;
$function$;

revoke execute on function public.log_visit(text) from public, anon, authenticated;
revoke execute on function public.admin_visitor_stats() from public, anon, authenticated;
revoke execute on function public.link_visit(bigint) from public, anon, authenticated;
grant execute on function public.log_visit(text) to anon, authenticated;
grant execute on function public.admin_visitor_stats() to authenticated;
grant execute on function public.link_visit(bigint) to authenticated;

commit;
