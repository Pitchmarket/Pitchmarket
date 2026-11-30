-- PitchMarket weekly emails, part 1: the database, 30 Nov 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-ucl-stages.sql. Safe to run more than once. supabase-schema.sql
-- already includes it.
--
-- What changes:
--   * email_prefs: each player's yes/no to the Monday recap and the
--     Thursday preview. No row means never asked: no emails. Existing
--     players get no row (the site asks them once).
--   * profiles gets last_seen_at: when the player last opened the site
--     (touch_last_seen, at most once an hour).
--   * email_log: one row per email sent, at most one per player, kind and
--     week (week_start, the UK Monday). email_runs: one row per run of the
--     email job, shown in admin.
--   * site_settings gets an emails row (kill switch off, 100 a day with 20
--     kept for password resets, no news), added only if missing.
--   * handle_new_user also saves the sign-up form's weekly emails answer
--     (weekly_emails in the user metadata) as both emails on or off.
--   * For players: my_email_prefs, set_email_prefs and touch_last_seen.
--   * For the email job (service role only): email_recipients,
--     email_user_by_email (test sends), email_facts (everything an email
--     says about a player), email_log_sent, email_sent_today and
--     email_unsubscribe.
--   * For admin: admin_email_overview.

begin;

-- ---------- Tables ----------

-- Each player's answer to the weekly emails: the Monday recap and the
-- Thursday preview. No row (or answered_at null) means never asked, so no
-- emails.
create table if not exists public.email_prefs (
  user_id      uuid primary key references auth.users(id) on delete cascade,
  recap        boolean not null default false,
  preview      boolean not null default false,
  answered_at  timestamptz,
  updated_at   timestamptz not null default now()
);
alter table public.email_prefs enable row level security;

-- When the player last opened the site (at most once an hour).
alter table public.profiles add column if not exists last_seen_at timestamptz;

-- One row per email sent. week_start is the UK Monday of the send's week,
-- so a player gets each email at most once a week.
create table if not exists public.email_log (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  kind        text not null check (kind in ('recap', 'preview')),
  week_start  date not null,
  sent_at     timestamptz not null default now(),
  resend_id   text,
  unique (user_id, kind, week_start)
);
alter table public.email_log enable row level security;
-- Installs from before user_id and kind were required: a row without them
-- stops nothing being sent twice, so drop any, then require both.
delete from public.email_log where user_id is null or kind is null;
alter table public.email_log alter column user_id set not null, alter column kind set not null;

-- One row per run of the email job, shown in admin.
create table if not exists public.email_runs (
  id           bigserial primary key,
  kind         text,
  started_at   timestamptz default now(),
  finished_at  timestamptz,
  sent         int default 0,
  skipped      int default 0,
  failed       int default 0,
  notes        jsonb default '{}'
);
alter table public.email_runs enable row level security;

-- No policies: only the functions below and the email job (service role)
-- read or write these tables.
revoke all on public.email_prefs, public.email_log, public.email_runs from anon, authenticated;
revoke all on sequence public.email_log_id_seq, public.email_runs_id_seq from anon, authenticated;

-- Email settings, edited in admin. The kill switch starts off.
insert into public.site_settings (key, value)
values ('emails', '{"enabled": false, "daily_limit": 100, "reserve": 20, "news": ""}'::jsonb)
on conflict (key) do nothing;

-- ---------- Player functions ----------

-- The signed-in player's email choices; all false before they answer.
create or replace function public.my_email_prefs()
 returns jsonb
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select jsonb_build_object('recap', coalesce(e.recap, false),
                            'preview', coalesce(e.preview, false),
                            'answered', e.answered_at is not null)
  from (select 1) x
  left join email_prefs e on e.user_id = auth.uid();
$function$;

-- Save the signed-in player's email choices (from the banner or settings).
create or replace function public.set_email_prefs(p_recap boolean, p_preview boolean)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  insert into email_prefs (user_id, recap, preview, answered_at, updated_at)
  values (auth.uid(), coalesce(p_recap, false), coalesce(p_preview, false), now(), now())
  on conflict (user_id) do update
    set recap = excluded.recap, preview = excluded.preview,
        answered_at = coalesce(email_prefs.answered_at, now()), updated_at = now();
end;
$function$;

-- Record that the signed-in player opened the site, at most once an hour.
create or replace function public.touch_last_seen()
 returns void
 language sql
 volatile
 security definer
 set search_path = public
as $function$
  update profiles set last_seen_at = now()
  where id = auth.uid() and (last_seen_at is null or last_seen_at < now() - interval '1 hour');
$function$;

-- ---------- Email job functions (service role only) ----------

-- Players to send this kind of email to this week (p_week_start: the UK
-- Monday): opted in, with a confirmed email address, not yet sent it. Most
-- recent visitors first, so they get it if the daily limit runs out.
create or replace function public.email_recipients(p_kind text, p_week_start date)
 returns table(user_id uuid, email text, display_name text, last_seen_at timestamptz)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select u.id, u.email::text, p.display_name, p.last_seen_at
  from email_prefs e
  join auth.users u on u.id = e.user_id
  join profiles p on p.id = e.user_id
  where case p_kind when 'recap' then e.recap when 'preview' then e.preview else false end
    and coalesce(btrim(u.email::text), '') <> ''
    and u.email_confirmed_at is not null
    and not exists (select 1 from email_log l
                    where l.user_id = e.user_id and l.kind = p_kind and l.week_start = p_week_start)
  order by p.last_seen_at desc nulls last, u.id;
$function$;

-- A player found by email address, ignoring capitals (for test sends).
-- Only confirmed addresses.
create or replace function public.email_user_by_email(p_email text)
 returns table(user_id uuid, email text, display_name text)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select u.id, u.email::text, p.display_name
  from auth.users u
  join profiles p on p.id = u.id
  where lower(u.email::text) = lower(btrim(coalesce(p_email, '')))
    and u.email_confirmed_at is not null
  order by u.created_at, u.id
  limit 1;
$function$;

-- Everything an email says about one player, from the database. Times are
-- ISO strings in UTC; money and prices to 2 decimals, percentages to 1.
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
                                   where user_id = p_user and day < v_today - 7), 2000));
end;
$function$;

-- Record a sent email. False (no error) if it was already recorded.
create or replace function public.email_log_sent(p_user uuid, p_kind text, p_week_start date, p_resend_id text)
 returns boolean
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  insert into email_log (user_id, kind, week_start, resend_id)
  values (p_user, p_kind, p_week_start, p_resend_id)
  on conflict (user_id, kind, week_start) do nothing;
  return found;
end;
$function$;

-- How many of these emails went out today (UK date).
create or replace function public.email_sent_today()
 returns integer
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select count(*)::integer from email_log
  where (sent_at at time zone 'Europe/London')::date = (now() at time zone 'Europe/London')::date;
$function$;

-- Turn off one email ('recap' or 'preview') or both ('all') for a player,
-- from an unsubscribe link. Counts as an answer. Does nothing for a
-- deleted account.
create or replace function public.email_unsubscribe(p_user uuid, p_kind text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if p_kind is null or p_kind not in ('recap', 'preview', 'all') then raise exception 'Unknown email kind'; end if;
  if not exists (select 1 from auth.users where id = p_user) then return; end if;
  insert into email_prefs (user_id, recap, preview, answered_at, updated_at)
  values (p_user, false, false, now(), now())
  on conflict (user_id) do update
    set recap = case when p_kind in ('recap', 'all') then false else email_prefs.recap end,
        preview = case when p_kind in ('preview', 'all') then false else email_prefs.preview end,
        answered_at = coalesce(email_prefs.answered_at, now()),
        updated_at = now();
end;
$function$;

-- ---------- Admin ----------

-- Counts for the admin Emails section and the last 10 runs, newest first.
create or replace function public.admin_email_overview()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
begin
  if not is_admin() then raise exception 'Not authorized'; end if;
  return jsonb_build_object(
    'recap_yes', (select count(*)::integer from email_prefs where recap),
    'preview_yes', (select count(*)::integer from email_prefs where preview),
    'answered', (select count(*)::integer from email_prefs where answered_at is not null),
    'players', (select count(*)::integer from profiles),
    'sent_today', email_sent_today(),
    'runs', coalesce((select jsonb_agg(to_jsonb(r) order by r.started_at desc, r.id desc)
                      from (select * from email_runs order by started_at desc, id desc limit 10) r),
                     '[]'::jsonb));
end;
$function$;

-- ---------- Who can call what ----------

revoke execute on function public.my_email_prefs() from public, anon, authenticated;
revoke execute on function public.set_email_prefs(boolean, boolean) from public, anon, authenticated;
revoke execute on function public.touch_last_seen() from public, anon, authenticated;
revoke execute on function public.admin_email_overview() from public, anon, authenticated;
grant execute on function public.my_email_prefs() to authenticated;
grant execute on function public.set_email_prefs(boolean, boolean) to authenticated;
grant execute on function public.touch_last_seen() to authenticated;
grant execute on function public.admin_email_overview() to authenticated;

revoke execute on function public.email_recipients(text, date) from public, anon, authenticated;
revoke execute on function public.email_user_by_email(text) from public, anon, authenticated;
revoke execute on function public.email_facts(uuid, text) from public, anon, authenticated;
revoke execute on function public.email_log_sent(uuid, text, date, text) from public, anon, authenticated;
revoke execute on function public.email_sent_today() from public, anon, authenticated;
revoke execute on function public.email_unsubscribe(uuid, text) from public, anon, authenticated;
grant execute on function public.email_recipients(text, date) to service_role;
grant execute on function public.email_user_by_email(text) to service_role;
grant execute on function public.email_facts(uuid, text) to service_role;
grant execute on function public.email_log_sent(uuid, text, date, text) to service_role;
grant execute on function public.email_sent_today() to service_role;
grant execute on function public.email_unsubscribe(uuid, text) to service_role;

-- ---------- Sign-up ----------

-- Create a profile with 2,000 coins for every new sign-up, and save the
-- weekly emails answer from the sign-up form (weekly_emails in the user
-- metadata) when there is one.
create or replace function public.handle_new_user()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  insert into public.profiles (id, email, display_name, coin_balance)
  values (new.id, new.email, 'Trader-' || substr(new.id::text, 1, 6), 2000);
  if coalesce(new.raw_user_meta_data ? 'weekly_emails', false) then
    insert into public.email_prefs (user_id, recap, preview, answered_at)
    values (new.id,
            coalesce(new.raw_user_meta_data ->> 'weekly_emails' = 'true', false),
            coalesce(new.raw_user_meta_data ->> 'weekly_emails' = 'true', false),
            now());
  end if;
  return new;
end;
$function$;

commit;
