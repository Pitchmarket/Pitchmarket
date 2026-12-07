-- PitchMarket league chat, part 1: messages, reading, sending, deleting
-- and the unread flag, 7 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-leagues-1.sql. Safe to run more than once.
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

-- ---------- Text check (not callable by players) ----------

-- A message with control characters (newlines, tabs, ...) removed and
-- spaces trimmed, or an error if it isn't 1–280 characters, looks like a
-- link (http, www. or a word ending in a common web address ending such as
-- .com or .co.uk) or has a blocked word. Words are matched whole and in
-- any case, so "Scunthorpe" passes, and so do numbers like 5.8% or 2.1.
-- The blocked list is kept short: slurs and the strongest swears (mild
-- words like "damn" and "crap" are fine).
create or replace function public.chat_text_ok(p_body text)
 returns text
 language plpgsql
 immutable
 security definer
 set search_path = public
as $function$
declare
  v_body text := regexp_replace(regexp_replace(coalesce(p_body, ''), '[[:cntrl:]]', '', 'g'),
                                '^[[:space:]]+|[[:space:]]+$', '', 'g');
begin
  if char_length(v_body) not between 1 and 280 then
    raise exception 'Messages are 1–280 characters.';
  end if;
  if v_body ~* '\mhttps?\M|\mwww\.|[[:alnum:]]\.(com|net|org|co|uk|io|ly|gg|me|app|xyz|info)\M' then
    raise exception 'Links aren''t allowed in league chat.';
  end if;
  if v_body ~* ('\m(fuck\w*|motherfuck\w*|cunts?|twats?|nigg(er|a)s?|faggots?|retards?|spastics?|spazz?'
                '|pakis?|kikes?|spics?|wogs?|gooks?|coons?|trann(y|ies))\M') then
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

-- ---------- Who can call what ----------

revoke execute on function public.chat_text_ok(text) from public, anon, authenticated;
revoke execute on function public.league_chat(bigint, bigint) from public, anon, authenticated;
revoke execute on function public.league_chat_send(bigint, text) from public, anon, authenticated;
revoke execute on function public.league_chat_delete(bigint) from public, anon, authenticated;
grant execute on function public.league_chat(bigint, bigint) to authenticated;
grant execute on function public.league_chat_send(bigint, text) to authenticated;
grant execute on function public.league_chat_delete(bigint) to authenticated;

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

commit;
