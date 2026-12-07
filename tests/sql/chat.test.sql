-- League chat (supabase-chat-1.sql): who can read and post, the text
-- checks, spam limits, reading and the unread flag, deletes, and who can
-- call what. The first part runs supabase-chat-1.sql twice, which commits
-- (the file has its own transaction), so it deletes its rows at the end.
-- The rest runs in one transaction and rolls back.

-- ---------- Running supabase-chat-1.sql twice keeps the chat ----------

insert into auth.users (id, email) values
  ('ce901000-0000-0000-0000-000000000001', 'chat-upgrade-1@example.com'),
  ('ce902000-0000-0000-0000-000000000002', 'chat-upgrade-2@example.com');
insert into public.leagues (name, type, owner_id, invite_code)
values ('Chat upgrade', 'classic', 'ce901000-0000-0000-0000-000000000001', 'CHATUP');
insert into public.league_members (league_id, user_id, join_value)
select id, u, 1000 from public.leagues,
  unnest(array['ce901000-0000-0000-0000-000000000001', 'ce902000-0000-0000-0000-000000000002']::uuid[]) u
where invite_code = 'CHATUP';
insert into public.league_messages (league_id, user_id, kind, body)
select id, 'ce901000-0000-0000-0000-000000000001', 'user', 'Still here' from public.leagues
where invite_code = 'CHATUP';
insert into public.league_chat_reads (user_id, league_id, last_seen_id)
select 'ce902000-0000-0000-0000-000000000002', m.league_id, m.id
from public.league_messages m join public.leagues l on l.id = m.league_id
where l.invite_code = 'CHATUP';

\ir ../../supabase-chat-1.sql
\ir ../../supabase-chat-1.sql

do $$ begin
  assert (select count(*) from public.league_messages m join public.leagues l on l.id = m.league_id
          where l.invite_code = 'CHATUP' and m.body = 'Still here') = 1, 'message kept';
  assert (select count(*) from public.league_chat_reads r join public.leagues l on l.id = r.league_id
          where l.invite_code = 'CHATUP') = 1, 'read marker kept';
  assert (select count(*) from pg_proc where proname = 'my_leagues') = 1, 'one my_leagues';
  assert pg_get_function_result('public.my_leagues()'::regprocedure)
         = 'TABLE(league_id bigint, name text, type text, is_owner boolean, member_count integer, '
           'colour text, emblem text, unread boolean)',
    'my_leagues keeps its columns and adds unread last: ' || pg_get_function_result('public.my_leagues()'::regprocedure);
  assert has_function_privilege('authenticated', 'public.my_leagues()', 'execute'), 'my_leagues granted again';
  assert not has_function_privilege('anon', 'public.my_leagues()', 'execute'), 'anon still cannot list leagues';
end $$;

delete from auth.users where id in ('ce901000-0000-0000-0000-000000000001', 'ce902000-0000-0000-0000-000000000002');

do $$ begin
  assert not exists (select 1 from public.leagues where invite_code = 'CHATUP'), 'upgrade rows cleaned up';
end $$;

-- ---------- The rest rolls back ----------

begin;

-- Players 1..8 (profiles come from the on_auth_user_created trigger),
-- named Chatter1..Chatter8. Player 1 is on Pro and owns the league;
-- 2, 3 and 7 are members, 4 never joins, 5 is kicked, 6 leaves.
-- Player 8 is used as the admin (not a member).
insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'ce-0000-0000-0000-00000000000e')::uuid, 'chat' || n || '@example.com'
from generate_series(1, 8) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ce-0000-0000-0000-00000000000e')::uuid $$;
update public.profiles set display_name = 'Chatter' || substr(id::text, 6, 1)
where id in (select pg_temp.u(n) from generate_series(1, 8) n);
insert into public.grants (user_id, tier) values (pg_temp.u(1), 'pro');
create function pg_temp.as_player(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'chat' || n || '@example.com')::text, false) $$;
create function pg_temp.as_admin() returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(8), 'email', 'pitchmarketadmin@gmail.com')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
-- Moves a player's messages p_secs seconds into the past (the whole test
-- runs at one now()), so the 3-second limit can be stepped past.
create function pg_temp.age(n int, p_secs int) returns void language sql security definer as
$$ update public.league_messages set created_at = created_at - make_interval(secs => p_secs)
   where user_id = pg_temp.u(n) $$;
-- Midnight today, UK time.
create function pg_temp.uk_midnight() returns timestamptz language sql stable as
$$ select date_trunc('day', now() at time zone 'Europe/London') at time zone 'Europe/London' $$;

-- Ids shared between blocks.
create temp table l (k text primary key, id bigint);
grant all on l to authenticated;

set role authenticated;

do $$ declare v_id bigint; v_code text; v_kick bigint; begin
  perform pg_temp.as_player(1);
  v_id := public.create_league('Chat', 'classic');
  insert into l values ('chat', v_id);
  v_code := public.league_detail(v_id) ->> 'invite_code';
  foreach v_kick in array array[2, 3, 5, 6, 7] loop
    perform pg_temp.as_player(v_kick::int);
    perform public.join_league(v_code);
  end loop;
  perform pg_temp.as_player(6);
  perform public.leave_league(v_id);
  perform pg_temp.as_player(1);
  select (m ->> 'member_id')::bigint into v_kick
  from jsonb_array_elements(public.league_detail(v_id) -> 'members') m
  where m ->> 'display_name' = 'Chatter5';
  perform public.kick_member(v_id, v_kick);
end $$;

-- ---------- Members ----------

do $$ declare v_id bigint := (select id from l where k = 'chat'); v_msg bigint; d jsonb; m jsonb; begin
  perform pg_temp.as_player(2);
  v_msg := public.league_chat_send(v_id, '  Hello league  ');
  insert into l values ('hello', v_msg);
  d := public.league_chat(v_id);
  assert (d ->> 'can_post')::boolean, 'members can post';
  assert jsonb_array_length(d -> 'messages') = 1, 'one message: ' || d::text;
  m := d -> 'messages' -> 0;
  assert (m ->> 'id')::bigint = v_msg, 'id';
  assert m ->> 'kind' = 'user', 'kind';
  assert m ->> 'name' = 'Chatter2', 'name: ' || m::text;
  assert (m ->> 'is_me')::boolean, 'author sees is_me';
  assert (m ->> 'can_delete')::boolean, 'author can delete';
  assert not (m ->> 'deleted')::boolean, 'not deleted';
  assert m ->> 'body' = 'Hello league', 'body trimmed: ' || m::text;
  assert (m ->> 'created_at')::timestamptz = now(), 'created_at';
  assert d::text !~ '0000-00000000000e' and d::text !~ '@example.com', 'no user ids or emails';

  perform pg_temp.as_player(3);
  m := public.league_chat(v_id) -> 'messages' -> 0;
  assert m ->> 'name' = 'Chatter2' and not (m ->> 'is_me')::boolean, 'other member: not mine';
  assert not (m ->> 'can_delete')::boolean, 'other member cannot delete';

  perform pg_temp.as_player(1);
  m := public.league_chat(v_id) -> 'messages' -> 0;
  assert not (m ->> 'is_me')::boolean and (m ->> 'can_delete')::boolean, 'owner can delete';
end $$;

-- Non-members, kicked and left members, signed out, a missing league.
do $$ declare v_id bigint := (select id from l where k = 'chat'); n int; e text; begin
  foreach n in array array[4, 5, 6] loop
    perform pg_temp.as_player(n);
    e := pg_temp.err(format('select public.league_chat(%s)', v_id));
    assert e = 'Not in this league.', 'player ' || n || ' reads: ' || e;
    e := pg_temp.err(format('select public.league_chat(%s, 0)', v_id));
    assert e = 'Not in this league.', 'player ' || n || ' reads after: ' || e;
    e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'hi'));
    assert e = 'Not in this league.', 'player ' || n || ' sends: ' || e;
  end loop;
  perform set_config('request.jwt.claims', '', false);
  e := pg_temp.err(format('select public.league_chat(%s)', v_id));
  assert e = 'Not in this league.', 'signed out reads: ' || e;
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'hi'));
  assert e = 'Not in this league.', 'signed out sends: ' || e;
  perform pg_temp.as_player(2);
  e := pg_temp.err('select public.league_chat(999999999)');
  assert e = 'Not in this league.', 'missing league: ' || e;
end $$;

-- ---------- Text checks ----------

do $$ declare v_id bigint := (select id from l where k = 'chat'); e text; begin
  perform pg_temp.as_player(3);
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, repeat('x', 281)));
  assert e = 'Messages are 1–280 characters.', '281 characters: ' || e;
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, '    '));
  assert e = 'Messages are 1–280 characters.', 'spaces only: ' || e;
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, E' \t\n '));
  assert e = 'Messages are 1–280 characters.', 'whitespace and control only: ' || e;
  e := pg_temp.err(format('select public.league_chat_send(%s, null)', v_id));
  assert e = 'Messages are 1–280 characters.', 'null: ' || e;
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'see www.x.com'));
  assert e = 'Links aren''t allowed in league chat.', 'www link: ' || e;
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'http://a'));
  assert e = 'Links aren''t allowed in league chat.', 'http link: ' || e;
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'what the FUCK was that'));
  assert e = 'Please keep it friendly.', 'blocked word: ' || e;
  -- A word that merely contains a blocked one passes.
  insert into l values ('scunthorpe', public.league_chat_send(v_id, 'Scunthorpe away on Tuesday'));
end $$;

reset role;
do $$ declare e text; t text; begin
  -- Cleaning: control characters removed, then trimmed.
  assert public.chat_text_ok(E'  a\u0007b\n  ') = 'ab', 'control characters removed and trimmed';
  assert public.chat_text_ok(repeat('é', 280)) = repeat('é', 280), '280 characters (not bytes) pass';
  -- Passes: numbers, mild words, words containing blocked ones.
  foreach t in array array['Up 5.8% today', 'It finished 2.1', 'Arsenal 3.0 Spurs, 0.5% down',
      'damn that was crap', 'Scunthorpe', 'Class act', 'Cocktail hour', 'Pakistan won',
      'A chink in the armour', 'Me and you', 'I.e. nothing', 'He is co-owner', 'Info on the UK'] loop
    e := pg_temp.err(format('select public.chat_text_ok(%L)', t));
    assert e = '(none)', 'passes "' || t || '": ' || e;
  end loop;
  -- Links.
  foreach t in array array['pitchmarket.com', 'go to x.co.uk now', 'HTTPS://x', 'Www.thing', 'bit.ly/abc',
      'join my discord.gg', 'site.info', 'my.app', 'thing.IO', 'a-b.net', 'cheap.xyz', 'fan.me', 'club.org',
      'https', 'shop.uk'] loop
    e := pg_temp.err(format('select public.chat_text_ok(%L)', t));
    assert e = 'Links aren''t allowed in league chat.', 'link "' || t || '": ' || e;
  end loop;
  -- Blocked words, any case, whole words.
  foreach t in array array['Fuck', 'fucking hell', 'you CUNT', 'motherfucker', 'retard', 'faggot!'] loop
    e := pg_temp.err(format('select public.chat_text_ok(%L)', t));
    assert e = 'Please keep it friendly.', 'blocked "' || t || '": ' || e;
  end loop;
  -- Invisible characters: a non-breaking space counts as a space and
  -- zero-width characters are removed, before trimming.
  assert public.chat_text_ok(E'\u00A0hi\u00A0there\u200B\uFEFF\u00A0') = 'hi there',
    'non-breaking spaces are spaces, zero-width characters removed';
  e := pg_temp.err(format('select public.chat_text_ok(%L)', E'\u00A0\u200B\u200C\u200D\u2060\uFEFF\u00A0'));
  assert e = 'Messages are 1–280 characters.', 'invisible characters only: ' || e;
  e := pg_temp.err(format('select public.chat_text_ok(%L)', E'fu\u200Bck off'));
  assert e = 'Please keep it friendly.', 'zero-width space inside a blocked word: ' || e;
  foreach t in array array[E'fu\u00ADck', E'fu\u200Eck', E'fu\u200Fck', E'fu\u180Eck', E'fu\u202Eck',
      E'fu\u2063ck', E'fu\u2066ck'] loop
    e := pg_temp.err(format('select public.chat_text_ok(%L)', t));
    assert e = 'Please keep it friendly.', 'invisible character inside a blocked word: ' || e;
  end loop;
  e := pg_temp.err(format('select public.chat_text_ok(%L)', E'see stake\u200B.bet'));
  assert e = 'Links aren''t allowed in league chat.', 'zero-width space inside a link: ' || e;
  -- More web address endings. A name with a letter anywhere is a link; a
  -- number is a link only before an ending of 3 or more letters.
  foreach t in array array['stake.bet', 'fan.tv', 'site.de', 'bet365.com', '888.com', 'go to 247.bet',
      'sky-bet2.co.uk', '123.net', '99.online', 'x.fr', 'x.eu', 'x.ai', 'x.to', 'x.ru',
      'x.biz', 'x.shop', 'x.live', 'x.site', 'x.online'] loop
    e := pg_temp.err(format('select public.chat_text_ok(%L)', t));
    assert e = 'Links aren''t allowed in league chat.', 'link "' || t || '": ' || e;
  end loop;
  foreach t in array array['price 3.co', 'Up 2.de', 'Up 1.to 2', 'Score 3.0 or 4.5',
      'Coon cheese on toast', 'spic and span'] loop
    e := pg_temp.err(format('select public.chat_text_ok(%L)', t));
    assert e = '(none)', 'passes "' || t || '": ' || e;
  end loop;
end $$;
set role authenticated;

-- ---------- Spam limits ----------

do $$ declare v_id bigint := (select id from l where k = 'chat'); e text; begin
  perform pg_temp.as_player(3);
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'Again'));
  assert e = 'Slow down a little.', 'second send at once: ' || e;
  perform pg_temp.age(3, 2);
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'Again'));
  assert e = 'Slow down a little.', 'second send 2 s later: ' || e;
  perform pg_temp.age(3, 2);
  insert into l values ('again', public.league_chat_send(v_id, 'Again'));
end $$;

reset role;
do $$ begin
  -- Two sends at once can't both pass the 3-second check.
  assert pg_get_functiondef('public.league_chat_send(bigint,text)'::regprocedure) ~ 'pg_advisory_xact_lock',
    'league_chat_send takes a per-player lock';
end $$;
set role authenticated;

-- ---------- Reading ----------

do $$ declare v_id bigint := (select id from l where k = 'chat'); d jsonb; begin
  perform pg_temp.as_player(2);
  d := public.league_chat(v_id, (select id from l where k = 'hello'));
  assert jsonb_array_length(d -> 'messages') = 2, 'only newer messages: ' || d::text;
  assert (d -> 'messages' -> 0 ->> 'id')::bigint = (select id from l where k = 'scunthorpe')
     and (d -> 'messages' -> 1 ->> 'id')::bigint = (select id from l where k = 'again'), 'oldest first';
  d := public.league_chat(v_id, (select id from l where k = 'again'));
  assert d -> 'messages' = '[]'::jsonb and (d ->> 'can_post')::boolean, 'nothing newer';
end $$;

-- Latest 50, up to 200 after an id, and system messages.
reset role;
insert into public.league_messages (league_id, user_id, kind, body, created_at)
select (select id from l where k = 'chat'), null, 'system', 'System ' || n, now() - interval '2 days'
from generate_series(1, 210) n;
insert into l select 'max', max(id) from public.league_messages where league_id = (select id from l where k = 'chat');
insert into l select 'min', min(id) from public.league_messages where league_id = (select id from l where k = 'chat');
set role authenticated;

do $$ declare v_id bigint := (select id from l where k = 'chat'); d jsonb; m jsonb;
  v_max bigint := (select id from l where k = 'max'); v_min bigint := (select id from l where k = 'min'); begin
  perform pg_temp.as_player(3);
  d := public.league_chat(v_id);
  assert jsonb_array_length(d -> 'messages') = 50, 'latest 50: ' || jsonb_array_length(d -> 'messages');
  assert (d -> 'messages' -> 49 ->> 'id')::bigint = v_max, 'newest last';
  assert (select bool_and((a ->> 'id')::bigint < (b ->> 'id')::bigint)
          from generate_series(0, 48) i,
               lateral (select d -> 'messages' -> i as a, d -> 'messages' -> (i + 1) as b) x), 'ascending ids';
  m := d -> 'messages' -> 0;
  assert m ->> 'kind' = 'system' and m -> 'name' = 'null'::jsonb, 'system message has no name: ' || m::text;
  assert not (m ->> 'is_me')::boolean and not (m ->> 'can_delete')::boolean, 'members cannot delete system posts';
  d := public.league_chat(v_id, 0);
  assert jsonb_array_length(d -> 'messages') = 200, 'up to 200 after an id';
  assert (d -> 'messages' -> 0 ->> 'id')::bigint = v_min, 'from the oldest after the id';
end $$;

-- ---------- Unread ----------

do $$ declare v_id bigint := (select id from l where k = 'chat'); begin
  perform pg_temp.as_player(2);
  perform public.league_chat(v_id);
  assert not (select unread from public.my_leagues() where league_id = v_id), 'read: not unread';
  -- Reading older messages doesn't move the marker back.
  perform public.league_chat(v_id, 0);
  assert not (select unread from public.my_leagues() where league_id = v_id), 'still read after an older page';

  perform pg_temp.age(3, 10);
  perform pg_temp.as_player(3);
  insert into l values ('three', public.league_chat_send(v_id, 'New from three'));
  perform pg_temp.as_player(2);
  assert (select unread from public.my_leagues() where league_id = v_id), 'another member''s message: unread';
  perform public.league_chat(v_id, (select id from l where k = 'max'));
  assert not (select unread from public.my_leagues() where league_id = v_id), 'read with p_after: not unread';

  perform pg_temp.age(2, 10);
  insert into l values ('two', public.league_chat_send(v_id, 'New from two'));
  assert not (select unread from public.my_leagues() where league_id = v_id), 'own message: not unread';
  perform pg_temp.as_player(3);
  assert (select unread from public.my_leagues() where league_id = v_id), 'for the other member: unread';
  perform public.league_chat(v_id);
  assert not (select unread from public.my_leagues() where league_id = v_id), 'player 3 read it';

  -- A message deleted before it's seen doesn't count.
  perform pg_temp.as_player(1);
  insert into l values ('owner', public.league_chat_send(v_id, 'From the owner'));
  perform public.league_chat_delete((select id from l where k = 'owner'));
  perform pg_temp.as_player(3);
  assert not (select unread from public.my_leagues() where league_id = v_id), 'deleted message: not unread';
end $$;

-- ---------- Deletes ----------

do $$ declare v_id bigint := (select id from l where k = 'chat'); v_three bigint := (select id from l where k = 'three');
  e text; m jsonb; n int; begin
  perform pg_temp.as_player(2);
  e := pg_temp.err(format('select public.league_chat_delete(%s)', v_three));
  assert e = 'You can''t delete that message.', 'non-author member: ' || e;
  foreach n in array array[4, 5, 6] loop
    perform pg_temp.as_player(n);
    e := pg_temp.err(format('select public.league_chat_delete(%s)', v_three));
    assert e = 'You can''t delete that message.', 'player ' || n || ': ' || e;
  end loop;
  perform set_config('request.jwt.claims', '', false);
  e := pg_temp.err(format('select public.league_chat_delete(%s)', v_three));
  assert e = 'You can''t delete that message.', 'signed out: ' || e;
  perform pg_temp.as_player(2);
  e := pg_temp.err('select public.league_chat_delete(999999999)');
  assert e = 'You can''t delete that message.', 'missing message: ' || e;

  perform pg_temp.as_player(3);
  perform public.league_chat_delete(v_three);
  perform pg_temp.as_player(2);
  select x into m from jsonb_array_elements(public.league_chat(v_id) -> 'messages') x
  where (x ->> 'id')::bigint = v_three;
  assert (m ->> 'deleted')::boolean, 'deleted: ' || m::text;
  assert m ? 'body' and m -> 'body' = 'null'::jsonb, 'no body: ' || m::text;
  assert not (m ->> 'can_delete')::boolean, 'nothing left to delete';

  -- The owner deletes another member's message; deleting again changes nothing.
  perform pg_temp.as_player(1);
  perform public.league_chat_delete((select id from l where k = 'two'));
  perform pg_temp.as_player(2);
  perform public.league_chat_delete((select id from l where k = 'two'));
  -- The admin (not a member) deletes any message.
  perform pg_temp.as_admin();
  perform public.league_chat_delete((select id from l where k = 'hello'));
end $$;

reset role;
do $$ begin
  assert (select deleted_by = pg_temp.u(3) and deleted_at = now() from public.league_messages
          where id = (select id from l where k = 'three')), 'author stamped';
  assert (select deleted_by = pg_temp.u(1) from public.league_messages
          where id = (select id from l where k = 'two')), 'owner stamped, kept on a second delete';
  assert (select deleted_by = pg_temp.u(8) from public.league_messages
          where id = (select id from l where k = 'hello')), 'admin stamped';
  assert (select body = 'New from three' from public.league_messages
          where id = (select id from l where k = 'three')), 'the text is kept in the table';
end $$;

-- ---------- Daily limit (UK day) ----------

-- Player 7 has 99 messages today (from UK midnight).
insert into public.league_messages (league_id, user_id, kind, body, created_at)
select (select id from l where k = 'chat'), pg_temp.u(7), 'user', 'Earlier ' || n, pg_temp.uk_midnight()
from generate_series(1, 99) n;
set role authenticated;

do $$ declare v_id bigint := (select id from l where k = 'chat'); e text; begin
  perform pg_temp.as_player(7);
  perform public.league_chat_send(v_id, 'Number 100');
end $$;

reset role;
update public.league_messages set created_at = pg_temp.uk_midnight() where user_id = pg_temp.u(7);
set role authenticated;

do $$ declare v_id bigint := (select id from l where k = 'chat'); e text; begin
  perform pg_temp.as_player(7);
  e := pg_temp.err(format('select public.league_chat_send(%s, %L)', v_id, 'Number 101'));
  assert e = 'That''s the limit of 100 messages today.', '101st today: ' || e;
end $$;

-- Yesterday's (before UK midnight) don't count.
reset role;
update public.league_messages set created_at = pg_temp.uk_midnight() - interval '1 second'
where user_id = pg_temp.u(7);
set role authenticated;

do $$ declare v_id bigint := (select id from l where k = 'chat'); begin
  perform pg_temp.as_player(7);
  perform public.league_chat_send(v_id, 'A new day');
end $$;

-- ---------- Access ----------

do $$ declare n bigint; begin
  perform pg_temp.as_player(2);
  begin
    select count(*) into n from public.league_messages;
    assert n = 0, 'players read no messages directly';
  exception when insufficient_privilege then null;
  end;
  begin
    select count(*) into n from public.league_chat_reads;
    assert n = 0, 'players read no read markers directly';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

do $$ declare f text; begin
  foreach f in array array['public.league_chat(bigint,bigint)', 'public.league_chat_send(bigint,text)',
      'public.league_chat_delete(bigint)', 'public.chat_text_ok(text)', 'public.my_leagues()'] loop
    assert not has_function_privilege('anon', f, 'execute'), 'anon cannot execute ' || f;
  end loop;
  foreach f in array array['public.league_chat(bigint,bigint)', 'public.league_chat_send(bigint,text)',
      'public.league_chat_delete(bigint)', 'public.my_leagues()'] loop
    assert has_function_privilege('authenticated', f, 'execute'), 'players can execute ' || f;
  end loop;
  assert not has_function_privilege('authenticated', 'public.chat_text_ok(text)', 'execute'), 'chat_text_ok is internal';
  foreach f in array array['public.league_messages', 'public.league_chat_reads'] loop
    assert not has_table_privilege('anon', f, 'select') and not has_table_privilege('authenticated', f, 'select')
       and not has_table_privilege('authenticated', f, 'insert'), 'no direct access to ' || f;
    assert (select relrowsecurity from pg_class where oid = f::regclass), 'RLS on ' || f;
  end loop;
  assert not has_sequence_privilege('authenticated', 'public.league_messages_id_seq', 'usage'), 'no sequence access';
end $$;

rollback;
