-- =====================================================================
-- PitchMarket achievements: the Christmas fresh start. ONE-OFF.
--
-- RUN THIS ONCE, TOGETHER WITH THE CHRISTMAS 2026 SEASON RESET
-- (supabase-season-reset.sql), AND NEVER AGAIN. Paste the reset and then
-- this file straight after it into the same SQL Editor tab and run them
-- together: a check between the two would pay coins that stay in the new
-- balances while their records are wiped, so they could be paid again.
--
-- Until Christmas only the owner is playing, so everything earned before
-- the first season is cleared and achievements start again from now.
-- Every later season reset keeps badges and earned records; running this
-- file after Christmas would wipe every player's badges, trophies and
-- completed challenges for good (the coins they paid stay in balances
-- until a reset).
-- =====================================================================
--
-- Run in the Supabase SQL Editor after supabase-achievements-1.sql, in the
-- same paste as supabase-season-reset.sql (the reset first).
--
-- What it does:
--   * deletes every row of achievements_earned (badges, milestone levels,
--     trophies and completed challenges, for everyone);
--   * deletes every weekly and monthly draw, so new ones are drawn;
--   * deletes the bell notifications of kind 'achievement';
--   * sets site_settings 'achievements_launch' to now: nothing done before
--     this moment counts.
-- It can't be undone.

-- Stops here, changing nothing, if supabase-achievements-1.sql hasn't been run.
do $$
begin
  if to_regclass('public.achievements_earned') is null then
    raise exception 'Run supabase-achievements-1.sql first.';
  end if;
end $$;

begin;

delete from public.achievements_earned;
delete from public.achievement_week_draws;
delete from public.achievement_month_draws;
delete from public.notifications where kind = 'achievement';

insert into public.site_settings (key, value, updated_at)
values ('achievements_launch', to_jsonb(now()), now())
on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;

commit;

-- Check: should return 0, 0, 0, 0 and the time you ran it.
select
  (select count(*) from public.achievements_earned) as earned_left,
  (select count(*) from public.achievement_week_draws) as week_draws_left,
  (select count(*) from public.achievement_month_draws) as month_draws_left,
  (select count(*) from public.notifications where kind = 'achievement') as notifications_left,
  public.achievements_launch() as achievements_launch;
