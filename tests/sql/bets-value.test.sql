-- Open bets count in every portfolio value: player_value, get_leaderboard,
-- take_portfolio_snapshots and email_facts (value_now). Rolls back.
begin;

create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'd0-0000-0000-0000-0000000000d0')::uuid $$;
insert into auth.users (id, email) values (pg_temp.u(1), 'bv1@example.com');
update public.profiles set coin_balance = 1000, display_name = 'Bet Valuer' where id = pg_temp.u(1);
insert into public.teams (id, name, league, league_label, tier, price)
values ('000001dc-0000-0000-0000-0000000000dc', 'Value FC', 'epl', 'Premier League', 'B', 70);
create function pg_temp.as_user(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'bv' || n || '@example.com', 'role', 'authenticated')::text, false) $$;

-- 10 shares at 70 (bought for 700), then an Over of 100 at 70 (target 100,
-- stop 50). Under can't sit beside shares in the same club.
do $$ begin
  perform pg_temp.as_user(1);
  update public.profiles set coin_balance = 1000 where id = pg_temp.u(1);
  insert into public.holdings (user_id, team_id, shares)
    values (pg_temp.u(1), '000001dc-0000-0000-0000-0000000000dc', 10);
  perform public.place_bet('000001dc-0000-0000-0000-0000000000dc', 'up', 100, 100, 50);
  assert (select coin_balance from public.profiles where id = pg_temp.u(1)) = 900, 'stake left the balance';
  assert public.player_value(pg_temp.u(1)) = 1700, 'bet at entry price is worth its stake: ' || public.player_value(pg_temp.u(1));
  -- Price falls to 63: shares 630, Over 100 * 63/70 = 90.
  update public.teams set price = 63 where id = '000001dc-0000-0000-0000-0000000000dc';
  assert public.player_value(pg_temp.u(1)) = 1620, 'player_value includes the open bet: ' || public.player_value(pg_temp.u(1));
  assert (select portfolio_value from public.get_leaderboard(1000) where display_name = 'Bet Valuer') = 1620,
    'leaderboard includes the open bet';
  assert (public.email_facts(pg_temp.u(1), 'recap') ->> 'value_now')::numeric = 1620, 'email value_now includes the open bet';

  insert into public.site_settings (key, value) values ('season', jsonb_build_object('start', now()))
    on conflict (key) do update set value = excluded.value;
  perform public.take_portfolio_snapshots();
  assert (select value from public.portfolio_snapshots where user_id = pg_temp.u(1)
          and day = ((now() at time zone 'Europe/London') - interval '6 hours')::date) = 1620,
    'snapshot includes the open bet';
end $$;

rollback;
