-- Free leagues (supabase-leagues-3.sql): everyone can own leagues (Free 1,
-- Pro 3, Ultimate 5), downgrades keep what they own, and the anon-callable
-- invite preview. The file runs twice first (it has its own transaction);
-- the rest runs in one transaction and rolls back.

\ir ../../supabase-leagues-3.sql
\ir ../../supabase-leagues-3.sql

begin;

insert into auth.users (id, email)
select (lpad(n::text, 6, '0') || 'dd-0000-0000-0000-00000000000d')::uuid, 'f' || n || '@example.com'
from generate_series(1, 30) n;
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'dd-0000-0000-0000-00000000000d')::uuid $$;
-- 2 Pro, 3 Ultimate, 4 Ultimate; the rest are free.
insert into public.grants (user_id, tier) values
  (pg_temp.u(2), 'pro'), (pg_temp.u(3), 'ultimate'), (pg_temp.u(4), 'ultimate');
create function pg_temp.as_player(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'f' || n || '@example.com')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;

create temp table l (k text primary key, id bigint);
grant all on l to authenticated;

set role authenticated;

-- Free: 1.
do $$ declare e text; begin
  perform pg_temp.as_player(1);
  insert into l values ('free', public.create_league('Free one', 'classic'));
  e := pg_temp.err($q$ select public.create_league('Free two', 'h2h') $q$);
  assert e like 'You can own up to 1 league on your plan.%', 'free 2nd: ' || e;
  assert e not like '%1 leagues%', 'singular: ' || e;
end $$;

-- Pro: 3.
do $$ declare e text; begin
  perform pg_temp.as_player(2);
  perform public.create_league('P1', 'classic');
  perform public.create_league('P2', 'classic');
  perform public.create_league('P3', 'h2h');
  e := pg_temp.err($q$ select public.create_league('P4', 'classic') $q$);
  assert e like 'You can own up to 3 leagues on your plan.%', 'pro 4th: ' || e;
end $$;

-- Ultimate: 5.
do $$ declare e text; begin
  perform pg_temp.as_player(3);
  for i in 1..5 loop perform public.create_league('U' || i, 'classic'); end loop;
  e := pg_temp.err($q$ select public.create_league('U6', 'classic') $q$);
  assert e like 'You can own up to 5 leagues on your plan.%', 'ultimate 6th: ' || e;
end $$;

-- Downgrade from Ultimate with 5 leagues: all kept, no more created.
reset role;
delete from public.grants where user_id = pg_temp.u(3);
set role authenticated;
do $$ declare e text; begin
  perform pg_temp.as_player(3);
  e := pg_temp.err($q$ select public.create_league('After', 'classic') $q$);
  assert e like 'You can own up to 1 league on your plan.%', 'downgraded: ' || e;
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.leagues where owner_id = pg_temp.u(3)) = 5, 'all five kept';
end $$;

-- Other create rules are unchanged.
do $$ declare e text; begin
  perform pg_temp.as_player(5);
  e := pg_temp.err($q$ select public.create_league('X', 'other') $q$);
  assert e = 'Choose Classic or H2H.', 'type: ' || e;
  e := pg_temp.err($q$ select public.create_league('   ', 'classic') $q$);
  assert e = 'League names are 1–40 characters.', 'name: ' || e;
end $$;

-- Preview.
reset role;
do $$ declare v_code text; r jsonb; begin
  select invite_code into v_code from public.leagues where id = (select id from l where k = 'free');
  r := public.league_invite_preview(v_code);
  assert r = jsonb_build_object('name', 'Free one', 'type', 'classic', 'members', 1, 'full', false), 'preview: ' || r::text;
  assert public.league_invite_preview(lower(v_code)) = r, 'lowercase';
  assert public.league_invite_preview(E'  ' || lower(v_code) || E' \n') = r, 'padded';
  assert public.league_invite_preview('ZZZZZZZZ') is null, 'unknown';
  assert public.league_invite_preview(null) is null, 'null code';
  assert public.league_invite_preview('') is null, 'empty code';
  -- A member who left is not counted; 19 more fills it to 20.
  insert into public.league_members (league_id, user_id, join_value, left_at)
  values ((select id from l where k = 'free'), pg_temp.u(6), 0, now());
  assert (public.league_invite_preview(v_code)->>'members')::int = 1, 'left not counted';
  insert into public.league_members (league_id, user_id, join_value)
  select (select id from l where k = 'free'), pg_temp.u(n), 0 from generate_series(7, 25) n;
  r := public.league_invite_preview(v_code);
  assert (r->>'members')::int = 20 and (r->>'full')::boolean, 'full at 20: ' || r::text;
end $$;

-- Anon can call it and sees only name/type/members/full.
set role anon;
do $$ declare v_code text; r jsonb; begin
  reset role;
  select invite_code into v_code from public.leagues where id = (select id from l where k = 'free');
  set local role anon;
  r := public.league_invite_preview(v_code);
  assert r is not null, 'anon preview';
  assert (select array_agg(k order by k) from jsonb_object_keys(r) k) = array['full','members','name','type'], 'keys: ' || r::text;
  assert not r::text like '%owner%' and not r::text like '%user%', 'no owner or member keys';
end $$;
reset role;

do $$ begin
  assert has_function_privilege('anon', 'public.league_invite_preview(text)', 'execute'), 'anon can preview';
  assert has_function_privilege('authenticated', 'public.league_invite_preview(text)', 'execute'), 'players can preview';
  assert not has_function_privilege('anon', 'public.create_league(text,text)', 'execute'), 'anon cannot create';
  assert has_function_privilege('authenticated', 'public.create_league(text,text)', 'execute'), 'players can create';
end $$;

rollback;
