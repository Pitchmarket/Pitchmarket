-- Weekly emails (supabase-emails-1.sql): consent from sign-up and settings,
-- last visit, who gets each email, the send log, the facts an email is
-- built from, unsubscribing, the admin overview and who can call what.
-- Runs in one transaction and rolls back, so it leaves nothing behind.
begin;

-- Players 1..6: 1 Jake (said yes at sign-up), 2 Nora (said no), 3 Pete
-- (signed up before the question), 4 Sam, 5 Mia, 6 Zed (not in the league).
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'ee-0000-0000-0000-00000000000e')::uuid $$;
insert into auth.users (id, email, raw_user_meta_data) values
  (pg_temp.u(1), 'e1@example.com', '{"weekly_emails": true}'),
  (pg_temp.u(2), 'e2@example.com', '{"weekly_emails": false}'),
  (pg_temp.u(3), 'e3@example.com', '{}'),
  (pg_temp.u(4), 'E4@Example.com', '{}'),
  (pg_temp.u(5), 'e5@example.com', '{}'),
  (pg_temp.u(6), 'e6@example.com', '{}'),
  ('ad000000-0000-0000-0000-0000000000ad', 'pitchmarketadmin@gmail.com', '{}');
-- Player 7, Una, signed up saying yes but never confirmed her address.
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  (pg_temp.u(7), 'e7@example.com', '{"weekly_emails": true}', null);
update public.profiles p set display_name = v.name
from (values (1, 'Jake'), (2, 'Nora'), (3, 'Pete'), (4, 'Sam'), (5, 'Mia'), (6, 'Zed'), (7, 'Una')) v(n, name)
where p.id = pg_temp.u(v.n);
create function pg_temp.as_player(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'e' || n || '@example.com')::text, false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;

-- ---------- Consent at sign-up ----------

do $$ begin
  assert (select recap and preview and answered_at is not null from public.email_prefs where user_id = pg_temp.u(1)),
    'weekly_emails true: both on, answered';
  assert (select not recap and not preview and answered_at is not null from public.email_prefs where user_id = pg_temp.u(2)),
    'weekly_emails false: both off, answered';
  assert not exists (select 1 from public.email_prefs where user_id = pg_temp.u(3)), 'no key: no prefs row';
end $$;

-- ---------- Player settings ----------

set role authenticated;
do $$ begin perform pg_temp.as_player(3); end $$;
do $$ begin
  assert public.my_email_prefs() = '{"recap":false,"preview":false,"answered":false}'::jsonb,
    'defaults: ' || public.my_email_prefs()::text;
  perform public.set_email_prefs(true, false);
  assert public.my_email_prefs() = '{"recap":true,"preview":false,"answered":true}'::jsonb,
    'after set: ' || public.my_email_prefs()::text;
end $$;
do $$ begin perform set_config('request.jwt.claims', '{}', false); end $$;
do $$ declare e text; begin
  e := pg_temp.err('select public.set_email_prefs(true, true)');
  assert e = 'Sign in required', 'anon set_email_prefs: ' || e;
end $$;

-- Last visit: set when empty, left alone within the hour.
do $$ begin perform pg_temp.as_player(4); end $$;
do $$ begin perform public.touch_last_seen(); end $$;
reset role;
do $$ begin
  assert (select last_seen_at = now() from public.profiles where id = pg_temp.u(4)), 'touch sets last_seen_at';
  update public.profiles set last_seen_at = now() - interval '30 minutes' where id = pg_temp.u(4);
end $$;
set role authenticated;
do $$ begin perform public.touch_last_seen(); end $$;
reset role;
do $$ begin
  assert (select last_seen_at = now() - interval '30 minutes' from public.profiles where id = pg_temp.u(4)),
    'touch within the hour leaves it alone';
  update public.profiles set last_seen_at = now() - interval '2 hours' where id = pg_temp.u(4);
end $$;
set role authenticated;
do $$ begin perform public.touch_last_seen(); end $$;
reset role;
do $$ begin
  assert (select last_seen_at = now() from public.profiles where id = pg_temp.u(4)), 'touch after an hour updates it';
end $$;

-- ---------- Recipients and the send log ----------

do $$ declare d date := date '2026-11-30'; v text[]; begin
  -- Opted in: Jake (sign-up), Pete (recap only), Sam, Mia. Nora said no.
  insert into public.email_prefs (user_id, recap, preview, answered_at) values
    (pg_temp.u(4), true, true, now()), (pg_temp.u(5), true, false, now());
  update public.profiles set last_seen_at = now() - interval '1 day' where id = pg_temp.u(1);
  update public.profiles set last_seen_at = now() - interval '3 days' where id = pg_temp.u(3);
  update public.profiles set last_seen_at = null where id = pg_temp.u(4);
  update public.profiles set last_seen_at = now() - interval '1 hour' where id = pg_temp.u(5);
  -- Pete has already had this week's recap.
  insert into public.email_log (user_id, kind, week_start) values (pg_temp.u(3), 'recap', d);

  select array_agg(r.display_name order by ord) into v
  from public.email_recipients('recap', d) with ordinality r(user_id, email, display_name, last_seen_at, ord)
  where r.user_id in (select pg_temp.u(n) from generate_series(1, 6) n);
  assert v = array['Mia', 'Jake', 'Sam'], 'recap recipients: ' || v::text;
  assert (select email from public.email_recipients('recap', d) where user_id = pg_temp.u(4)) = 'E4@Example.com',
    'recipient email from auth.users';

  select array_agg(r.display_name order by ord) into v
  from public.email_recipients('preview', d) with ordinality r(user_id, email, display_name, last_seen_at, ord)
  where r.user_id in (select pg_temp.u(n) from generate_series(1, 6) n);
  assert v = array['Jake', 'Sam'], 'preview recipients: ' || v::text;

  -- An unconfirmed sign-up is never emailed, even though she said yes.
  assert (select recap and preview from public.email_prefs where user_id = pg_temp.u(7)), 'Una opted in';
  assert not exists (select 1 from public.email_recipients('recap', d) where user_id = pg_temp.u(7)), 'unconfirmed: no recap';
  assert not exists (select 1 from public.email_recipients('preview', d) where user_id = pg_temp.u(7)), 'unconfirmed: no preview';

  -- Logging a send twice: the second is refused quietly.
  assert public.email_log_sent(pg_temp.u(1), 'recap', d, 're_1'), 'first log';
  assert not public.email_log_sent(pg_temp.u(1), 'recap', d, 're_2'), 'second log refused';
  assert (select count(*) from public.email_log where user_id = pg_temp.u(1) and kind = 'recap' and week_start = d) = 1,
    'one log row';
  assert (select resend_id from public.email_log where user_id = pg_temp.u(1) and kind = 'recap') = 're_1', 'first id kept';
  assert not exists (select 1 from public.email_recipients('recap', d) where user_id = pg_temp.u(1)),
    'logged player no longer a recipient';
  assert public.email_sent_today() = 2, 'sent today: ' || public.email_sent_today();
  update public.email_log set sent_at = now() - interval '2 days' where user_id = pg_temp.u(3);
  assert public.email_sent_today() = 1, 'yesterday''s sends do not count';
end $$;

-- A log row always names the player and the email.
do $$ declare e text; begin
  e := pg_temp.err($q$insert into public.email_log (user_id, kind, week_start) values (null, 'recap', '2026-11-30')$q$);
  assert e like '%null value%', 'null user_id refused: ' || e;
  e := pg_temp.err(format($q$insert into public.email_log (user_id, kind, week_start) values (%L, null, '2026-11-30')$q$, pg_temp.u(1)));
  assert e like '%null value%', 'null kind refused: ' || e;
end $$;

-- Lookup by email for test sends, ignoring capitals.
do $$ begin
  assert (select display_name from public.email_user_by_email('e4@EXAMPLE.com')) = 'Sam', 'lookup by email';
  assert (select user_id from public.email_user_by_email('e4@example.com')) = pg_temp.u(4), 'lookup id';
  assert not exists (select 1 from public.email_user_by_email('nobody@example.com')), 'unknown email';
  assert not exists (select 1 from public.email_user_by_email('e7@example.com')), 'unconfirmed email not found';
end $$;

-- ---------- Facts ----------

insert into public.teams (id, name, league, league_label, tier, price) values
  ('ee000000-0000-0000-0000-0000000000c1', 'Chelsea', 'epl', 'Premier League', 'A', 12.40),
  ('ee000000-0000-0000-0000-0000000000c2', 'Brighton', 'epl', 'Premier League', 'B', 8);
insert into public.holdings (user_id, team_id, shares) values
  (pg_temp.u(5), 'ee000000-0000-0000-0000-0000000000c1', 10);
insert into public.price_history (team_id, price, changed_at) values
  ('ee000000-0000-0000-0000-0000000000c1', 9.00, now() - interval '20 days'),
  ('ee000000-0000-0000-0000-0000000000c1', 11.10, now() - interval '8 days'),
  ('ee000000-0000-0000-0000-0000000000c1', 12.00, now() - interval '2 days');
insert into public.fixtures (source_match_id, competition, home_team_id, away_team_id, home_team_name, away_team_name,
                             kickoff, feed_status) values
  ('ee-1', 'PL', 'ee000000-0000-0000-0000-0000000000c1', 'ee000000-0000-0000-0000-0000000000c2',
   'Chelsea FC', 'Brighton & Hove Albion FC', now() + interval '3 days', 'TIMED'),
  ('ee-2', 'PL', null, 'ee000000-0000-0000-0000-0000000000c1', 'Arsenal FC', 'Chelsea FC',
   now() + interval '2 days', 'POSTPONED'),
  ('ee-3', 'PL', null, 'ee000000-0000-0000-0000-0000000000c1', 'Arsenal FC', 'Chelsea FC',
   now() + interval '10 days', 'TIMED'),
  ('ee-4', 'PL', null, 'ee000000-0000-0000-0000-0000000000c1', 'Fulham FC', 'Chelsea FC',
   now() - interval '1 day', 'FINISHED');
insert into public.leagues (id, name, type, owner_id, invite_code) values
  (990001, 'Sunday League Legends', 'classic', pg_temp.u(5), 'EEEEEE');
insert into public.league_members (league_id, user_id, join_value) values
  (990001, pg_temp.u(5), 2000), (990001, pg_temp.u(1), 2000), (990001, pg_temp.u(4), 2000);
-- Nora left, so she isn't counted.
insert into public.league_members (league_id, user_id, join_value, left_at) values
  (990001, pg_temp.u(2), 2000, now() - interval '30 days');
insert into public.game_plays (user_id, day, game, finished, won) values
  (pg_temp.u(5), public.kickabout_day(), 'scouted', true, true),
  (pg_temp.u(5), public.kickabout_day(), 'journeyman', true, false),
  (pg_temp.u(5), public.kickabout_day() - 1, 'linkup', true, true);
delete from public.matchweeks;
insert into public.site_settings (key, value) values ('season', '{"start":"2026-10-01T00:00:00Z"}'::jsonb)
on conflict (key) do update set value = excluded.value;

do $$ declare f jsonb; h jsonb; l jsonb; begin
  f := public.email_facts(pg_temp.u(5), 'recap');
  assert f ->> 'display_name' = 'Mia', 'display_name: ' || f::text;
  assert (f ->> 'last_seen_at')::timestamptz = date_trunc('second', now() - interval '1 hour'), 'last_seen_at: ' || f::text;
  assert (f -> 'value_now')::numeric = 2124.00, 'value_now: ' || f::text;
  assert jsonb_array_length(f -> 'holdings') = 1, 'one holding: ' || f::text;
  h := f -> 'holdings' -> 0;
  assert h = '{"team":"Chelsea","league":"epl","shares":10,"price":12.40,"price_week_ago":11.10,"chg_week_pct":11.7,"closed":false}'::jsonb,
    'holding: ' || h::text;
  assert jsonb_array_length(f -> 'fixtures') = 1, 'one fixture this week: ' || f::text;
  assert (f -> 'fixtures' -> 0) - 'kickoff' = '{"team":"Chelsea","opponent":"Brighton & Hove Albion FC","home":true,"competition":"PL","match_id":"ee-1"}'::jsonb,
    'fixture: ' || f::text;
  assert f -> 'fixtures' -> 0 ->> 'kickoff' = to_char((now() + interval '3 days') at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), 'kickoff: ' || f::text;
  assert f -> 'leagues' = '[{"name":"Sunday League Legends","members":3}]'::jsonb, 'league with no matchweek: ' || f::text;
  assert (f -> 'kickabout_won_today')::int = 1, 'kickabout wins today: ' || f::text;
  assert (f -> 'best_value_before')::numeric = 2000, 'best value with no snapshots: ' || f::text;
end $$;

-- A week-old price missing: the current price, and no change.
do $$ declare h jsonb; begin
  delete from public.price_history where team_id = 'ee000000-0000-0000-0000-0000000000c1';
  h := public.email_facts(pg_temp.u(5), 'recap') -> 'holdings' -> 0;
  assert (h -> 'price_week_ago')::numeric = 12.40 and (h -> 'chg_week_pct')::numeric = 0, 'no history: ' || h::text;
end $$;

-- Snapshots: the best value older than 7 days.
insert into public.portfolio_snapshots (user_id, day, value) values
  (pg_temp.u(5), public.kickabout_day() - 20, 2150),
  (pg_temp.u(5), public.kickabout_day() - 10, 2100.555),
  (pg_temp.u(5), public.kickabout_day() - 2, 3000);
do $$ begin
  assert (public.email_facts(pg_temp.u(5), 'recap') -> 'best_value_before')::numeric = 2150.00, 'best value before';
end $$;

-- The last week of an older season is ignored: like before the season.
insert into public.matchweeks (week_end, season_start, status) values
  (date '2026-05-24', '2025-08-01T00:00:00Z', 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values
  (date '2026-05-24', pg_temp.u(5), 5.0), (date '2026-05-24', pg_temp.u(1), 1.0);
do $$ declare l jsonb; begin
  l := public.email_facts(pg_temp.u(5), 'recap') -> 'leagues';
  assert l = '[{"name":"Sunday League Legends","members":3}]'::jsonb, 'older season week ignored: ' || l::text;
end $$;

-- A week that ended 14 days ago is stale (no games since): ignored too.
insert into public.matchweeks (week_end, season_start, status) values
  (public.kickabout_day() - 14, public.season_start(), 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values
  (public.kickabout_day() - 14, pg_temp.u(5), 5.0), (public.kickabout_day() - 14, pg_temp.u(1), 1.0);
do $$ declare l jsonb; begin
  l := public.email_facts(pg_temp.u(5), 'recap') -> 'leagues';
  assert l = '[{"name":"Sunday League Legends","members":3}]'::jsonb, '14-day-old week ignored: ' || l::text;
end $$;

-- Closed matchweeks 8 days and 1 day ago. In the latest: Jake 3.8, Mia 3.4,
-- Sam 1.2; Zed (not a member) 9.0.
insert into public.matchweeks (week_end, season_start, status) values
  (public.kickabout_day() - 8, public.season_start(), 'scored'),
  (public.kickabout_day() - 1, public.season_start(), 'scored');
insert into public.player_week_scores (week_end, user_id, pct) values
  (public.kickabout_day() - 8, pg_temp.u(4), 9.9),
  (public.kickabout_day() - 1, pg_temp.u(1), 3.8), (public.kickabout_day() - 1, pg_temp.u(5), 3.4),
  (public.kickabout_day() - 1, pg_temp.u(4), 1.2), (public.kickabout_day() - 1, pg_temp.u(6), 9.0);

do $$ declare l jsonb; begin
  l := public.email_facts(pg_temp.u(5), 'recap') -> 'leagues' -> 0;
  assert l = jsonb_build_object('week_end', to_char(public.kickabout_day() - 1, 'YYYY-MM-DD'))
             || '{"name":"Sunday League Legends","members":3,"void":false,"my_rank":2,"my_pct":3.4,
               "above":{"name":"Jake","pct":3.8},"below":{"name":"Sam","pct":1.2},"potw":["Jake"]}'::jsonb,
    'league week: ' || l::text;
  l := public.email_facts(pg_temp.u(1), 'recap') -> 'leagues' -> 0;
  assert (l -> 'my_rank')::int = 1 and l -> 'above' = 'null'::jsonb and l -> 'below' ->> 'name' = 'Mia',
    'top of the league: ' || l::text;
  -- Tied at the top: both are Player of the week.
  update public.player_week_scores set pct = 3.8 where user_id = pg_temp.u(5) and week_end = public.kickabout_day() - 1;
  l := public.email_facts(pg_temp.u(5), 'recap') -> 'leagues' -> 0;
  assert l -> 'potw' = '["Jake","Mia"]'::jsonb and (l -> 'my_rank')::int = 1, 'tied potw: ' || l::text;
end $$;

-- A void latest week.
insert into public.matchweeks (week_end, season_start, status) values
  (public.kickabout_day(), public.season_start(), 'void');
do $$ declare l jsonb; begin
  l := public.email_facts(pg_temp.u(5), 'recap') -> 'leagues' -> 0;
  assert (l -> 'void')::boolean and l ->> 'week_end' = to_char(public.kickabout_day(), 'YYYY-MM-DD') and l -> 'potw' = '[]'::jsonb
         and l -> 'my_rank' = 'null'::jsonb, 'void week: ' || l::text;
end $$;

-- Preview fixtures run to the coming Sunday 23:59 UK; recap to 7 days ahead.
do $$ declare
  v_sun date := public.kickabout_day() + (7 - extract(isodow from public.kickabout_day())::int) % 7;
  v_in timestamptz := (v_sun + time '23:00') at time zone 'Europe/London';
  v_out timestamptz := ((v_sun + 1) + time '00:30') at time zone 'Europe/London';
  f jsonb;
begin
  delete from public.fixtures where source_match_id like 'ee-%';
  insert into public.fixtures (source_match_id, competition, home_team_id, away_team_id, home_team_name, away_team_name,
                               kickoff, feed_status) values
    ('ee-5', 'PL', null, 'ee000000-0000-0000-0000-0000000000c1', 'Arsenal FC', 'Chelsea FC', v_in, 'TIMED'),
    ('ee-6', 'PL', null, 'ee000000-0000-0000-0000-0000000000c1', 'Spurs FC', 'Chelsea FC', v_out, 'CANCELLED'),
    ('ee-8', 'PL', null, 'ee000000-0000-0000-0000-0000000000c1', 'Wolves FC', 'Chelsea FC', v_in, 'SUSPENDED'),
    ('ee-7', 'PL', null, 'ee000000-0000-0000-0000-0000000000c1', 'Everton FC', 'Chelsea FC', v_out, 'TIMED');
  f := public.email_facts(pg_temp.u(5), 'preview');
  assert jsonb_array_length(f -> 'fixtures') = 1 and f -> 'fixtures' -> 0 ->> 'opponent' = 'Arsenal FC'
         and not (f -> 'fixtures' -> 0 ->> 'home')::boolean, 'preview fixtures: ' || f::text;
  f := public.email_facts(pg_temp.u(5), 'recap');
  assert jsonb_array_length(f -> 'fixtures') = 2 and f -> 'fixtures' -> 1 ->> 'opponent' = 'Everton FC',
    'recap fixtures in kickoff order: ' || f::text;
end $$;

-- ---------- Unsubscribe ----------

do $$ declare e text; begin
  perform public.email_unsubscribe(pg_temp.u(4), 'recap');
  assert (select not recap and preview from public.email_prefs where user_id = pg_temp.u(4)), 'unsubscribe recap only';
  perform public.email_unsubscribe(pg_temp.u(1), 'all');
  assert (select not recap and not preview from public.email_prefs where user_id = pg_temp.u(1)), 'unsubscribe all';
  -- A player with no prefs row gets one, answered.
  perform public.email_unsubscribe(pg_temp.u(6), 'preview');
  assert (select not recap and not preview and answered_at is not null from public.email_prefs where user_id = pg_temp.u(6)),
    'unsubscribe creates an answered row';
  e := pg_temp.err(format('select public.email_unsubscribe(%L, %L)', pg_temp.u(1), 'news'));
  assert e <> '(none)', 'unknown kind refused';
end $$;

-- ---------- Admin overview ----------

insert into public.email_runs (kind, sent, notes) values ('recap', 3, '{"a":1}');
insert into public.email_runs (kind, sent) values ('preview', 2);
set role authenticated;
do $$ begin perform pg_temp.as_player(1); end $$;
do $$ declare e text; begin
  e := pg_temp.err('select public.admin_email_overview()');
  assert e = 'Not authorized', 'non-admin overview: ' || e;
end $$;
do $$ begin perform set_config('request.jwt.claims',
  '{"sub":"ad000000-0000-0000-0000-0000000000ad","email":"pitchmarketadmin@gmail.com"}', false); end $$;
do $$ declare o jsonb; begin
  o := public.admin_email_overview();
  reset role;
  assert (o -> 'recap_yes')::int = (select count(*) from public.email_prefs where recap), 'recap_yes: ' || o::text;
  assert (o -> 'preview_yes')::int = (select count(*) from public.email_prefs where preview), 'preview_yes: ' || o::text;
  assert (o -> 'answered')::int = (select count(*) from public.email_prefs where answered_at is not null), 'answered: ' || o::text;
  assert (o -> 'players')::int = (select count(*) from public.profiles), 'players: ' || o::text;
  assert (o -> 'sent_today')::int = 1, 'sent_today: ' || o::text;
  assert o -> 'runs' -> 0 ->> 'kind' = 'preview' and o -> 'runs' -> 1 ->> 'kind' = 'recap'
         and (o -> 'runs' -> 1 -> 'notes') = '{"a":1}'::jsonb, 'runs newest first: ' || o::text;
end $$;
reset role;
do $$ begin perform set_config('request.jwt.claims', '', false); end $$;

-- ---------- Who can call what ----------

do $$ declare f text; begin
  foreach f in array array[
    'public.email_recipients(text,date)', 'public.email_facts(uuid,text)',
    'public.email_log_sent(uuid,text,date,text)', 'public.email_sent_today()',
    'public.email_unsubscribe(uuid,text)', 'public.email_user_by_email(text)'] loop
    assert not has_function_privilege('anon', f, 'execute'), 'anon can run ' || f;
    assert not has_function_privilege('authenticated', f, 'execute'), 'players can run ' || f;
    assert has_function_privilege('service_role', f, 'execute'), 'service role cannot run ' || f;
  end loop;
  foreach f in array array['public.my_email_prefs()', 'public.set_email_prefs(boolean,boolean)',
                           'public.touch_last_seen()', 'public.admin_email_overview()'] loop
    assert not has_function_privilege('anon', f, 'execute'), 'anon can run ' || f;
    assert has_function_privilege('authenticated', f, 'execute'), 'players cannot run ' || f;
  end loop;
  assert not has_table_privilege('authenticated', 'public.email_prefs', 'select'), 'players read email_prefs';
  assert not has_table_privilege('anon', 'public.email_log', 'select'), 'anon reads email_log';
  assert not has_table_privilege('authenticated', 'public.email_runs', 'select'), 'players read email_runs';
end $$;

rollback;
