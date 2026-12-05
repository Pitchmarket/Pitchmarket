-- PitchMarket season reset.
-- Run in the Supabase SQL Editor when a new competition starts
-- (paste all of it, click Run).
--
-- Resets player data only: everyone's bets (open and closed), holdings,
-- trade history and portfolio snapshots are deleted and every balance
-- goes back to 2,000 Fan Coins. It also records the season start
-- (site_settings key "season"): portfolio snapshots and season stats
-- count from then.
-- Needs supabase-pro-1.sql to have been run first.
--
-- Kept as they are: club prices, price history (so every chart keeps
-- its data), match events, site content, accounts, display names,
-- Pro and Ultimate plans (subscriptions and grants), watchlists, price
-- alerts, and private leagues, their members and past weekly results.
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
