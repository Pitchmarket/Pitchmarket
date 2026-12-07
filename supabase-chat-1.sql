-- PitchMarket league chat, part 1: messages, reading, sending, deleting
-- and the unread flag, 7 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-leagues-2.sql. Safe to run more than once.
-- supabase-schema.sql already includes it.
--
-- What changes:
--   * New private table league_messages: one row per chat message in a
--     league (author, text, when; automatic posts have no author). A
--     deleted message keeps its row, stamped with who deleted it and when.
--   * New private table league_chat_reads: the newest message each player
--     has seen in each league.
--   * league_chat(league, after): for current members, the latest 50
--     messages, or those after a given id (up to 200), oldest first, with
--     the author's display name, whether it's theirs and whether they can
--     delete it. Reading marks them as seen.
--   * league_chat_send(league, text): posts a message. Text only, 1–280
--     characters; no links or blocked words; at most one message every
--     3 seconds and 100 a day (UK day) per player.
--   * league_chat_delete(message): the author, the league owner or admin
--     can delete a message. It then shows as "Message deleted".
--   * my_leagues now also says whether each league has unread messages
--     (unread, the last column).
--   * When the nightly job closes a scored week, each league with 2 or more
--     members gets one automatic post with that week's result (Classic: who
--     topped the league; H2H: the match results). New private table
--     chat_week_posts_done records which league weeks have been posted, so
--     none is posted twice. A void week posts nothing, and a failure here
--     never undoes the week's scoring (close_matchweeks is updated).
--   * admin_recent_chat(limit): for admin, the latest messages across all
--     leagues, newest first.
--   * Players can't read or write the tables directly. Nothing else
--     changes: the season reset leaves the chat alone.

begin;

-- =====================================================================
-- League chat (supabase-chat-1.sql): members-only messages in each
-- private league, the text and spam checks, deletes and read markers.
-- Players reach the tables only through these functions.
-- =====================================================================

-- ---------- Tables ----------

-- One row per message. user_id null: an automatic post (kind 'system'),
-- or an author whose account has gone.
create table if not exists public.league_messages (
  id          bigserial primary key,
  league_id   bigint not null references public.leagues(id) on delete cascade,
  user_id     uuid references auth.users(id) on delete set null,
  kind        text not null check (kind in ('user', 'system')),
  body        text not null,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  deleted_by  uuid
);
create index if not exists league_messages_league on public.league_messages (league_id, id);
create index if not exists league_messages_user on public.league_messages (user_id, created_at);
alter table public.league_messages enable row level security;

-- The newest message id each player has seen in each league.
create table if not exists public.league_chat_reads (
  user_id       uuid references auth.users(id) on delete cascade,
  league_id     bigint references public.leagues(id) on delete cascade,
  last_seen_id  bigint not null,
  primary key (user_id, league_id)
);
alter table public.league_chat_reads enable row level security;

-- No policies: only the functions below read or write these tables.
revoke all on public.league_messages, public.league_chat_reads from anon, authenticated;
revoke all on sequence public.league_messages_id_seq from anon, authenticated;

-- Which league weeks have had their automatic post (chat_week_posts), so
-- each is posted at most once.
create table if not exists public.chat_week_posts_done (
  league_id  bigint references public.leagues(id) on delete cascade,
  week_end   date,
  primary key (league_id, week_end)
);
alter table public.chat_week_posts_done enable row level security;
revoke all on public.chat_week_posts_done from anon, authenticated;

-- ---------- Text check (not callable by players) ----------

-- A message with non-breaking spaces made plain spaces, invisible
-- characters (zero-width, soft hyphens, text-direction marks) and control
-- characters (newlines, tabs, ...) removed and spaces trimmed, or an error
-- if it isn't 1–280 characters, looks like a link or has a blocked word.
-- A link is http, www., or a name and a common web address ending such as
-- .com, .bet or .co.uk, where the name has a letter (bet365.com) or the
-- ending has 3 or more letters (888.com, 247.bet). So a number before a
-- 2-letter ending isn't a link: 3.co and 2.de pass, as do 5.8% and 2.1.
-- Words are matched whole and in any case, so "Scunthorpe" passes. The
-- blocked list is kept short: slurs and the strongest
-- swears (mild words like "damn" and "crap" are fine, and so are words
-- with innocent meanings).
create or replace function public.chat_text_ok(p_body text)
 returns text
 language plpgsql
 immutable
 security definer
 set search_path = public
as $function$
declare
  v_body text := regexp_replace(
                   regexp_replace(
                     regexp_replace(translate(coalesce(p_body, ''), chr(160), ' '),
                                    '[\u00AD\u180E\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]', '', 'g'),
                     '[[:cntrl:]]', '', 'g'),
                   '^[[:space:]]+|[[:space:]]+$', '', 'g');
begin
  if char_length(v_body) not between 1 and 280 then
    raise exception 'Messages are 1–280 characters.';
  end if;
  if v_body ~* ('\mhttps?\M|\mwww\.'
                '|[[:alpha:]][[:alnum:]-]*\.(com|net|org|co|uk|io|ly|gg|me|app|xyz|info'
                '|tv|bet|de|fr|eu|ai|to|ru|biz|shop|live|site|online)\M'
                '|[[:digit:]]\.(com|net|org|app|xyz|info|bet|biz|shop|live|site|online)\M') then
    raise exception 'Links aren''t allowed in league chat.';
  end if;
  if v_body ~* ('\m(fuck\w*|motherfuck\w*|cunts?|twats?|nigg(er|a)s?|faggots?|retards?|spastics?|spazz?'
                '|pakis?|kikes?|wogs?|gooks?|trann(y|ies))\M') then
    raise exception 'Please keep it friendly.';
  end if;
  return v_body;
end;
$function$;

-- ---------- Reading, sending, deleting ----------

-- A league's chat for a current member: the latest 50 messages, or with
-- p_after the messages after that id (up to 200), oldest first. name is
-- the author's display name (null for automatic posts); is_me marks the
-- caller's own; can_delete is true for the author, the league owner and
-- admin. A deleted message comes back with deleted true and no body.
-- Marks the newest message returned as seen (never moving the marker back).
create or replace function public.league_chat(p_league bigint, p_after bigint default null)
 returns jsonb
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_moderator boolean;
  v_messages jsonb;
  v_newest bigint;
begin
  if v_uid is null or not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null and not kicked) then
    raise exception 'Not in this league.';
  end if;
  v_moderator := is_admin() or exists (select 1 from leagues where id = p_league and owner_id = v_uid);

  with picked as (
    (select g.* from league_messages g
     where g.league_id = p_league and p_after is null
     order by g.id desc limit 50)
    union all
    (select g.* from league_messages g
     where g.league_id = p_league and g.id > p_after
     order by g.id limit 200)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', x.id,
           'kind', x.kind,
           'name', case when x.kind = 'user' then coalesce(p.display_name, 'Trader') end,
           'is_me', coalesce(x.user_id = v_uid, false),
           'can_delete', x.deleted_at is null and (coalesce(x.user_id = v_uid, false) or v_moderator),
           'deleted', x.deleted_at is not null,
           'body', case when x.deleted_at is null then x.body end,
           'created_at', x.created_at)
         order by x.id), '[]'::jsonb),
         max(x.id)
  into v_messages, v_newest
  from picked x
  left join profiles p on p.id = x.user_id;

  if v_newest is not null then
    insert into league_chat_reads (user_id, league_id, last_seen_id)
    values (v_uid, p_league, v_newest)
    on conflict (user_id, league_id) do update
      set last_seen_id = greatest(league_chat_reads.last_seen_id, excluded.last_seen_id);
  end if;

  return jsonb_build_object('messages', v_messages, 'can_post', true);
end;
$function$;

-- Posts a message from a current member and returns its id. The text is
-- checked by chat_text_ok. At most one message every 3 seconds and 100
-- per UK day per player, across all their leagues.
create or replace function public.league_chat_send(p_league bigint, p_body text)
 returns bigint
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_body text;
  v_id bigint;
begin
  if v_uid is null or not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null and not kicked) then
    raise exception 'Not in this league.';
  end if;
  v_body := chat_text_ok(p_body);
  -- One send at a time per player, so two sends at once can't both pass
  -- the limits below.
  perform pg_advisory_xact_lock(hashtextextended('chat-player:' || v_uid::text, 0));
  if exists (select 1 from league_messages
             where user_id = v_uid and created_at > now() - interval '3 seconds') then
    raise exception 'Slow down a little.';
  end if;
  if (select count(*) from league_messages
      where user_id = v_uid
        and created_at >= date_trunc('day', now() at time zone 'Europe/London') at time zone 'Europe/London')
     >= 100 then
    raise exception 'That''s the limit of 100 messages today.';
  end if;
  insert into league_messages (league_id, user_id, kind, body)
  values (p_league, v_uid, 'user', v_body)
  returning id into v_id;
  return v_id;
end;
$function$;

-- Deletes a message: allowed for its author or the league owner (while a
-- current member), or admin. The row stays, stamped with who and when;
-- deleting it again changes nothing.
create or replace function public.league_chat_delete(p_message bigint)
 returns void
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_msg league_messages;
begin
  select * into v_msg from league_messages where id = p_message;
  if v_uid is null or not found or not (
       is_admin()
       or (exists (select 1 from league_members
                   where league_id = v_msg.league_id and user_id = v_uid and left_at is null and not kicked)
           and (v_msg.user_id = v_uid
                or exists (select 1 from leagues where id = v_msg.league_id and owner_id = v_uid)))) then
    raise exception 'You can''t delete that message.';
  end if;
  update league_messages set deleted_at = now(), deleted_by = v_uid
  where id = p_message and deleted_at is null;
end;
$function$;

-- ---------- Automatic posts (not callable by players) ----------

-- Posts a closed, scored week's result into the chat of every league with
-- 2 or more current members, and returns how many posts it wrote. Classic:
-- "Week ending 14 Dec: Sam topped the league with +6.2%.", the top week
-- score among the members who count that week, as league_player_of_week
-- (ties share it: "Ann and Bob", "Ann, Bob and Cy"). H2H: "Week ending
-- 14 Dec results: Sam beat Dee, Ann drew with Bob.", the week's scored
-- matches by their points, leaving out past-self matches and matches where
-- either side was no longer in the league (no result for them). Nothing for a league with nothing
-- to say, a void week or a week not closed. Each league's week is posted
-- at most once (chat_week_posts_done). close_matchweeks calls it for each
-- week it closes.
create or replace function public.chat_week_posts(p_week date)
 returns integer
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_week matchweeks;
  v_monday timestamptz := ((p_week - 6) + time '00:00') at time zone 'Europe/London';
  v_end timestamptz := (p_week + time '23:59:59.999') at time zone 'Europe/London';
  v_league leagues;
  v_names text[];
  v_n integer;
  v_pct numeric;
  v_body text;
  v_posted integer := 0;
begin
  select * into v_week from matchweeks where week_end = p_week;
  if not found or v_week.status <> 'scored' then return 0; end if;
  for v_league in
    select l.* from leagues l
    where (select count(*) from league_members m
           where m.league_id = l.id and m.left_at is null and not m.kicked) >= 2
    order by l.id
  loop
    v_body := null;
    if v_league.type = 'h2h' then
      -- d: above 0 the home side won, below 0 the away side, 0 a draw.
      select 'Week ending ' || to_char(p_week, 'FMDD Mon') || ' results: '
             || string_agg(case when x.d > 0 then x.home || ' beat ' || x.away
                                when x.d < 0 then x.away || ' beat ' || x.home
                                else x.home || ' drew with ' || x.away end, ', ' order by x.id)
             || '.'
      into v_body
      from (select f.id, coalesce(ph.display_name, 'Trader') as home, coalesce(pa.display_name, 'Trader') as away,
                   f.home_points - f.away_points as d
            from h2h_fixtures f
            left join profiles ph on ph.id = f.home_user
            left join profiles pa on pa.id = f.away_user
            where f.league_id = v_league.id and f.week_end = p_week and f.season_start = v_week.season_start
              and f.status = 'scored' and f.away_user is not null
              and f.home_points is not null and f.away_points is not null) x;
    else
      select array_agg(s.name order by s.name), max(s.pct)
      into v_names, v_pct
      from (select coalesce(p.display_name, 'Trader') as name, sc.pct,
                   rank() over (order by sc.pct desc) as r
            from player_week_scores sc
            join league_members m on m.league_id = v_league.id and m.user_id = sc.user_id
              and m.joined_at < v_monday and (m.left_at is null or m.left_at > v_end)
            left join profiles p on p.id = m.user_id
            where sc.week_end = p_week) s
      where s.r = 1;
      v_n := cardinality(v_names);
      if v_n > 0 then
        v_body := 'Week ending ' || to_char(p_week, 'FMDD Mon') || ': '
                  || case when v_n = 1 then v_names[1]
                          else array_to_string(v_names[1:v_n - 1], ', ') || ' and ' || v_names[v_n] end
                  || ' topped the league with '
                  || case when round(v_pct, 1) < 0 then '-' else '+' end
                  || to_char(abs(round(v_pct, 1)), 'FM999999990.0') || '%.';
      end if;
    end if;
    if v_body is not null then
      insert into chat_week_posts_done (league_id, week_end) values (v_league.id, p_week)
      on conflict do nothing;
      if found then
        insert into league_messages (league_id, user_id, kind, body)
        values (v_league.id, null, 'system', v_body);
        v_posted := v_posted + 1;
      end if;
    end if;
  end loop;
  return v_posted;
end;
$function$;

-- ---------- Admin ----------

-- For admin: the latest p_limit messages (1 to 500, default 100) across all
-- leagues, newest first, each with its league's name and the author's
-- display name (null for automatic posts). A deleted message comes back
-- with deleted true and no body.
create or replace function public.admin_recent_chat(p_limit integer default 100)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', x.id,
             'league_name', x.league_name,
             'name', x.name,
             'body', x.body,
             'deleted', x.deleted,
             'created_at', x.created_at)
           order by x.id desc), '[]'::jsonb)
    from (select g.id, l.name as league_name,
                 case when g.kind = 'user' then coalesce(p.display_name, 'Trader') end as name,
                 case when g.deleted_at is null then g.body end as body,
                 g.deleted_at is not null as deleted,
                 g.created_at
          from league_messages g
          join leagues l on l.id = g.league_id
          left join profiles p on p.id = g.user_id
          order by g.id desc
          limit least(greatest(coalesce(p_limit, 100), 1), 500)) x);
end;
$function$;

-- ---------- Who can call what ----------

revoke execute on function public.chat_text_ok(text) from public, anon, authenticated;
revoke execute on function public.league_chat(bigint, bigint) from public, anon, authenticated;
revoke execute on function public.league_chat_send(bigint, text) from public, anon, authenticated;
revoke execute on function public.league_chat_delete(bigint) from public, anon, authenticated;
grant execute on function public.league_chat(bigint, bigint) to authenticated;
grant execute on function public.league_chat_send(bigint, text) to authenticated;
grant execute on function public.league_chat_delete(bigint) to authenticated;
revoke execute on function public.chat_week_posts(date) from public, anon, authenticated;
revoke execute on function public.admin_recent_chat(integer) from public, anon, authenticated;
grant execute on function public.admin_recent_chat(integer) to authenticated;
revoke execute on function public.close_matchweeks(timestamptz) from public, anon, authenticated;
grant execute on function public.close_matchweeks(timestamptz) to service_role;

-- The caller's current leagues. Branding shows only while the owner is on
-- Ultimate. unread: the league chat has a message newer than the newest
-- the caller has seen, not theirs and not deleted. Dropped and made again
-- because supabase-chat-1.sql added unread (the last column). PL/pgSQL, so
-- supabase-schema.sql can make it before the chat tables.
drop function if exists public.my_leagues();
create or replace function public.my_leagues()
 returns table(league_id bigint, name text, type text, is_owner boolean, member_count integer,
               colour text, emblem text, unread boolean)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
begin
  return query
  select l.id, l.name, l.type, l.owner_id = m.user_id,
         (select count(*)::integer from league_members c where c.league_id = l.id and c.left_at is null),
         case when b.branded then l.colour end,
         case when b.branded then l.emblem end,
         exists (select 1 from league_messages g
                 where g.league_id = l.id
                   and g.id > coalesce((select r.last_seen_id from league_chat_reads r
                                        where r.user_id = v_uid and r.league_id = l.id), 0)
                   and g.user_id is distinct from v_uid
                   and g.deleted_at is null)
  from league_members m
  join leagues l on l.id = m.league_id
  cross join lateral (select user_tier(l.owner_id) = 'ultimate' as branded) b
  where m.user_id = v_uid and m.left_at is null
  order by m.joined_at, m.id;
end;
$function$;
revoke execute on function public.my_leagues() from public, anon, authenticated;
grant execute on function public.my_leagues() to authenticated;

-- Closes every finished matchweek not yet closed, oldest first, and returns
-- how many it closed. Run by the nightly backup (~03:23 UTC) after the
-- snapshot step succeeds. A week closes once its Sunday is both on or
-- before the trading day the snapshots use (the UK date 6 hours ago) and
-- over on the UK calendar: Monday's run (trading day Sunday) closes the
-- week just after saving Sunday's snapshot, and a run by hand on Sunday
-- (even after 06:00) closes nothing. A run after 06:00 UK on Monday can't
-- save Sunday's value (it stamps Monday), so if Monday's early run was
-- missed, a late Monday run voids that week. A week counts if its previous
-- Sunday is on or after the season start date; it's scored if both its
-- Sunday and the previous Sunday have snapshots, otherwise void. Each week
-- it closes, it then scores that week's H2H fixtures (h2h_score_week) and
-- writes the week's automatic league chat posts (chat_week_posts; a
-- failure there is only logged, so it never undoes the scoring).
-- After closing, it makes the current week's H2H pairings
-- (h2h_make_pairings): the backup calls this only after the night's
-- snapshots are saved, which the pairings need. Does nothing before a
-- season start. p_now (the time of the run) is for tests only.
drop function if exists public.close_matchweeks(date);   -- an earlier draft
create or replace function public.close_matchweeks(p_now timestamptz default null)
 returns integer
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_start timestamptz := season_start();
  v_now timestamptz := coalesce(p_now, now());
  v_calendar_day date := (v_now at time zone 'Europe/London')::date;
  v_first date;
  v_week date;
  v_closed integer := 0;
begin
  if v_start is null then return 0; end if;
  -- One run at a time.
  perform pg_advisory_xact_lock(hashtextextended('close-matchweeks', 0));
  -- The first Sunday at least 7 days after the season start date.
  -- Weeks are closed for the season recorded now, so recording the next
  -- season's start early stops the current season's remaining weeks
  -- closing: record it when you run the reset.
  v_first := (v_start at time zone 'Europe/London')::date + 7;
  v_first := v_first + (7 - extract(isodow from v_first)::integer) % 7;

  for v_week in
    -- Sundays before today (UK time). That is never later than the
    -- trading day, so a Sunday's snapshots (stamped with that trading day)
    -- were saved by the time it closes: the backup calls this only after
    -- this run's snapshots.
    select d::date
    from generate_series(v_first, v_calendar_day - 1, interval '7 days') d
    where not exists (select 1 from matchweeks w where w.week_end = d::date)
    order by 1
  loop
    if exists (select 1 from portfolio_snapshots where day = v_week)
       and exists (select 1 from portfolio_snapshots where day = v_week - 7) then
      insert into matchweeks (week_end, season_start, status) values (v_week, v_start, 'scored');
      insert into player_week_scores (week_end, user_id, pct)
      select v_week, e.user_id,
             case when b.value = 0 then 0
                  -- Kept within numeric(10,2), so one odd value can't stop
                  -- every later week from closing.
                  else least(greatest(round((e.value / b.value - 1) * 100, 2), -99999999.99), 99999999.99)
             end
      from portfolio_snapshots b
      join portfolio_snapshots e on e.user_id = b.user_id and e.day = v_week
      where b.day = v_week - 7;
    else
      insert into matchweeks (week_end, season_start, status) values (v_week, v_start, 'void');
    end if;
    perform h2h_score_week(v_week);
    begin
      perform chat_week_posts(v_week);
    exception when others then
      raise warning 'Chat posts failed: %', sqlerrm;
    end;
    v_closed := v_closed + 1;
  end loop;
  -- Pairing is isolated: a fault in it must not roll back the Classic
  -- closes above. It is retried every later night while the week runs.
  begin
    perform h2h_make_pairings(v_now);
  exception when others then
    raise warning 'H2H pairings failed: %', sqlerrm;
  end;
  return v_closed;
end;
$function$;

commit;
