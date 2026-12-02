-- Bets (supabase-bets-1.sql): the value, bonus and fee helpers, place_bet,
-- cash_out_bet, automatic settlement when a club's price changes, the
-- few-seconds gap shared with trade(), and who can see and call what.
-- Runs in one transaction and rolls back, so it leaves nothing behind.
--
-- now() is fixed for the whole transaction, so every action counts as
-- "a moment ago" for the gap; pg_temp.age() moves past actions back a
-- minute before the next one.
begin;

-- Players 1..9 with 1000 coins each.
create function pg_temp.u(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'b0-0000-0000-0000-0000000000b0')::uuid $$;
insert into auth.users (id, email)
select pg_temp.u(n), 'b' || n || '@example.com' from generate_series(1, 9) n;
update public.profiles set coin_balance = 1000 where id in (select pg_temp.u(n) from generate_series(1, 9) n);

-- Clubs 1..9 in league competitions at 70; club 10 in the Champions League.
create function pg_temp.club(n int) returns uuid language sql immutable as
$$ select (lpad(n::text, 6, '0') || 'cb-0000-0000-0000-0000000000cb')::uuid $$;
insert into public.teams (id, name, league, league_label, tier, price)
select pg_temp.club(n), 'Club ' || n,
       (array['epl','laliga','seriea','bundesliga','ligue1','championship','portugal','eredivisie','brazil'])[n],
       'League', 'B', 70
from generate_series(1, 9) n;
insert into public.teams (id, name, league, league_label, tier, price) values
  (pg_temp.club(10), 'Euro Club', 'championsleague', 'Champions League', 'A', 70);

create function pg_temp.as_user(n int) returns void language sql as
$$ select set_config('request.jwt.claims',
     json_build_object('sub', pg_temp.u(n), 'email', 'b' || n || '@example.com', 'role', 'authenticated')::text, false) $$;
create function pg_temp.as_anon() returns void language sql as
$$ select set_config('request.jwt.claims', '{}', false) $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as
$$ begin execute p_sql; return '(none)'; exception when others then return sqlerrm; end $$;
create function pg_temp.balance(n int) returns numeric language sql as
$$ select coin_balance from public.profiles where id = pg_temp.u(n) $$;
create function pg_temp.age() returns void language sql as $$
  update public.bets set opened_at = opened_at - interval '1 minute',
                         closed_at = closed_at - interval '1 minute';
  update public.trades set created_at = created_at - interval '1 minute';
$$;
create function pg_temp.price(n int, p numeric) returns void language sql as
$$ update public.teams set price = p where id = pg_temp.club(n) $$;
create temp table ids (name text primary key, id bigint);
grant select on ids to authenticated;

-- ---------- Pure helpers ----------

do $$ begin
  assert public.bet_value('down', 100, 70, 63) = 110, 'Under at -10%';
  assert public.bet_value('down', 100, 70, 0) = 200, 'Under at price 0 doubles';
  assert public.bet_value('down', 100, 70, 140) = 0, 'Under at double the price: 0';
  assert public.bet_value('down', 100, 70, 300) = 0, 'Under never below 0';
  assert public.bet_value('up', 100, 70, 84) = 120, 'Over at +20%';
  assert public.bet_bonus(100, 70, 60) = 100 * (1 - 60 / 70::numeric), 'Under bonus';
  assert public.bet_bonus(100, 70, 140) = 25, 'bonus capped at 25% of the stake';
  assert public.bet_bonus(100, 70, null) = 0, 'no target: no bonus';
  assert public.bet_fee(100, 70, 85) = 0.5 * 100 * (85 / 70::numeric - 1), 'fee is half the stop amount';
  assert public.bet_fee(100, 70, null) = 0, 'no stop: no fee';
  assert public.open_bets_value(pg_temp.u(1)) = 0, 'no bets: 0';
end $$;

-- ---------- Under without levels: place, value, cash out ----------

do $$ declare v_id bigint; v numeric; begin
  perform pg_temp.as_user(1);
  v_id := public.place_bet(pg_temp.club(1), 'down', 100);
  insert into ids values ('plain', v_id);
  assert pg_temp.balance(1) = 900, 'stake deducted: ' || pg_temp.balance(1);
  assert (select user_id = pg_temp.u(1) and team_id = pg_temp.club(1) and direction = 'down' and stake = 100
                 and entry_price = 70 and target is null and stop is null and opened_at = now()
                 and closed_at is null and payout is null and closed_how is null
          from public.bets where id = v_id), 'bet row';
  assert public.open_bets_value(pg_temp.u(1)) = 100, 'open value at entry';

  perform pg_temp.price(1, 63);
  assert (select closed_at is null from public.bets where id = v_id), 'no levels: stays open';
  assert public.open_bets_value(pg_temp.u(1)) = 110, 'open value at 63';

  perform pg_temp.age();
  v := public.cash_out_bet(v_id);
  assert v = 110, 'cash out pays the value: ' || v;
  assert pg_temp.balance(1) = 1010, 'balance after cash out: ' || pg_temp.balance(1);
  assert (select closed_how = 'cashed_out' and payout = 110 and closed_at = now() from public.bets where id = v_id),
    'closed as cashed_out';
  assert public.open_bets_value(pg_temp.u(1)) = 0, 'closed bets not counted';
end $$;

-- ---------- Under with levels: target ----------

do $$ declare v_id bigint; n record; begin
  perform pg_temp.age();
  perform pg_temp.as_user(2);
  v_id := public.place_bet(pg_temp.club(2), 'down', 100, 60, 85);
  insert into ids values ('target', v_id);
  assert pg_temp.balance(2) = 900, 'stake deducted';
  perform pg_temp.price(2, 65);
  assert (select closed_at is null from public.bets where id = v_id), 'between the levels: open';
  perform pg_temp.price(2, 60);
  assert (select closed_how = 'target' and payout = 128.57 and closed_at = now() from public.bets where id = v_id),
    'target: 114.29 + 14.29 = 128.57, got ' || (select payout from public.bets where id = v_id);
  assert pg_temp.balance(2) = 1028.57, 'target paid: ' || pg_temp.balance(2);
  select * into n from public.notifications where user_id = pg_temp.u(2);
  assert n.kind = 'bet_target' and n.threshold = 60 and n.price = 128.57 and n.team_name = 'Club 2'
         and n.team_id = pg_temp.club(2), 'bet_target notification';

  -- Settled once only: later price changes and cash outs do nothing.
  perform pg_temp.price(2, 50);
  perform pg_temp.price(2, 100);
  assert pg_temp.balance(2) = 1028.57, 'not paid again';
  assert (select count(*) from public.notifications where user_id = pg_temp.u(2)) = 1, 'one notification';
  assert (select closed_how = 'target' and payout = 128.57 from public.bets where id = v_id), 'row unchanged';
  perform pg_temp.age();
  assert pg_temp.err(format('select public.cash_out_bet(%s)', v_id)) = 'Bet not found or already closed',
    'cash out a settled bet';
  assert pg_temp.balance(2) = 1028.57, 'still not paid again';

  -- Automatic settlement doesn't count toward the gap: a bet straight after.
  update public.bets set opened_at = now() - interval '1 minute' where id = v_id;
  update public.bets set closed_at = now() where id = v_id;
  perform public.place_bet(pg_temp.club(2), 'down', 10);
end $$;

-- ---------- Under with levels: stop, filled beyond its level ----------

do $$ declare v_id bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(3);
  v_id := public.place_bet(pg_temp.club(3), 'down', 100, 60, 85);
  perform pg_temp.price(3, 92);
  assert (select closed_how = 'stop' and payout = 68.57 from public.bets where id = v_id),
    'stop at 92: 68.57, got ' || (select payout from public.bets where id = v_id);
  assert pg_temp.balance(3) = 968.57, 'stop paid: ' || pg_temp.balance(3);
  assert exists (select 1 from public.notifications where user_id = pg_temp.u(3)
                 and kind = 'bet_stop' and threshold = 85 and price = 68.57 and team_name = 'Club 3'), 'bet_stop notification';
end $$;

-- ---------- Over with levels: target, and the bonus cap ----------

do $$ declare v_id bigint; v_id2 bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(4);
  v_id := public.place_bet(pg_temp.club(4), 'up', 100, 84, 63);
  assert pg_temp.balance(4) = 900, 'Over stake deducted';
  perform pg_temp.price(4, 84);
  assert (select closed_how = 'target' and payout = 140 from public.bets where id = v_id),
    'Over target: 120 + 20 = 140, got ' || (select payout from public.bets where id = v_id);
  assert pg_temp.balance(4) = 1040, 'Over paid';

  perform pg_temp.age();
  v_id2 := public.place_bet(pg_temp.club(5), 'up', 100, 140, 63);
  perform pg_temp.price(5, 140);
  assert (select closed_how = 'target' and payout = 225 from public.bets where id = v_id2),
    'Over T 140: 200 + 25 (capped), got ' || (select payout from public.bets where id = v_id2);
  assert pg_temp.balance(4) = 1165, 'capped bonus paid: ' || pg_temp.balance(4);
end $$;

-- ---------- Over stop ----------

do $$ declare v_id bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(4);
  v_id := public.place_bet(pg_temp.club(6), 'up', 100, 84, 63);
  perform pg_temp.price(6, 60);
  assert (select closed_how = 'stop' and payout = 85.71 from public.bets where id = v_id),
    'Over stop at 60: 85.71, got ' || (select payout from public.bets where id = v_id);
  perform pg_temp.price(6, 70);   -- back for the next test
end $$;

-- ---------- Early cash out with levels ----------

do $$ declare v_id bigint; v numeric; begin
  perform pg_temp.age();
  perform pg_temp.as_user(5);
  v_id := public.place_bet(pg_temp.club(6), 'down', 100, 60, 85);
  perform pg_temp.age();
  v := public.cash_out_bet(v_id);
  assert v = 89.29, 'early cash out: 100 - 10.71 = 89.29, got ' || v;
  assert pg_temp.balance(5) = 989.29, 'early cash out paid: ' || pg_temp.balance(5);
  assert (select closed_how = 'cashed_out' and payout = 89.29 from public.bets where id = v_id), 'closed';
  assert not exists (select 1 from public.notifications where user_id = pg_temp.u(5)), 'no notification for a manual cash out';

  -- The fee never takes a payout below 0: Under at 70, stop 1000, price 130.
  perform pg_temp.age();
  v_id := public.place_bet(pg_temp.club(6), 'down', 100, 60, 1000);
  perform pg_temp.price(6, 130);
  perform pg_temp.age();
  v := public.cash_out_bet(v_id);
  assert v = 0, 'payout floored at 0: ' || v;
  perform pg_temp.price(6, 70);
end $$;

-- ---------- Several bets, several players, one price change ----------

-- One bet per player per club, so four players.
do $$ declare a bigint; b bigint; c bigint; d bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(6);
  a := public.place_bet(pg_temp.club(7), 'down', 100, 60, 85);
  perform pg_temp.as_user(5);
  b := public.place_bet(pg_temp.club(7), 'down', 50, 65, 90);
  perform pg_temp.as_user(3);
  d := public.place_bet(pg_temp.club(7), 'down', 10);            -- no levels: stays open
  perform pg_temp.as_user(7);
  c := public.place_bet(pg_temp.club(7), 'up', 100, 90, 62);
  assert pg_temp.balance(6) = 900 and pg_temp.balance(5) = 839.29 and pg_temp.balance(3) = 958.57
         and pg_temp.balance(7) = 900, 'stakes deducted';

  perform pg_temp.price(7, 58);
  -- a: 100 x (2 - 58/70) + 100 x 10/70 = 131.43; b: 50 x (2 - 58/70) + 50 x 5/70 = 62.14
  -- c (Over, stop 62): 100 x 58/70 = 82.86
  assert (select closed_how = 'target' and payout = 131.43 from public.bets where id = a), 'a target';
  assert (select closed_how = 'target' and payout = 62.14 from public.bets where id = b), 'b target';
  assert (select closed_how = 'stop' and payout = 82.86 from public.bets where id = c), 'c stop';
  assert (select closed_at is null from public.bets where id = d), 'd open';
  assert pg_temp.balance(6) = 900 + 131.43, 'player 6 paid: ' || pg_temp.balance(6);
  assert pg_temp.balance(5) = 839.29 + 62.14, 'player 5 paid: ' || pg_temp.balance(5);
  assert pg_temp.balance(7) = 900 + 82.86, 'player 7 paid';
  assert pg_temp.balance(3) = 958.57, 'player 3 not paid';
  assert (select count(*) from public.notifications where user_id in (pg_temp.u(5), pg_temp.u(6)) and kind = 'bet_target') = 2,
    'two notifications';
  assert public.open_bets_value(pg_temp.u(3)) = public.bet_value('down', 10, 70, 58),
    'open value counts only the open bet';
end $$;

-- ---------- Errors ----------

do $$ declare e text; begin
  perform pg_temp.age();
  perform pg_temp.as_user(8);
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(10), 'down'));
  assert e = 'Bets are only for league clubs', 'CL club: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 0)', pg_temp.club(8), 'down'));
  assert e = 'Stake must be a whole number of coins, at least 1', 'stake 0: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 1.5)', pg_temp.club(8), 'down'));
  assert e = 'Stake must be a whole number of coins, at least 1', 'stake 1.5: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, %L)', pg_temp.club(8), 'down', 'NaN'));
  assert e = 'Stake must be a whole number of coins, at least 1', 'stake NaN: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 1001)', pg_temp.club(8), 'down'));
  assert e = 'Not enough Fan Coins for this bet', 'too many coins: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, 60)', pg_temp.club(8), 'down'));
  assert e = 'Set both a target and a stop, or neither', 'only target: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, null, 85)', pg_temp.club(8), 'down'));
  assert e = 'Set both a target and a stop, or neither', 'only stop: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(8), 'up'));
  assert e = 'Over bets need a target and a stop', 'Over without levels: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, 75, 85)', pg_temp.club(8), 'down'));
  assert e = 'For an Under bet the target must be below the price and the stop above it', 'Under T above: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, 60, 65)', pg_temp.club(8), 'down'));
  assert e = 'For an Under bet the target must be below the price and the stop above it', 'Under X below: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, 60, %L)', pg_temp.club(8), 'down', 'NaN'));
  assert e = 'For an Under bet the target must be below the price and the stop above it', 'Under X NaN: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, 60, 63)', pg_temp.club(8), 'up'));
  assert e = 'For an Over bet the target must be above the price and the stop below it', 'Over T below: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, %L, 63)', pg_temp.club(8), 'up', 'Infinity'));
  assert e = 'For an Over bet the target must be above the price and the stop below it', 'Over T Infinity: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, 0, 85)', pg_temp.club(8), 'down'));
  assert e = 'Target and stop must be at least 0.01', 'T 0: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100, 84, 0)', pg_temp.club(8), 'up'));
  assert e = 'Target and stop must be at least 0.01', 'Over X 0: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(8), 'sideways'));
  assert e = 'Invalid bet direction', 'direction: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', gen_random_uuid(), 'down'));
  assert e = 'Team not found', 'no such club: ' || e;
  assert pg_temp.balance(8) = 1000 and not exists (select 1 from public.bets where user_id = pg_temp.u(8)),
    'nothing placed, nothing taken';

  perform pg_temp.as_anon();
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(8), 'down'));
  assert e = 'Sign in required', 'signed out place: ' || e;
  e := pg_temp.err('select public.cash_out_bet(1)');
  assert e = 'Sign in required', 'signed out cash out: ' || e;
end $$;

-- A club at price 0 can't take a bet.
do $$ declare e text; begin
  perform pg_temp.as_user(8);
  perform pg_temp.price(9, 0);
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(9), 'down'));
  assert e = 'This club can''t take bets at a price of 0', 'price 0: ' || e;
  perform pg_temp.price(9, 70);
end $$;

-- ---------- Locked club ----------

do $$ declare e text; v_id bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(8);
  v_id := public.place_bet(pg_temp.club(8), 'down', 100, 60, 85);
  insert into ids values ('locked', v_id);
  insert into public.fixtures (source_match_id, home_team_id, away_team_id, home_team_name, away_team_name, kickoff)
  values ('bets-lock', pg_temp.club(8), null, 'Club 8', 'Visitors', now() - interval '1 hour');
  perform pg_temp.age();
  perform pg_temp.as_user(9);   -- player 8 already has a bet on this club
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(8), 'down'));
  assert e = 'Trading on this team is paused until its match result (Club 8 v Visitors) has been priced.',
    'locked place: ' || e;
  perform pg_temp.as_user(8);
  e := pg_temp.err(format('select public.cash_out_bet(%s)', v_id));
  assert e = 'Trading on this team is paused until its match result (Club 8 v Visitors) has been priced.',
    'locked cash out: ' || e;
  -- The price still settles it while locked.
  perform pg_temp.price(8, 60);
  assert (select closed_how = 'target' from public.bets where id = v_id), 'settles while locked';
  delete from public.fixtures where source_match_id = 'bets-lock';
end $$;

-- ---------- The few-seconds gap ----------

do $$ declare e text; v_id bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(9);
  perform public.trade(pg_temp.club(3), 'buy', 1);
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(1), 'down'));
  assert e = 'Please wait a few seconds between trades', 'bet straight after a trade: ' || e;

  perform pg_temp.age();
  v_id := public.place_bet(pg_temp.club(1), 'down', 100);
  e := pg_temp.err(format('select public.trade(%L, %L, 1)', pg_temp.club(3), 'buy'));
  assert e = 'Please wait a few seconds between trades', 'trade straight after placing: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(2), 'down'));
  assert e = 'Please wait a few seconds between trades', 'bet straight after placing: ' || e;
  e := pg_temp.err(format('select public.cash_out_bet(%s)', v_id));
  assert e = 'Please wait a few seconds between trades', 'cash out straight after placing: ' || e;

  perform pg_temp.age();
  perform public.trade(pg_temp.club(3), 'buy', 1);
  e := pg_temp.err(format('select public.cash_out_bet(%s)', v_id));
  assert e = 'Please wait a few seconds between trades', 'cash out straight after a trade: ' || e;

  perform pg_temp.age();
  perform public.cash_out_bet(v_id);
  e := pg_temp.err(format('select public.trade(%L, %L, 1)', pg_temp.club(3), 'buy'));
  assert e = 'Please wait a few seconds between trades', 'trade straight after cashing out: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(1), 'down'));
  assert e = 'Please wait a few seconds between trades', 'bet straight after cashing out: ' || e;

  -- Another player isn't held up.
  perform pg_temp.as_user(1);
  perform public.place_bet(pg_temp.club(1), 'down', 1);
end $$;

-- ---------- One bet per club, and no hedging ----------
-- A player can hold at most one open bet on a club, can't bet Under on a club
-- they own shares in, and can't buy shares in a club they have an Under bet
-- on, whatever order they try it in. Over with shares is fine (both gain
-- together), and selling is always allowed.

insert into auth.users (id, email) values (pg_temp.u(10), 'b10@example.com'), (pg_temp.u(11), 'b11@example.com');
update public.profiles set coin_balance = 1000 where id in (pg_temp.u(10), pg_temp.u(11));
insert into public.teams (id, name, league, league_label, tier, price)
select pg_temp.club(n), 'Club ' || n, 'epl', 'Premier League', 'B', 70 from generate_series(11, 15) n;

do $$ declare e text; v_under bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(10);

  -- Under first: no second bet either way, no buying; Under then Over refused.
  v_under := public.place_bet(pg_temp.club(11), 'down', 100);
  perform pg_temp.age();
  e := pg_temp.err(format('select public.place_bet(%L, %L, 50)', pg_temp.club(11), 'down'));
  assert e = 'You already have a bet on this club', 'second Under: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 50, 90, 60)', pg_temp.club(11), 'up'));
  assert e = 'You already have a bet on this club', 'Over after Under: ' || e;
  e := pg_temp.err(format('select public.trade(%L, %L, 1)', pg_temp.club(11), 'buy'));
  assert e = 'You can''t buy shares in a club you have an Under bet on', 'buy after Under: ' || e;

  -- Over first: no Under after it; buying shares alongside it is allowed.
  perform public.place_bet(pg_temp.club(12), 'up', 100, 90, 60);
  perform pg_temp.age();
  e := pg_temp.err(format('select public.place_bet(%L, %L, 50)', pg_temp.club(12), 'down'));
  assert e = 'You already have a bet on this club', 'Under after Over: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 50, 95, 65)', pg_temp.club(12), 'up'));
  assert e = 'You already have a bet on this club', 'second Over: ' || e;
  perform public.trade(pg_temp.club(12), 'buy', 1);
  perform pg_temp.age();

  -- Shares first: no Under, but Over is fine.
  perform public.trade(pg_temp.club(13), 'buy', 2);
  perform pg_temp.age();
  e := pg_temp.err(format('select public.place_bet(%L, %L, 50)', pg_temp.club(13), 'down'));
  assert e = 'You can''t bet Under on a club you own shares in', 'Under with shares: ' || e;
  e := pg_temp.err(format('select public.place_bet(%L, %L, 50, 60, 85)', pg_temp.club(13), 'down'));
  assert e = 'You can''t bet Under on a club you own shares in', 'Under with levels with shares: ' || e;
  perform public.place_bet(pg_temp.club(13), 'up', 50, 90, 60);
  perform pg_temp.age();

  -- Shares sold down to none: Under is allowed again.
  perform public.trade(pg_temp.club(14), 'buy', 2);
  perform pg_temp.age();
  perform public.trade(pg_temp.club(14), 'sell', 2);
  perform pg_temp.age();
  perform public.place_bet(pg_temp.club(14), 'down', 50);
  perform pg_temp.age();

  -- Once the Under bet closes, the club is free again.
  perform public.cash_out_bet(v_under);
  perform pg_temp.age();
  perform public.trade(pg_temp.club(11), 'buy', 1);
  perform pg_temp.age();
  e := pg_temp.err(format('select public.place_bet(%L, %L, 50)', pg_temp.club(11), 'down'));
  assert e = 'You can''t bet Under on a club you own shares in', 'Under after buying once the bet closed: ' || e;

  -- The end state: never two open bets on a club, never shares beside an open Under.
  assert not exists (select 1 from public.bets where user_id = pg_temp.u(10) and closed_at is null
                     group by team_id having count(*) > 1), 'two open bets on one club';
  assert not exists (select 1 from public.bets b join public.holdings h on h.user_id = b.user_id and h.team_id = b.team_id
                     where b.user_id = pg_temp.u(10) and b.closed_at is null and b.direction = 'down' and h.shares > 0),
    'shares beside an open Under bet';
  -- Spent: Under 100 (back 100), Over 100, 1 share at 70, 2 at 70, Over 50,
  -- 2 bought and sold at 70, Under 50, 1 share at 70. Refusals took nothing.
  assert pg_temp.balance(10) = 1000 - 100 + 100 - 100 - 70 - 140 - 50 - 50 - 70, 'refusals took nothing: ' || pg_temp.balance(10);
end $$;

-- Selling is always allowed, even beside an Under bet (shares bought before
-- these rules existed).
do $$ begin
  perform pg_temp.age();
  perform pg_temp.as_user(11);
  perform public.place_bet(pg_temp.club(11), 'down', 100);
  insert into public.holdings (user_id, team_id, shares) values (pg_temp.u(11), pg_temp.club(11), 3);
  perform pg_temp.age();
  perform public.trade(pg_temp.club(11), 'sell', 3);
  assert (select shares from public.holdings where user_id = pg_temp.u(11) and team_id = pg_temp.club(11)) = 0, 'sold';
  assert pg_temp.balance(11) = 1000 - 100 + 210, 'paid for the shares: ' || pg_temp.balance(11);
end $$;

-- ---------- Closed clubs ----------

do $$ declare e text; begin
  perform pg_temp.age();
  perform pg_temp.as_user(11);
  update public.teams set closed = true where id = pg_temp.club(15);
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(15), 'down'));
  assert e = 'Trading on this club has closed.', 'closed club: ' || e;
  assert e = pg_temp.err(format('select public.trade(%L, %L, 1)', pg_temp.club(15), 'buy')), 'same message as trade()';
  assert not exists (select 1 from public.bets where team_id = pg_temp.club(15)), 'no bet on a closed club';
end $$;

-- ---------- Other players, and who can call what ----------

do $$ declare e text; v_id bigint; begin
  perform pg_temp.age();
  perform pg_temp.as_user(1);
  v_id := public.place_bet(pg_temp.club(2), 'down', 100);
  insert into ids values ('mine', v_id);
  perform pg_temp.age();
  perform pg_temp.as_user(2);
  e := pg_temp.err(format('select public.cash_out_bet(%s)', v_id));
  assert e = 'Bet not found or already closed', 'someone else''s bet: ' || e;
  assert (select closed_at is null from public.bets where id = v_id), 'still open';
end $$;

set role authenticated;
do $$ begin perform pg_temp.as_user(2); end $$;
do $$ declare e text; begin
  assert not exists (select 1 from public.bets where id = (select id from ids where name = 'mine')),
    'another player can''t see the bet';
  assert exists (select 1 from public.bets where user_id = pg_temp.u(2)), 'own bets visible';
  assert not exists (select 1 from public.bets where user_id <> pg_temp.u(2)), 'only own bets';
  e := pg_temp.err(format('insert into public.bets (user_id, team_id, direction, stake, entry_price) values (%L, %L, %L, 1, 1)',
                          pg_temp.u(2), pg_temp.club(1), 'down'));
  assert e like 'permission denied%', 'players can''t insert: ' || e;
  e := pg_temp.err('update public.bets set payout = 1000000');
  assert e like 'permission denied%', 'players can''t update: ' || e;
  e := pg_temp.err('delete from public.bets');
  assert e like 'permission denied%', 'players can''t delete: ' || e;
  e := pg_temp.err('select public.open_bets_value(auth.uid())');
  assert e like 'permission denied%', 'players can''t call open_bets_value: ' || e;
end $$;
reset role;

set role anon;
do $$ declare e text; begin
  e := pg_temp.err(format('select public.place_bet(%L, %L, 100)', pg_temp.club(1), 'down'));
  assert e like 'permission denied%', 'anon place_bet: ' || e;
  assert public.bet_value('down', 100, 70, 63) = 110, 'anon can use the helpers';
end $$;
reset role;

do $$ declare f text; begin
  foreach f in array array['public.place_bet(uuid,text,numeric,numeric,numeric)', 'public.cash_out_bet(bigint)'] loop
    assert not has_function_privilege('anon', f, 'execute'), 'anon can run ' || f;
    assert has_function_privilege('authenticated', f, 'execute'), 'players cannot run ' || f;
  end loop;
  foreach f in array array['public.bet_value(text,numeric,numeric,numeric)', 'public.bet_bonus(numeric,numeric,numeric)',
                           'public.bet_fee(numeric,numeric,numeric)'] loop
    assert has_function_privilege('anon', f, 'execute'), 'anon cannot run ' || f;
    assert has_function_privilege('authenticated', f, 'execute'), 'players cannot run ' || f;
  end loop;
  assert not has_function_privilege('anon', 'public.open_bets_value(uuid)', 'execute'), 'anon open_bets_value';
  assert not has_function_privilege('authenticated', 'public.open_bets_value(uuid)', 'execute'), 'players open_bets_value';
  assert not has_table_privilege('anon', 'public.bets', 'insert'), 'anon insert';
  -- Players can only read the table (row security limits it to their own bets).
  assert not has_table_privilege('anon', 'public.bets', 'select'), 'anon select';
  assert has_table_privilege('authenticated', 'public.bets', 'select'), 'players select';
  assert not has_table_privilege('authenticated', 'public.bets', 'insert, update, delete, truncate, references, trigger'),
    'players have only select';
  assert not has_table_privilege('anon', 'public.bets', 'insert, update, delete, truncate, references, trigger'),
    'anon has nothing';
  assert not has_table_privilege('authenticated', 'public.bets', 'update'), 'players update';
  assert not has_sequence_privilege('authenticated', 'public.bets_id_seq', 'usage'), 'players use the sequence';
end $$;

do $$ begin perform set_config('request.jwt.claims', '', false); end $$;
rollback;
