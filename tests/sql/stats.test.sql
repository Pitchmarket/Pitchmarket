-- Visitor stats (supabase-stats-1.sql): log_visit and admin_visitor_stats.
-- Runs in one transaction and rolls back.
begin;

insert into auth.users (id, email) values
  ('d1000000-0000-0000-0000-000000000001', 'reg@example.com'),
  ('d2000000-0000-0000-0000-000000000002', 'drift@example.com'),
  ('d3000000-0000-0000-0000-000000000003', 'hidden@example.com'),
  ('dd000000-0000-0000-0000-0000000000dd', 'pitchmarketadmin@gmail.com');
update public.profiles set display_name = 'Reg <b>' where id = 'd1000000-0000-0000-0000-000000000001';
update public.profiles set display_name = 'Drift'   where id = 'd2000000-0000-0000-0000-000000000002';
update public.profiles set hidden_from_leaderboard = true where id = 'd3000000-0000-0000-0000-000000000003';

create function pg_temp.as_user(p_id text, p_email text) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', p_id, 'email', p_email, 'role', 'authenticated')::text, false) $$;
create function pg_temp.as_anon() returns void language sql as
$$ select set_config('request.jwt.claims', '{}', false) $$;

-- ---------- log_visit ----------
do $$ begin
  perform pg_temp.as_anon();
  perform public.log_visit('GB');
  perform public.log_visit('GB');      -- anon visits always count
  perform public.log_visit('gb');      -- junk countries are stored as unknown
  perform public.log_visit('<script>');
  assert (select count(*) from public.site_visits where user_id is null) = 4, 'anon visits stored';
  assert (select count(*) from public.site_visits where user_id is null and country is null) = 2, 'junk -> null';
  assert (select count(*) from public.site_visits where country = 'GB') = 2, 'GB stored';

  perform pg_temp.as_user('d1000000-0000-0000-0000-000000000001', 'reg@example.com');
  perform public.log_visit('US');
  perform public.log_visit('US');      -- within 30 minutes: ignored
  assert (select count(*) from public.site_visits where user_id = 'd1000000-0000-0000-0000-000000000001') = 1,
    'one row per 30 minutes for a player';

  perform pg_temp.as_user('d3000000-0000-0000-0000-000000000003', 'hidden@example.com');
  perform public.log_visit('US');
  perform pg_temp.as_user('dd000000-0000-0000-0000-0000000000dd', 'pitchmarketadmin@gmail.com');
  perform public.log_visit('US');
  assert (select count(*) from public.site_visits
          where user_id in ('d3000000-0000-0000-0000-000000000003', 'dd000000-0000-0000-0000-0000000000dd')) = 0,
    'hidden and admin accounts not counted';
  assert (select count(*) from public.site_visits where user_id is null) = 4, 'admin not stored as anon either';
end $$;

-- ---------- admin_visitor_stats ----------
do $$
declare
  v_today date := (now() at time zone 'Europe/London')::date;
  s jsonb;
  p jsonb;
begin
  -- Reg: active on 4 of the last 7 days (incl. today's row above); Drift: last seen 10 days ago.
  insert into public.site_visits (at, day, country, user_id)
  select now() - (d || ' days')::interval, v_today - d, 'US', 'd1000000-0000-0000-0000-000000000001'
  from generate_series(1, 3) d;
  insert into public.site_visits (at, day, country, user_id)
  values (now() - interval '10 days', v_today - 10, 'IE', 'd2000000-0000-0000-0000-000000000002'),
         (now() - interval '40 days', v_today - 40, 'FR', null);   -- outside 30 days

  perform pg_temp.as_user('dd000000-0000-0000-0000-0000000000dd', 'pitchmarketadmin@gmail.com');
  s := public.admin_visitor_stats();

  assert (s #>> '{totals,today,visits}')::int = 5, 'today visits (4 anon + Reg)';
  assert (s #>> '{totals,today,players}')::int = 1, 'today players';
  assert (s #>> '{totals,d7,visits}')::int = 8, '7-day visits';
  assert (s #>> '{totals,d7,players}')::int = 1, '7-day players';
  assert (s #>> '{totals,d30,visits}')::int = 9, '30-day visits';
  assert (s #>> '{totals,d30,players}')::int = 2, '30-day players';

  assert jsonb_array_length(s -> 'daily') = 30, '30 daily rows';
  assert (s -> 'daily' -> 29 ->> 'day')::date = v_today, 'newest last';
  assert (s -> 'daily' -> 29 ->> 'visits')::int = 5, 'today in daily';
  assert (s -> 'daily' -> 5 ->> 'visits')::int = 0, 'empty day is 0';

  assert s -> 'countries' -> 0 ->> 'country' = 'US', 'US first (4)';
  assert (s -> 'countries' -> 0 ->> 'visits')::int = 4, 'US count';
  assert exists (select 1 from jsonb_array_elements(s -> 'countries') c
                 where c ->> 'country' is null and (c ->> 'visits')::int = 2), 'unknown counted';
  assert not exists (select 1 from jsonb_array_elements(s -> 'countries') c where c ->> 'country' = 'FR'),
    'older than 30 days left out';

  assert jsonb_array_length(s -> 'players') = 2, 'two players';
  p := s -> 'players' -> 0;
  assert p ->> 'name' = 'Reg <b>' and (p ->> 'days_7')::int = 4 and (p ->> 'days_30')::int = 4
         and p ->> 'tag' = 'regular', 'Reg is regular';
  p := s -> 'players' -> 1;
  assert p ->> 'name' = 'Drift' and (p ->> 'days_7')::int = 0 and p ->> 'tag' = 'drifting', 'Drift drifting';
end $$;

-- ---------- Who can do what ----------
do $$ begin
  perform pg_temp.as_user('d1000000-0000-0000-0000-000000000001', 'reg@example.com');
  begin perform public.admin_visitor_stats(); assert false, 'player must not read stats';
  exception when others then assert sqlerrm = 'Not authorized', 'player: ' || sqlerrm; end;
  perform pg_temp.as_anon();
  begin perform public.admin_visitor_stats(); assert false, 'anon must not read stats';
  exception when others then assert sqlerrm = 'Not authorized', 'anon: ' || sqlerrm; end;
  assert not has_table_privilege('anon', 'public.site_visits', 'select'), 'anon cannot select visits';
  assert not has_table_privilege('authenticated', 'public.site_visits', 'select'), 'players cannot select visits';
  assert not has_table_privilege('authenticated', 'public.site_visits', 'insert'), 'players cannot insert directly';
  assert has_function_privilege('anon', 'public.log_visit(text)', 'execute'), 'anon can log a visit';
  assert not has_function_privilege('anon', 'public.admin_visitor_stats()', 'execute'), 'anon cannot run stats';
end $$;


-- ---------- Signing in links the tab's visit; a flood of anonymous calls is capped ----------
do $$
declare v_id bigint; v_before int;
begin
  perform pg_temp.as_anon();
  v_id := public.log_visit('GB');
  assert v_id is not null, 'anon visit returns its id';
  perform pg_temp.as_user('d2000000-0000-0000-0000-000000000002', 'drift@example.com');
  v_before := (select count(*) from public.site_visits);
  perform public.link_visit(v_id);
  assert (select count(*) from public.site_visits) = v_before, 'linking adds no row';
  assert (select user_id from public.site_visits where id = v_id) = 'd2000000-0000-0000-0000-000000000002', 'row now the player''s';
  perform public.log_visit('GB');
  assert (select count(*) from public.site_visits) = v_before, 'and counts as their visit for 30 minutes';
  -- A row that isn't anonymous, or is older than 30 minutes, can't be taken.
  update public.site_visits set at = now() - interval '31 minutes', user_id = null where id = v_id;
  perform pg_temp.as_user('d1000000-0000-0000-0000-000000000001', 'reg@example.com');
  perform public.link_visit(v_id);
  assert (select user_id from public.site_visits where id = v_id) is null, 'old row not linked';

  perform pg_temp.as_anon();
  insert into public.site_visits (day, country) select (now() at time zone 'Europe/London')::date, 'GB' from generate_series(1, 300);
  v_before := (select count(*) from public.site_visits);
  perform public.log_visit('GB');
  assert (select count(*) from public.site_visits) = v_before, 'anonymous calls capped at 300 a minute';
  assert has_function_privilege('authenticated', 'public.link_visit(bigint)', 'execute'), 'players can link';
  assert not has_function_privilege('anon', 'public.link_visit(bigint)', 'execute'), 'anon cannot link';
end $$;

rollback;
