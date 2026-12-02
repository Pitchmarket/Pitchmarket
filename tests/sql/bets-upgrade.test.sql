-- Running supabase-bets-1.sql (twice) on an installed database keeps
-- existing bets, and notifications accept the bet kinds. Commits (the
-- upgrade file has its own transaction), so it deletes its rows at the end.

insert into auth.users (id, email) values
  ('be000000-0000-0000-0000-000000000002', 'bets-upgrade@example.com');
insert into public.teams (id, name, league, league_label, tier, price) values
  ('be000000-0000-0000-0000-0000000000c1', 'Upgrade Town', 'epl', 'Premier League', 'B', 70);
insert into public.bets (user_id, team_id, direction, stake, entry_price, target, stop) values
  ('be000000-0000-0000-0000-000000000002', 'be000000-0000-0000-0000-0000000000c1', 'down', 100, 70, 60, 85);

\ir ../../supabase-bets-1.sql
\ir ../../supabase-bets-1.sql

do $$ begin
  assert (select count(*) from public.bets where user_id = 'be000000-0000-0000-0000-000000000002'
          and closed_at is null and stake = 100 and target = 60 and stop = 85) = 1, 'bet kept';
  insert into public.notifications (user_id, team_id, kind, threshold, price, team_name)
  values ('be000000-0000-0000-0000-000000000002', 'be000000-0000-0000-0000-0000000000c1', 'bet_target', 60, 128.57, 'Upgrade Town');
  -- One settlement trigger after two runs: the price change pays once.
  update public.teams set price = 60 where id = 'be000000-0000-0000-0000-0000000000c1';
  assert (select coin_balance from public.profiles where id = 'be000000-0000-0000-0000-000000000002') = 2128.57,
    'settled once';
  assert (select count(*) from public.notifications where user_id = 'be000000-0000-0000-0000-000000000002') = 2,
    'one settlement notification';
end $$;

delete from public.teams where id = 'be000000-0000-0000-0000-0000000000c1';
delete from auth.users where id = 'be000000-0000-0000-0000-000000000002';
