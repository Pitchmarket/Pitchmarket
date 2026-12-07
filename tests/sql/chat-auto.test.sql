-- League chat automatic posts (supabase-chat-1.sql): close_matchweeks
-- posts each scored week's result into every league with 2 or more current
-- members, once; nothing for a void week; a failure in the posts never
-- undoes the scoring. Also admin_recent_chat. Runs in one transaction and
-- rolls back, so it leaves nothing behind.
begin;

-- Players 1..11: 1 Sam, 2 Ann, 3 Bob, 4 Cy, 5 Dee, 6 Eve, 7 Gus, 8 Hal,
-- 9 Ivy, 10 Jo, 11 is the admin (in no league).
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ca-0000-0000-0000-00000000000c')::uuid, 'auto' || n || '@example.com'
from generate_series(1, 11) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ca-0000-0000-0000-00000000000c')::uuid $$;
update public.profiles p set display_name = v.name
from (values (1, 'Sam'), (2, 'Ann'), (3, 'Bob'), (4, 'Cy'), (5, 'Dee'), (6, 'Eve'), (7, 'Gus'),
            (8, 'Hal'), (9, 'Ivy'), (10, 'Jo'), (11, 'Admin')) v(n, name)
where p.id = pg_temp.u(v.n);
create function pg_temp.as_player(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'auto' || n || '@example.com')::text, false) $$;
create function pg_temp.as_admin() returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(11), 'email', 'pitchmarketadmin@gmail.com')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
-- A London wall-clock time as a timestamptz.
create function pg_temp.uk(p text) returns timestamptz language sql immutable as
$$ select p::timestamp at time zone 'Europe/London' $$;

create temp table l (k text primary key, id bigint);
grant all on l to authenticated;
-- A league whose members joined on Mon 1 Dec 2025 (the first is the owner).
create function pg_temp.league(p_key text, p_type text, p_members int[]) returns bigint language plpgsql as $$
declare v_id bigint;
begin
  insert into public.leagues (name, type, owner_id, invite_code)
  values ('League ' || p_key, p_type, pg_temp.u(p_members[1]), upper(substr(md5('auto' || p_key), 1, 6)))
  returning id into v_id;
  insert into public.league_members (league_id, user_id, joined_at, join_value)
  select v_id, pg_temp.u(m), pg_temp.uk('2025-12-01 10:00'), 1000 from unnest(p_members) m;
  insert into l values (p_key, v_id);
  return v_id;
end $$;
-- A pending fixture in the current season (away null: past self).
create function pg_temp.fx(p_key text, p_week date, p_home int, p_away int) returns void language sql as $$
  insert into public.h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user)
  values ((select id from l where k = p_key), public.season_start(), p_week, 1, pg_temp.u(p_home),
          case when p_away is null then null else pg_temp.u(p_away) end)
$$;
-- A league's automatic posts, oldest first.
create function pg_temp.posts(p_key text) returns text[] language sql as $$
  select coalesce(array_agg(g.body order by g.id), '{}')
  from public.league_messages g
  where g.league_id = (select id from l where k = p_key) and g.kind = 'system' and g.user_id is null
$$;

-- ---------- Season, snapshots, leagues ----------
-- Season starts Saturday 29 Nov 2025, so the first matchweek ends Sunday
-- 7 Dec. No snapshots for Sunday 30 Nov, so that week is void; the week to
-- Sunday 14 Dec is scored.
insert into public.site_settings (key, value)
values ('season', '{"start":"2025-11-29T12:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;

-- Week to 14 Dec: Sam +6.2, Ann, Bob and Cy +3.0, Dee -1.25, Eve 0,
-- Gus and Hal 0, Ivy +2.0, Jo +1.0.
insert into public.portfolio_snapshots (user_id, day, value)
select pg_temp.u(n), '2025-12-07', 1000 from generate_series(1, 10) n;
insert into public.portfolio_snapshots (user_id, day, value) values
  (pg_temp.u(1), '2025-12-14', 1062), (pg_temp.u(2), '2025-12-14', 1030), (pg_temp.u(3), '2025-12-14', 1030),
  (pg_temp.u(4), '2025-12-14', 1030), (pg_temp.u(5), '2025-12-14', 987.5), (pg_temp.u(6), '2025-12-14', 1000),
  (pg_temp.u(7), '2025-12-14', 1000), (pg_temp.u(8), '2025-12-14', 1000), (pg_temp.u(9), '2025-12-14', 1020),
  (pg_temp.u(10), '2025-12-14', 1010);

-- Classic leagues:
--   C:  Sam, Ann, Bob                  -> Sam alone
--   T2: Ann, Bob, Dee                  -> Ann and Bob tie
--   T3: Cy, Bob, Ann, Dee              -> three tie
--   N:  Dee, plus Eve who joined Wednesday 10 Dec (doesn't count that week)
--   S:  Sam alone                      -> no post
--   K:  Sam, plus Ann who was kicked   -> one current member, no post
select pg_temp.league('C', 'classic', array[1, 2, 3]);
select pg_temp.league('T2', 'classic', array[2, 3, 5]);
select pg_temp.league('T3', 'classic', array[4, 3, 2, 5]);
select pg_temp.league('N', 'classic', array[5]);
insert into public.league_members (league_id, user_id, joined_at, join_value)
values ((select id from l where k = 'N'), pg_temp.u(6), pg_temp.uk('2025-12-10 10:00'), 1000);
select pg_temp.league('S', 'classic', array[1]);
select pg_temp.league('K', 'classic', array[1, 2]);
update public.league_members set left_at = pg_temp.uk('2025-12-12 10:00'), kicked = true
where league_id = (select id from l where k = 'K') and user_id = pg_temp.u(2);

-- H2H league H: Dee, Sam, Ann, Bob, Cy, Ivy, Jo, Gus, Hal. Week to 14 Dec:
--   Dee v Sam   -> Sam (away) wins
--   Ann v Bob   -> draw
--   Cy v past self (a bye)             -> left out
--   Gus v Hal, both left Wednesday     -> no scores, left out
--   Ivy v Jo, Jo left Wednesday        -> Ivy beats her own last week (0%)
-- Its fixtures for the void week to 7 Dec become void.
select pg_temp.league('H', 'h2h', array[5, 1, 2, 3, 4, 9, 10, 7, 8]);
update public.league_members set left_at = pg_temp.uk('2025-12-10 10:00')
where league_id = (select id from l where k = 'H') and user_id in (pg_temp.u(7), pg_temp.u(8), pg_temp.u(10));
select pg_temp.fx('H', '2025-12-07', 5, 1), pg_temp.fx('H', '2025-12-07', 2, 3);
select pg_temp.fx('H', '2025-12-14', 5, 1), pg_temp.fx('H', '2025-12-14', 2, 3), pg_temp.fx('H', '2025-12-14', 4, null),
       pg_temp.fx('H', '2025-12-14', 7, 8), pg_temp.fx('H', '2025-12-14', 9, 10);

-- ---------- Closing two weeks at once posts once, for the scored week ----------

do $$ begin
  assert public.close_matchweeks(pg_temp.uk('2025-12-15 03:23')) = 2, 'closes the weeks to 7 and 14 Dec';
  assert (select status from public.matchweeks where week_end = '2025-12-07') = 'void', 'week to 7 Dec void';
  assert (select status from public.matchweeks where week_end = '2025-12-14') = 'scored', 'week to 14 Dec scored';

  assert pg_temp.posts('C') = array['Week ending 14 Dec: Sam topped the league with +6.2%.'],
    'Classic post: ' || pg_temp.posts('C')::text;
  assert pg_temp.posts('T2') = array['Week ending 14 Dec: Ann and Bob topped the league with +3.0%.'],
    'two tied: ' || pg_temp.posts('T2')::text;
  assert pg_temp.posts('T3') = array['Week ending 14 Dec: Ann, Bob and Cy topped the league with +3.0%.'],
    'three tied: ' || pg_temp.posts('T3')::text;
  assert pg_temp.posts('N') = array['Week ending 14 Dec: Dee topped the league with -1.3%.'],
    'a late joiner does not count, and a negative score: ' || pg_temp.posts('N')::text;
  assert pg_temp.posts('S') = '{}', 'a league with one member gets no post';
  assert pg_temp.posts('K') = '{}', 'a league with one current member (one kicked) gets no post';
  assert pg_temp.posts('H') = array['Week ending 14 Dec results: Sam beat Dee, Ann drew with Bob, Ivy beat Jo.'],
    'H2H post: ' || pg_temp.posts('H')::text;
  assert (select count(*) from public.league_messages g join l on l.id = g.league_id) = 5,
    'nothing for the void week: five posts in all';
  assert (select bool_and(g.kind = 'system' and g.user_id is null and g.deleted_at is null)
          from public.league_messages g join l on l.id = g.league_id), 'posts are system posts with no author';
end $$;

-- ---------- Running again posts nothing new ----------

do $$ declare v_before text; begin
  select string_agg(g::text, ';' order by g.id) into v_before from public.league_messages g;
  assert public.close_matchweeks(pg_temp.uk('2025-12-15 03:23')) = 0, 'second run closes nothing';
  assert public.close_matchweeks(pg_temp.uk('2025-12-15 09:00')) = 0, 'later run closes nothing';
  -- Even called directly, each league's week is posted once, and a void
  -- week or a week not closed posts nothing.
  assert public.chat_week_posts('2025-12-14') = 0, 'week to 14 Dec already posted';
  assert public.chat_week_posts('2025-12-07') = 0, 'void week posts nothing';
  assert public.chat_week_posts('2025-12-21') = 0, 'a week not closed posts nothing';
  assert (select string_agg(g::text, ';' order by g.id) from public.league_messages g) = v_before,
    'no new posts';
end $$;

-- Members read the post through league_chat with no name.
set role authenticated;
do $$ declare v jsonb; begin
  perform pg_temp.as_player(2);
  v := public.league_chat((select id from l where k = 'C'));
  assert jsonb_array_length(v -> 'messages') = 1, 'one message: ' || v::text;
  assert v #>> '{messages,0,kind}' = 'system' and v #> '{messages,0,name}' = 'null'::jsonb
     and v #>> '{messages,0,body}' = 'Week ending 14 Dec: Sam topped the league with +6.2%.',
    'members see the post: ' || v::text;
end $$;
reset role;

-- ---------- A failure in the posts never undoes the scoring ----------
-- Week to 21 Dec: snapshots for everyone; the messages table is renamed
-- away, so the posts fail.
insert into public.portfolio_snapshots (user_id, day, value)
select pg_temp.u(n), '2025-12-21', 1100 from generate_series(1, 10) n;
alter table public.league_messages rename to league_messages_away;

do $$ begin
  -- The swallowed failure is logged as a warning; keep the test output quiet.
  perform set_config('client_min_messages', 'error', true);
  assert public.close_matchweeks(pg_temp.uk('2025-12-22 03:23')) = 1, 'week to 21 Dec still closes';
  assert (select status from public.matchweeks where week_end = '2025-12-21') = 'scored', 'week to 21 Dec scored';
  assert (select count(*) from public.player_week_scores where week_end = '2025-12-21') = 10, 'week scores written';
  assert exists (select 1 from public.h2h_fixtures
                 where league_id = (select id from l where k = 'H') and week_end = '2025-12-21')
     and not exists (select 1 from public.h2h_fixtures
                     where league_id = (select id from l where k = 'H') and week_end = '2025-12-21'
                       and status = 'pending'), 'H2H week to 21 Dec still scored';
end $$;

alter table public.league_messages_away rename to league_messages;
do $$ begin
  assert (select count(*) from public.league_messages g join l on l.id = g.league_id) = 5,
    'no posts for the failed week';
  -- The failed week isn't marked as posted.
  assert public.chat_week_posts('2025-12-21') = 5, 'the failed week can still be posted by hand';
end $$;

-- ---------- admin_recent_chat ----------

set role authenticated;
do $$ declare v jsonb; v_c bigint := (select id from l where k = 'C'); v_del bigint; e text; begin
  perform pg_temp.as_player(1);
  perform public.league_chat_send(v_c, 'Good week');
  perform pg_temp.as_player(2);
  v_del := public.league_chat_send(v_c, 'Delete me');
  perform public.league_chat_delete(v_del);

  perform pg_temp.as_player(2);
  e := pg_temp.err('select public.admin_recent_chat()');
  assert e = 'Not authorized', 'a player cannot read all chat: ' || e;

  perform pg_temp.as_admin();
  v := public.admin_recent_chat(3);
  assert jsonb_array_length(v) = 3, 'limit respected: ' || v::text;
  assert v -> 0 = jsonb_build_object('id', v_del, 'league_name', 'League C', 'name', 'Ann', 'body', null,
                                     'deleted', true, 'created_at', v -> 0 -> 'created_at'),
    'newest first; a deleted message has no body: ' || (v -> 0)::text;
  assert v -> 1 ->> 'name' = 'Sam' and v -> 1 ->> 'body' = 'Good week' and v -> 1 ->> 'deleted' = 'false'
     and v -> 1 ->> 'league_name' = 'League C', 'a player''s message: ' || (v -> 1)::text;
  assert v -> 2 -> 'name' = 'null'::jsonb and v -> 2 ->> 'body' like 'Week ending 21 Dec%',
    'an automatic post has no name: ' || (v -> 2)::text;
  assert (v -> 0 ->> 'id')::bigint > (v -> 1 ->> 'id')::bigint, 'ids descending';
  assert (v -> 0 ->> 'created_at') is not null, 'created_at given';
  assert jsonb_array_length(public.admin_recent_chat()) >= 11, 'default limit returns the rest';
end $$;
reset role;

-- ---------- Who can call what ----------

do $$ begin
  assert not has_function_privilege('anon', 'public.admin_recent_chat(integer)', 'execute'), 'anon cannot read all chat';
  assert has_function_privilege('authenticated', 'public.admin_recent_chat(integer)', 'execute'),
    'signed-in callers can (admin only, checked inside)';
  assert not has_function_privilege('anon', 'public.chat_week_posts(date)', 'execute')
     and not has_function_privilege('authenticated', 'public.chat_week_posts(date)', 'execute'),
    'chat_week_posts is internal';
  assert not has_function_privilege('authenticated', 'public.close_matchweeks(timestamptz)', 'execute')
     and has_function_privilege('service_role', 'public.close_matchweeks(timestamptz)', 'execute'),
    'close_matchweeks still job-only';
  assert not has_table_privilege('authenticated', 'public.chat_week_posts_done', 'select')
     and not has_table_privilege('anon', 'public.chat_week_posts_done', 'select')
     and not has_table_privilege('authenticated', 'public.chat_week_posts_done', 'insert'),
    'no direct access to chat_week_posts_done';
  assert (select relrowsecurity from pg_class where oid = 'public.chat_week_posts_done'::regclass),
    'RLS on chat_week_posts_done';
end $$;

rollback;
