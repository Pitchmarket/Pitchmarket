-- PitchMarket season reset.
-- Run in the Supabase SQL Editor when a new competition starts
-- (paste all of it, click Run).
--
-- Resets player data only: everyone's bets (open and closed), holdings,
-- trade history and portfolio snapshots are deleted and every balance
-- goes back to 2,000 Fan Coins. It also records the season start
-- (site_settings key "season"): portfolio snapshots and season stats
-- count from then. Before that, it gives the ending season's trophies
-- (top 10 overall, top of a Classic league, top of an H2H league), if
-- supabase-achievements-1.sql has been run.
-- Needs supabase-pro-1.sql to have been run first.
--
-- Kept as they are: club prices, price history (so every chart keeps
-- its data), match events, site content, accounts, display names,
-- Pro and Ultimate plans (subscriptions and grants), watchlists, price
-- alerts, private leagues, their members and past weekly results, league
-- chat (messages and who has read them), and achievements already earned
-- (badges, trophies and completed challenges; the new season's challenges
-- start fresh).
-- The H2H week in progress is cancelled: its pairings are never scored.
--
-- This can't be undone. To keep a record of the old season first,
-- export the holdings, trades and profiles tables as CSV from the Table
-- Editor before running it.

-- Stops here, changing nothing, if supabase-pro-1.sql hasn't been run.
do $$
begin
  if to_regclass('public.portfolio_snapshots') is null then
    raise exception 'Run supabase-pro-1.sql first.';
  end if;
end $$;

begin;

-- Season trophies (0 coins), under the season that's ending ('T' + its
-- start's UK date, worked out before the new start is recorded below):
--   t_top10   the overall top 10 by total value among players who made at
--             least one trade or bet in the season (hidden accounts left
--             out; ties at 10th all get it)
--   t_league  top (ties share it) of any Classic league table
--   t_h2h     top (ties share it) of any H2H league table
-- The league tables are read through their own functions, as a member of
-- each league would see them. Badges and everything earned are kept.
-- Skipped if supabase-achievements-1.sql hasn't been run, or before the
-- first season. The top 10 and each league are given on their own: if one
-- fails, it's skipped with a warning and the rest (and the reset) go ahead.
do $$
declare
  v_start timestamptz;
  v_key text;
  v_league record;
  v_claims text := coalesce(current_setting('request.jwt.claims', true), '');
begin
  if to_regclass('public.achievements_earned') is null then
    return;
  end if;
  v_start := public.season_start();
  if v_start is null or v_start > now() then
    return;
  end if;
  v_key := 'T' || to_char(v_start at time zone 'Europe/London', 'YYYY-MM-DD');
  begin
    perform public.ach_award(x.id, 't_top10', v_key)
    from (select p.id, rank() over (order by public.player_value(p.id) desc) as r
          from public.profiles p
          where not p.hidden_from_leaderboard
            and (exists (select 1 from public.trades t where t.user_id = p.id and t.created_at >= v_start)
                 or exists (select 1 from public.bets b where b.user_id = p.id and b.opened_at >= v_start))) x
    where x.r <= 10;
  exception when others then
    raise warning 'Top 10 trophies not given: %', sqlerrm;
  end;

  for v_league in
    select l.id, l.type, (select m.user_id from public.league_members m
                          where m.league_id = l.id and m.left_at is null limit 1) as member
    from public.leagues l
  loop
    continue when v_league.member is null;
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', v_league.member)::text, true);
      if v_league.type = 'classic' then
        perform public.ach_award(m.user_id, 't_league', v_key)
        from public.league_classic_table(v_league.id) t
        join public.league_members m on m.id = t.member_id
        where t.rank = 1;
      else
        perform public.ach_award(m.user_id, 't_h2h', v_key)
        from public.league_h2h_table(v_league.id) t
        join public.league_members m on m.id = t.member_id
        where t.rank = 1;
      end if;
      perform set_config('request.jwt.claims', v_claims, true);
    exception when others then
      perform set_config('request.jwt.claims', v_claims, true);
      raise warning 'Trophy for league % not given: %', v_league.id, sqlerrm;
    end;
  end loop;
end $$;

-- Bets go with holdings: open stakes are not refunded (balances reset
-- below). Skipped if supabase-bets-1.sql hasn't been run.
do $$ begin
  if to_regclass('public.bets') is not null then
    delete from public.bets;
  end if;
end $$;
-- The H2H week in progress is cancelled (never scored). Skipped if
-- supabase-leagues-2.sql hasn't been run.
do $$ begin
  if to_regclass('public.h2h_fixtures') is not null then
    update public.h2h_fixtures set status = 'cancelled' where status = 'pending';
  end if;
end $$;
delete from public.holdings;
delete from public.trades;
delete from public.portfolio_snapshots;
update public.profiles set coin_balance = 2000;

insert into public.site_settings (key, value, updated_at)
values ('season', jsonb_build_object('start', now()), now())
on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;

commit;

-- Check: should return 0, 0, 0, 0 and the time you ran it.
select
  (select count(*) from public.holdings) as holdings_left,
  (select count(*) from public.trades) as trades_left,
  (select count(*) from public.portfolio_snapshots) as snapshots_left,
  (select count(*) from public.profiles where coin_balance <> 2000) as balances_not_reset,
  public.season_start() as season_start;
