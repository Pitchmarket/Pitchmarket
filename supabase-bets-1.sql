-- PitchMarket bets (Under and Over, with optional levels), part 1: the
-- database, 2 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-stats-1.sql. Safe to run more than once. supabase-schema.sql
-- already includes it.
--
-- What changes:
--   * New table bets: one row per bet on a league club. direction is
--     'down' (Under: the club going down) or 'up' (Over: going up, only
--     with levels). stake is in coins, entry_price the club's price when
--     placed, target and stop the optional levels (both or neither, never
--     changed). When it closes: closed_at, payout and closed_how
--     (cashed_out, target or stop). Players can read their own bets
--     (select only); every change goes through the functions below.
--   * bet_value, bet_bonus and bet_fee: the value of a bet at a price,
--     the bonus for hitting the target (capped at 25% of the stake) and
--     the fee for cashing out a bet with levels early (half the loss at
--     the stop). Anyone can call them (the site uses them for previews).
--   * open_bets_value(player): the player's open bets at current prices
--     (no bonus, no fee). Not callable by players.
--   * get_leaderboard, player_value (so league join values and emails)
--     and take_portfolio_snapshots now include open bets.
--   * place_bet and cash_out_bet, for signed-in players, with the same
--     checks as trade(): closed clubs, locks, the few-seconds gap, enough
--     coins.
--   * No hedging: one open bet per player per club (Under or Over), no
--     Under on a club the player owns shares in, and trade() refuses
--     buying shares in a club the player has an open Under bet on
--     (selling is always allowed; Over beside shares is fine).
--   * trade(), place_bet and cash_out_bet share the few-seconds gap: any
--     trade, bet placed or bet cashed out by the player counts.
--     Automatic settlement doesn't. trade() now takes its lock on the
--     club before the one on the player, the same order as a price
--     change paying out bets, so the two can't deadlock.
--   * settle_bets trigger on teams: when a club's price changes (by any
--     path), every open bet on it whose target or stop the new price
--     reaches or passes is paid out at once, with a bell notification
--     (new kinds bet_target and bet_stop: threshold is the level, price
--     the payout).

begin;

-- ---------- Table ----------

create table if not exists public.bets (
  id           bigserial primary key,
  user_id      uuid not null references auth.users(id) on delete cascade,
  team_id      uuid not null references public.teams(id) on delete cascade,
  direction    text not null check (direction in ('up', 'down')),
  stake        numeric not null,
  entry_price  numeric not null,
  target       numeric,
  stop         numeric,
  opened_at    timestamptz not null default now(),
  closed_at    timestamptz,
  payout       numeric,
  closed_how   text check (closed_how in ('cashed_out', 'target', 'stop'))
);
create index if not exists bets_user_opened on public.bets (user_id, opened_at);
create index if not exists bets_team_open on public.bets (team_id) where closed_at is null;
alter table public.bets enable row level security;
drop policy if exists "users see own bets" on public.bets;
create policy "users see own bets" on public.bets
  for select using (auth.uid() = user_id);
revoke all on public.bets from anon, authenticated;
grant select on public.bets to authenticated;
revoke all on sequence public.bets_id_seq from anon, authenticated;

-- For bet_target and bet_stop, threshold is the level hit and price the payout.
alter table public.notifications drop constraint if exists notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
  check (kind in ('below', 'above', 'cashout', 'refund', 'bet_target', 'bet_stop'));

-- ---------- Trading ----------

-- Whether the player traded, placed a bet or cashed one out in the last 3
-- seconds. Bets paid out by a price change don't count.
create or replace function public.trade_gap_active(p_user uuid)
 returns boolean
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select exists (
           select 1 from trades
           where user_id = p_user and created_at > now() - interval '3 seconds')
      or exists (
           select 1 from bets
           where user_id = p_user
             and (opened_at > now() - interval '3 seconds'
                  or (closed_how = 'cashed_out' and closed_at > now() - interval '3 seconds')));
$function$;
revoke execute on function public.trade_gap_active(uuid) from public, anon, authenticated;

-- Buy or sell whole shares at the price stored in the database. Refuses
-- closed clubs, while the club is locked for a match (see
-- team_lock_reason), and buying in a club the player has an open Under bet
-- on.
create or replace function public.trade(p_team_id uuid, p_side text, p_qty numeric)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_price numeric;
  v_balance numeric;
  v_cost numeric;
  v_shares numeric;
  v_lock text;
  v_closed boolean;
  v_stage text;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;
  -- NaN and Infinity sort above every number, so the upper cap rejects them too.
  if p_qty is null or p_qty <= 0 or p_qty > 1000000 or p_qty <> trunc(p_qty) then
    raise exception 'Quantity must be a whole number greater than zero';
  end if;

  -- Shared lock: an approval committing a new price (or closing the club)
  -- waits for this trade, and this trade waits for it, so a trade never
  -- goes through at a price that is being replaced. Taken before the
  -- player's lock, the same order as a price change paying out bets.
  select price, closed, ucl_stage into v_price, v_closed, v_stage from teams where id = p_team_id for share;

  -- Every trade by this player waits here until their previous one finishes.
  select coin_balance into v_balance from profiles where id = auth.uid() for update;
  if v_balance is null then
    raise exception 'Sign in required';
  end if;

  -- One trade (or bet placed or cashed out) every 3 seconds per player, so
  -- a script can't fire hundreds of trades. Checked after the lock above,
  -- so two at once can't both pass.
  if trade_gap_active(auth.uid()) then
    raise exception 'Please wait a few seconds between trades';
  end if;

  if v_price is null then
    raise exception 'Team not found';
  end if;

  if v_closed then
    if v_stage = 'out' then
      raise exception 'This club is out of the Champions League. Trading has closed.';
    elsif v_stage = 'winners' then
      raise exception 'The Champions League is over for this season. Trading has closed.';
    else
      raise exception 'Trading on this club has closed.';
    end if;
  end if;

  v_lock := team_lock_reason(p_team_id);
  if v_lock is not null then
    raise exception '%', v_lock;
  end if;

  v_cost := v_price * p_qty;

  if p_side = 'buy' then
    -- Shares beside an Under bet would hedge it: whichever way the price
    -- moves, one side gains. Selling is always allowed.
    if exists (select 1 from bets where user_id = auth.uid() and team_id = p_team_id
               and direction = 'down' and closed_at is null) then
      raise exception 'You can''t buy shares in a club you have an Under bet on';
    end if;
    if v_balance < v_cost then
      raise exception 'Not enough Fan Coins for this trade';
    end if;

    update profiles set coin_balance = coin_balance - v_cost where id = auth.uid();

    insert into holdings (user_id, team_id, shares)
      values (auth.uid(), p_team_id, p_qty)
      on conflict (user_id, team_id)
      do update set shares = holdings.shares + p_qty;

  elsif p_side = 'sell' then
    select shares into v_shares from holdings
      where user_id = auth.uid() and team_id = p_team_id for update;
    if v_shares is null or v_shares < p_qty then
      raise exception 'You do not own that many shares';
    end if;

    update holdings set shares = shares - p_qty
      where user_id = auth.uid() and team_id = p_team_id;

    update profiles set coin_balance = coin_balance + v_cost where id = auth.uid();

  else
    raise exception 'Invalid trade side';
  end if;

  insert into trades (user_id, team_id, side, qty, price)
    values (auth.uid(), p_team_id, p_side, p_qty, v_price);
end;
$function$;

-- ---------- Bets ----------

-- What a bet of p_stake coins placed at p_entry is worth at p_price, before
-- any bonus or fee. Under (down): stake x (2 - price/entry), never below 0.
-- Over (up): stake x price/entry.
create or replace function public.bet_value(p_direction text, p_stake numeric, p_entry numeric, p_price numeric)
 returns numeric
 language sql
 immutable
 set search_path = public
as $function$
  select case p_direction
           when 'down' then greatest(0, p_stake * (2 - p_price / p_entry))
           when 'up' then p_stake * p_price / p_entry
         end;
$function$;

-- The bonus for hitting the target: the stake times the predicted move,
-- capped at a quarter of the stake. 0 with no target.
create or replace function public.bet_bonus(p_stake numeric, p_entry numeric, p_target numeric)
 returns numeric
 language sql
 immutable
 set search_path = public
as $function$
  select case when p_target is null then 0
              else least(p_stake * abs(p_target / p_entry - 1), 0.25 * p_stake) end;
$function$;

-- The fee for cashing out a bet with levels before either is hit: half the
-- loss the bet would make at its stop. 0 with no stop.
create or replace function public.bet_fee(p_stake numeric, p_entry numeric, p_stop numeric)
 returns numeric
 language sql
 immutable
 set search_path = public
as $function$
  select coalesce(0.5 * p_stake * abs(p_stop / p_entry - 1), 0);
$function$;

revoke execute on function public.bet_value(text, numeric, numeric, numeric) from public;
revoke execute on function public.bet_bonus(numeric, numeric, numeric) from public;
revoke execute on function public.bet_fee(numeric, numeric, numeric) from public;
grant execute on function public.bet_value(text, numeric, numeric, numeric) to anon, authenticated;
grant execute on function public.bet_bonus(numeric, numeric, numeric) to anon, authenticated;
grant execute on function public.bet_fee(numeric, numeric, numeric) to anon, authenticated;

-- A player's open bets at current prices (no bonus, no fee); 0 with none.
create or replace function public.open_bets_value(p_user uuid)
 returns numeric
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select coalesce(sum(bet_value(b.direction, b.stake, b.entry_price, t.price)), 0)
  from bets b
  join teams t on t.id = b.team_id
  where b.user_id = p_user and b.closed_at is null;
$function$;
revoke execute on function public.open_bets_value(uuid) from public, anon, authenticated;

-- Bet p_stake whole coins on a league club going down ('down', Under) or
-- up ('up', Over) from its current price, with an optional target and stop
-- (both or neither; Over needs both). The stake leaves the balance now.
-- One open bet per player per club, and no Under on a club the player owns
-- shares in, so a bet can't be hedged. Returns the new bet's id.
create or replace function public.place_bet(p_team_id uuid, p_direction text, p_stake numeric,
                                            p_target numeric default null, p_stop numeric default null)
 returns bigint
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_price numeric;
  v_league text;
  v_closed boolean;
  v_stage text;
  v_balance numeric;
  v_lock text;
  v_id bigint;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;
  if p_direction is null or p_direction not in ('up', 'down') then
    raise exception 'Invalid bet direction';
  end if;

  -- Same lock order as trade(): the club (shared, so a new price waits for
  -- this bet and this bet waits for it), then the player.
  select price, league, closed, ucl_stage into v_price, v_league, v_closed, v_stage
    from teams where id = p_team_id for share;
  select coin_balance into v_balance from profiles where id = auth.uid() for update;
  if v_balance is null then
    raise exception 'Sign in required';
  end if;
  if v_price is null then
    raise exception 'Team not found';
  end if;
  -- The same messages as trade().
  if v_closed then
    if v_stage = 'out' then
      raise exception 'This club is out of the Champions League. Trading has closed.';
    elsif v_stage = 'winners' then
      raise exception 'The Champions League is over for this season. Trading has closed.';
    else
      raise exception 'Trading on this club has closed.';
    end if;
  end if;

  if v_league not in ('epl', 'laliga', 'seriea', 'bundesliga', 'ligue1', 'championship',
                      'portugal', 'eredivisie', 'brazil') then
    raise exception 'Bets are only for league clubs';
  end if;
  -- NaN sorts above every number, so the balance check below can't catch it.
  if p_stake is null or p_stake = 'NaN' or p_stake < 1 or p_stake <> trunc(p_stake) then
    raise exception 'Stake must be a whole number of coins, at least 1';
  end if;
  if p_stake > v_balance then
    raise exception 'Not enough Fan Coins for this bet';
  end if;
  if (p_target is null) <> (p_stop is null) then
    raise exception 'Set both a target and a stop, or neither';
  end if;
  if p_direction = 'up' and p_target is null then
    raise exception 'Over bets need a target and a stop';
  end if;
  -- The upper bounds keep out Infinity and NaN (which sorts above it).
  if p_target is not null then
    if p_direction = 'down' and not (p_target < v_price and v_price < p_stop and p_stop < 'Infinity') then
      raise exception 'For an Under bet the target must be below the price and the stop above it';
    end if;
    if p_direction = 'up' and not (p_stop < v_price and v_price < p_target and p_target < 'Infinity') then
      raise exception 'For an Over bet the target must be above the price and the stop below it';
    end if;
    if p_target < 0.01 or p_stop < 0.01 then
      raise exception 'Target and stop must be at least 0.01';
    end if;
  end if;
  -- A bet's value is measured against its entry price.
  if v_price <= 0 then
    raise exception 'This club can''t take bets at a price of 0';
  end if;
  -- No hedging: one bet per club (never Under and Over together), and no
  -- Under beside shares. Checked under the player's lock above, which every
  -- trade and bet by this player also takes, so two calls at once can't
  -- both pass.
  if exists (select 1 from bets where user_id = auth.uid() and team_id = p_team_id and closed_at is null) then
    raise exception 'You already have a bet on this club';
  end if;
  if p_direction = 'down' and exists (select 1 from holdings where user_id = auth.uid()
                                      and team_id = p_team_id and shares > 0) then
    raise exception 'You can''t bet Under on a club you own shares in';
  end if;

  v_lock := team_lock_reason(p_team_id);
  if v_lock is not null then
    raise exception '%', v_lock;
  end if;
  if trade_gap_active(auth.uid()) then
    raise exception 'Please wait a few seconds between trades';
  end if;

  update profiles set coin_balance = coin_balance - p_stake where id = auth.uid();
  insert into bets (user_id, team_id, direction, stake, entry_price, target, stop)
  values (auth.uid(), p_team_id, p_direction, p_stake, v_price, p_target, p_stop)
  returning id into v_id;
  return v_id;
end;
$function$;
revoke execute on function public.place_bet(uuid, text, numeric, numeric, numeric) from public, anon;
grant execute on function public.place_bet(uuid, text, numeric, numeric, numeric) to authenticated;

-- Close one of your open bets at the club's current price: its value, less
-- the early-exit fee if it has levels, never below 0, to 2 decimal places.
-- Returns the payout.
create or replace function public.cash_out_bet(p_bet_id bigint)
 returns numeric
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_team uuid;
  v_price numeric;
  v_lock text;
  b bets%rowtype;
  v_payout numeric;
begin
  if auth.uid() is null then
    raise exception 'Sign in required';
  end if;

  select team_id into v_team from bets where id = p_bet_id and user_id = auth.uid() and closed_at is null;
  if v_team is null then
    raise exception 'Bet not found or already closed';
  end if;

  -- Same lock order as trade() and a price change: the club (shared), the
  -- player, then the bet. A price change settling this bet finishes first,
  -- and the bet is then found closed below.
  select price into v_price from teams where id = v_team for share;
  perform 1 from profiles where id = auth.uid() for update;
  select * into b from bets where id = p_bet_id and user_id = auth.uid() and closed_at is null for update;
  if b.id is null then
    raise exception 'Bet not found or already closed';
  end if;

  v_lock := team_lock_reason(v_team);
  if v_lock is not null then
    raise exception '%', v_lock;
  end if;
  if trade_gap_active(auth.uid()) then
    raise exception 'Please wait a few seconds between trades';
  end if;

  v_payout := round(greatest(0, bet_value(b.direction, b.stake, b.entry_price, v_price)
                                - bet_fee(b.stake, b.entry_price, b.stop)), 2);
  update bets set closed_at = now(), payout = v_payout, closed_how = 'cashed_out' where id = b.id;
  update profiles set coin_balance = coin_balance + v_payout where id = auth.uid();
  return v_payout;
end;
$function$;
revoke execute on function public.cash_out_bet(bigint) from public, anon;
grant execute on function public.cash_out_bet(bigint) to authenticated;

-- ---------- Settlement ----------

-- When a club's price changes, pay out every open bet on it whose target or
-- stop the new price reaches or passes, at the new price: target = value +
-- bonus, stop = value, rounded to 2 decimal places. Players are paid in a
-- fixed order (by player, then bet), so two price changes at once can't
-- deadlock; each bet row is locked first, so a cash out can't also pay it.
create or replace function public.settle_bets()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  b record;
  v_how text;
  v_payout numeric;
begin
  for b in
    select * from bets
    where team_id = new.id
      and closed_at is null
      and target is not null
      and ((direction = 'down' and (new.price <= target or new.price >= stop))
        or (direction = 'up' and (new.price >= target or new.price <= stop)))
    order by user_id, id
    for update
  loop
    v_how := case when (b.direction = 'down' and new.price <= b.target)
                    or (b.direction = 'up' and new.price >= b.target)
                  then 'target' else 'stop' end;
    v_payout := round(bet_value(b.direction, b.stake, b.entry_price, new.price)
                      + case when v_how = 'target' then bet_bonus(b.stake, b.entry_price, b.target) else 0 end, 2);

    update bets set closed_at = now(), payout = v_payout, closed_how = v_how where id = b.id;
    update profiles set coin_balance = coin_balance + v_payout where id = b.user_id;
    insert into notifications (user_id, team_id, kind, threshold, price, team_name)
    values (b.user_id, new.id, 'bet_' || v_how,
            case when v_how = 'target' then b.target else b.stop end, v_payout, new.name);
  end loop;
  return new;
end;
$function$;

drop trigger if exists settle_bets on public.teams;
create trigger settle_bets
  after update of price on public.teams
  for each row when (new.price is distinct from old.price)
  execute function public.settle_bets();

-- ---------- Open bets count in every portfolio value ----------

-- Leaderboard: coins plus holdings plus open bets at current prices.
create or replace function public.get_leaderboard(p_limit integer default 20)
 returns table(display_name text, portfolio_value numeric, tier text)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select top.display_name, top.portfolio_value, user_tier(top.id) as tier
  from (
    select
      p.id,
      coalesce(p.display_name, 'Trader') as display_name,
      p.coin_balance + coalesce(sum(h.shares * t.price), 0) + open_bets_value(p.id) as portfolio_value
    from profiles p
    left join holdings h on h.user_id = p.id
    left join teams t on t.id = h.team_id
    where not p.hidden_from_leaderboard
    group by p.id, p.display_name, p.coin_balance
    order by portfolio_value desc
    limit p_limit
  ) top
  order by top.portfolio_value desc;
$function$;

-- A player's value (also used by leagues and emails).
create or replace function public.player_value(p_user uuid)
 returns numeric
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select p.coin_balance + coalesce(sum(h.shares * t.price), 0) + open_bets_value(p.id)
  from profiles p
  left join holdings h on h.user_id = p.id
  left join teams t on t.id = h.team_id
  where p.id = p_user
  group by p.id, p.coin_balance;
$function$;

-- Records each player's portfolio value (coins plus holdings and open bets at current
-- prices) for the trading day that just ended. Does nothing until a season start is
-- recorded. Run again on the same day, it updates the day's values.
-- Returns the number of rows written.
create or replace function public.take_portfolio_snapshots()
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_rows integer;
begin
  if season_start() is null then
    return 0;
  end if;
  insert into portfolio_snapshots (user_id, day, value)
  -- The nightly backup runs at 03:23 UTC (3-4am UK time), after the UK date
  -- has turned over, so stamp it with the UK date 6 hours earlier: the
  -- trading day that just ended. A run after 6am UK time stamps that day.
  select p.id, ((now() at time zone 'Europe/London') - interval '6 hours')::date,
         p.coin_balance + coalesce(sum(h.shares * t.price), 0) + open_bets_value(p.id)
  from profiles p
  left join holdings h on h.user_id = p.id
  left join teams t on t.id = h.team_id
  group by p.id, p.coin_balance
  on conflict (user_id, day) do update set value = excluded.value;
  get diagnostics v_rows = row_count;
  return v_rows;
end;
$function$;

commit;
