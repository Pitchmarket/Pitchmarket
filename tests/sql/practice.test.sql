-- Practice game limits: practice_limit, my_practice, start_practice and the
-- practice_games table. Runs in one transaction and rolls back.
-- Games from "last week" are inserted 8 days back, which is before this
-- UK week's Monday whatever day the test runs on.
begin;

insert into auth.users (id, email) values
  ('c1000000-0000-0000-0000-000000000001', 'pfree@example.com'),
  ('c2000000-0000-0000-0000-000000000002', 'ppro@example.com'),
  ('c3000000-0000-0000-0000-000000000003', 'pult@example.com');
insert into public.grants (user_id, tier) values
  ('c2000000-0000-0000-0000-000000000002', 'pro'),
  ('c3000000-0000-0000-0000-000000000003', 'ultimate');

create function pg_temp.as_user(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', ('c' || n || '000000-0000-0000-0000-00000000000' || n)::uuid, 'role', 'authenticated')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
-- The date of the next UK Monday, worked out independently.
create function pg_temp.next_monday() returns text language sql as
$$ select to_char(((now() at time zone 'Europe/London')::date + (8 - extract(isodow from now() at time zone 'Europe/London')::int)), 'YYYY-MM-DD') $$;

do $$ begin
  assert public.practice_limit('free') = 1 and public.practice_limit('pro') = 5
     and public.practice_limit('ultimate') = 10, 'limits by plan';
end $$;

-- Free player: one start, then blocked with the next Monday.
set role authenticated;
do $$ declare r jsonb; begin
  perform pg_temp.as_user(1);
  r := public.my_practice();
  assert r = jsonb_build_object('limit', 1, 'used', 0, 'left', 1, 'resets', pg_temp.next_monday()), 'free before: ' || r;
  r := public.start_practice();
  assert r = '{"ok": true, "left": 0}', 'free first start: ' || r;
  r := public.start_practice();
  assert r = jsonb_build_object('ok', false, 'left', 0, 'resets', pg_temp.next_monday()), 'free second start: ' || r;
  assert (public.my_practice() ->> 'used')::int = 1 and (public.my_practice() ->> 'left')::int = 0, 'free after';
end $$;
reset role;
do $$ begin
  assert (select count(*) from public.practice_games where user_id = 'c1000000-0000-0000-0000-000000000001') = 1,
    'blocked start records nothing';
  assert pg_temp.next_monday()::date > current_date - 1 and extract(isodow from pg_temp.next_monday()::date) = 1, 'resets is a Monday';
end $$;

-- Pro 5, ultimate 10.
set role authenticated;
do $$ declare r jsonb; begin
  perform pg_temp.as_user(2);
  for i in 1..5 loop
    r := public.start_practice();
    assert (r ->> 'ok')::boolean and (r ->> 'left')::int = 5 - i, 'pro start ' || i || ': ' || r;
  end loop;
  assert not (public.start_practice() ->> 'ok')::boolean, 'pro sixth blocked';
  perform pg_temp.as_user(3);
  for i in 1..10 loop
    r := public.start_practice();
    assert (r ->> 'ok')::boolean and (r ->> 'left')::int = 10 - i, 'ultimate start ' || i || ': ' || r;
  end loop;
  assert not (public.start_practice() ->> 'ok')::boolean, 'ultimate eleventh blocked';
  assert public.my_practice() ->> 'limit' = '10', 'ultimate limit';
end $$;
reset role;

-- Games from last week don't count.
insert into public.practice_games (user_id, started_at)
select 'c1000000-0000-0000-0000-000000000001', now() - interval '8 days' from generate_series(1, 3);
delete from public.practice_games where user_id = 'c1000000-0000-0000-0000-000000000001' and started_at > now() - interval '1 day';
set role authenticated;
do $$ declare r jsonb; begin
  perform pg_temp.as_user(1);
  r := public.my_practice();
  assert (r ->> 'used')::int = 0 and (r ->> 'left')::int = 1, 'last week does not count: ' || r;
  assert (public.start_practice() ->> 'ok')::boolean, 'start allowed after last week''s games';
  assert not (public.start_practice() ->> 'ok')::boolean, 'then blocked again';
end $$;
reset role;

-- The week boundary: a calendar UK week, not a rolling 7 days. The week
-- start is computed the same way as in the functions, so this holds on any
-- weekday. One minute before it is (almost always) well within the last 7
-- days, yet must not count; one minute after it (or now, if that is
-- earlier) must.
insert into auth.users (id, email) values ('c4000000-0000-0000-0000-000000000004', 'pweek@example.com');
do $$ declare
  ws timestamptz := date_trunc('week', now() at time zone 'Europe/London') at time zone 'Europe/London';
begin
  insert into public.practice_games (user_id, started_at)
  values ('c4000000-0000-0000-0000-000000000004', ws - interval '1 minute');
  assert ws - interval '1 minute' > now() - interval '7 days'
    or extract(isodow from now() at time zone 'Europe/London') = 7, 'boundary game is inside a rolling 7 days';
end $$;
set role authenticated;
do $$ declare r jsonb; begin
  perform pg_temp.as_user(4);
  r := public.my_practice();
  assert (r ->> 'used')::int = 0 and (r ->> 'left')::int = 1, 'game just before Monday 00:00 does not count: ' || r;
end $$;
reset role;
do $$ declare
  ws timestamptz := date_trunc('week', now() at time zone 'Europe/London') at time zone 'Europe/London';
begin
  insert into public.practice_games (user_id, started_at)
  values ('c4000000-0000-0000-0000-000000000004', least(ws + interval '1 minute', now()));
end $$;
set role authenticated;
do $$ declare r jsonb; begin
  perform pg_temp.as_user(4);
  r := public.my_practice();
  assert (r ->> 'used')::int = 1 and (r ->> 'left')::int = 0, 'game just after Monday 00:00 counts: ' || r;
  assert not (public.start_practice() ->> 'ok')::boolean, 'and blocks a free player';
end $$;
reset role;

-- Signed out, anon, and direct table access.
set role authenticated;
do $$ declare e text; begin
  perform set_config('request.jwt.claims', '{}', false);
  e := pg_temp.err('select public.my_practice()');
  assert e = 'Sign in required', 'signed out my_practice: ' || e;
  e := pg_temp.err('select public.start_practice()');
  assert e = 'Sign in required', 'signed out start_practice: ' || e;
  perform pg_temp.as_user(1);
  e := pg_temp.err('select count(*) from public.practice_games');
  assert e like 'permission denied%', 'players can''t read the table: ' || e;
  e := pg_temp.err('insert into public.practice_games (user_id) values (auth.uid())');
  assert e like 'permission denied%', 'players can''t insert: ' || e;
  e := pg_temp.err('delete from public.practice_games');
  assert e like 'permission denied%', 'players can''t delete: ' || e;
  e := pg_temp.err('select public.practice_limit(''pro'')');
  assert e like 'permission denied%', 'players can''t call practice_limit: ' || e;
end $$;
reset role;

set role anon;
do $$ declare e text; begin
  e := pg_temp.err('select public.my_practice()');
  assert e like 'permission denied%', 'anon my_practice: ' || e;
  e := pg_temp.err('select public.start_practice()');
  assert e like 'permission denied%', 'anon start_practice: ' || e;
  e := pg_temp.err('select count(*) from public.practice_games');
  assert e like 'permission denied%', 'anon table: ' || e;
end $$;
reset role;

do $$ begin perform set_config('request.jwt.claims', '', false); end $$;
rollback;
