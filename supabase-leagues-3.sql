-- PitchMarket free leagues, part 3: every player can own leagues (Free 1,
-- Pro 3, Ultimate 5) and an invite link can be previewed before signing in,
-- 8 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-fair-1.sql. Safe to run more than once.
-- supabase-schema.sql already includes it.
--
-- What changes:
--   * create_league: no longer Pro/Ultimate only. You can own 1 league on
--     Free, 3 on Pro, 5 on Ultimate. Leagues you already own above your
--     limit (e.g. after a downgrade) are kept; you just can't add more.
--   * New league_invite_preview(code): the league's name, type, member count
--     and whether it is full (20), or null for an unknown code. Anyone,
--     signed in or not, can call it. It never shows members or the owner.

begin;

-- A new Classic or H2H league, with the caller as its owner and first
-- member. Free players own 1, Pro 3, Ultimate 5. Leagues owned above the
-- limit (after a downgrade) are kept; only new ones are refused.
create or replace function public.create_league(p_name text, p_type text)
 returns bigint
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_tier text;
  v_limit integer;
  v_name text;
  v_id bigint;
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  v_tier := user_tier(v_uid);
  v_limit := case v_tier when 'ultimate' then 5 when 'pro' then 3 else 1 end;
  if p_type is null or p_type not in ('classic', 'h2h') then
    raise exception 'Choose Classic or H2H.';
  end if;
  v_name := league_name_ok(p_name);
  -- One league action at a time per player, so limits can't be raced.
  perform pg_advisory_xact_lock(hashtextextended('league-player:' || v_uid::text, 0));
  if (select count(*) from leagues where owner_id = v_uid) >= v_limit then
    raise exception '%', 'You can own up to ' || v_limit
      || case when v_limit = 1 then ' league' else ' leagues' end || ' on your plan.'
      || case v_tier when 'pro' then ' Ultimate lets you own 5.'
                     when 'ultimate' then ''
                     else ' Pro lets you own 3.' end;
  end if;
  if (select count(*) from league_members where user_id = v_uid and left_at is null) >= 10 then
    raise exception 'You can be in up to 10 leagues.';
  end if;

  insert into leagues (name, type, owner_id, invite_code)
  values (v_name, p_type, v_uid, new_league_code())
  returning id into v_id;
  insert into league_members (league_id, user_id, join_value)
  values (v_id, v_uid, coalesce(player_value(v_uid), 0));
  return v_id;
end;
$function$;

-- What an invite link shows before anyone signs in: the league's name,
-- type, member count and whether it is full. Nothing else (no members,
-- no owner, no code). Null when there is no such code.
create or replace function public.league_invite_preview(p_code text)
 returns jsonb
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select jsonb_build_object(
    'name', l.name,
    'type', l.type,
    'members', n.c,
    'full', n.c >= 20)
  from leagues l
  cross join lateral (
    select count(*)::integer as c from league_members m
    where m.league_id = l.id and m.left_at is null
  ) n
  where l.invite_code = upper(btrim(coalesce(p_code, ''), E' \t\r\n'));
$function$;

revoke execute on function public.league_invite_preview(text) from public;
grant execute on function public.league_invite_preview(text) to anon, authenticated;

commit;
