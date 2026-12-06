-- Weekly emails part 2 (supabase-emails-2.sql): the recap's achievements
-- facts. Last week is the UK Monday-to-Sunday before the current week.
-- Runs in one transaction and rolls back, so it leaves nothing behind.

-- The file commits, so it runs first (twice), then the checks roll back.
\ir ../../supabase-emails-2.sql
\ir ../../supabase-emails-2.sql

begin;

create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'e2-0000-0000-0000-00000000002e')::uuid $$;
insert into auth.users (id, email) values
  (pg_temp.u(1), 'f1@example.com'), (pg_temp.u(2), 'f2@example.com'), (pg_temp.u(3), 'f3@example.com'),
  (pg_temp.u(4), 'f4@example.com');
create function pg_temp.last_monday() returns timestamptz language sql stable as
$$ select ((((now() at time zone 'Europe/London')::date
             - extract(isodow from (now() at time zone 'Europe/London')::date)::int - 6) + time '00:00')
           at time zone 'Europe/London') $$;
create function pg_temp.last_sunday() returns date language sql stable as
$$ select (now() at time zone 'Europe/London')::date
          - extract(isodow from (now() at time zone 'Europe/London')::date)::int $$;

-- Player 1: a start badge (+10) and a milestone (+20) last week, 2 of 3
-- weekly draws earned (+15, +25), a monthly reward (+40). Earned this week
-- (not counted): another milestone. Coins: 10 + 20 + 15 + 25 + 40 = 110.
insert into public.achievement_week_draws (user_id, week_end, code)
select pg_temp.u(1), pg_temp.last_sunday(), code from public.achievements where kind = 'weekly' order by code limit 3;
insert into public.achievements_earned (user_id, code, period_key, reward, earned_at)
select pg_temp.u(1), 'b_first_trade', 'B', 10, pg_temp.last_monday() + interval '1 day'
union all select pg_temp.u(1), 'ms_trades_10', 'B', 20, pg_temp.last_monday() + interval '2 days'
union all select pg_temp.u(1), 'ms_trades_100', 'B', 50, now()
union all select pg_temp.u(1), c, 'W' || to_char(pg_temp.last_sunday(), 'YYYY-MM-DD'), r, pg_temp.last_monday() + interval '3 days'
  from (select d.code c, (array[15, 25])[row_number() over (order by d.code)] r
        from public.achievement_week_draws d where d.user_id = pg_temp.u(1) order by d.code limit 2) w
union all select pg_temp.u(1), (select code from public.achievements where kind = 'monthly' order by code limit 1),
  'M2026-01', 40, pg_temp.last_monday() + interval '4 days';

do $$ declare f jsonb; begin
  f := public.email_facts(pg_temp.u(1), 'recap');
  assert jsonb_array_length(f -> 'achievements' -> 'badges') = 2, 'two badges: ' || f::text;
  assert f #>> '{achievements,badges,0,title}' = 'Getting started: First trade', 'start title: ' || f::text;
  assert (f #>> '{achievements,badges,0,reward}')::int = 10, 'start reward';
  assert f #>> '{achievements,badges,1,title}' = 'Trades: 10', 'milestone title: ' || f::text;
  assert (f #>> '{achievements,weekly_done}')::int = 2, 'weekly_done';
  assert (f #>> '{achievements,weekly_of}')::int = 3, 'weekly_of';
  assert (f #>> '{achievements,coins}')::int = 110, 'coins: ' || f::text;
  assert not (public.email_facts(pg_temp.u(1), 'preview') ? 'achievements'), 'preview has no key';
  assert public.email_facts(pg_temp.u(2), 'recap') is not null
     and not (public.email_facts(pg_temp.u(2), 'recap') ? 'achievements'), 'nothing: no key';
end $$;

-- Only this week's items: no key.
insert into public.achievements_earned (user_id, code, period_key, reward, earned_at)
values (pg_temp.u(3), 'b_first_trade', 'B', 10, now());
do $$ begin
  assert not (public.email_facts(pg_temp.u(3), 'recap') ? 'achievements'), 'this week only: no key';
end $$;

-- Draws but nothing done: no key (no badges, 0 done, 0 coins).
insert into public.achievement_week_draws (user_id, week_end, code)
select pg_temp.u(4), pg_temp.last_sunday(), code from public.achievements where kind = 'weekly' order by code limit 3;
do $$ begin
  assert not (public.email_facts(pg_temp.u(4), 'recap') ? 'achievements'), 'draws but nothing done: no key';
end $$;

-- Without the achievements tables the function still works.
alter table public.achievements_earned rename to achievements_earned_off;
do $$ declare f jsonb; begin
  f := public.email_facts(pg_temp.u(1), 'recap');
  assert f is not null and not (f ? 'achievements'), 'no tables: facts without the key';
end $$;
alter table public.achievements_earned_off rename to achievements_earned;

-- The file ran twice above, and the function is service role only.
do $$ begin
  assert has_function_privilege('service_role', 'public.email_facts(uuid, text)', 'execute'), 'service_role can';
  assert not has_function_privilege('authenticated', 'public.email_facts(uuid, text)', 'execute'), 'authenticated cannot';
  assert not has_function_privilege('anon', 'public.email_facts(uuid, text)', 'execute'), 'anon cannot';
end $$;

rollback;
