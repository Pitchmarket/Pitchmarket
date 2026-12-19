-- PitchMarket database schema (Supabase / Postgres).
--
-- Exported from the live project on 18 Nov 2026, with
-- supabase-security-fixes.sql, supabase-price-lag-lock.sql,
-- supabase-trade-cooldown.sql, supabase-names-and-leaderboard.sql,
-- supabase-daily-kickabout.sql, supabase-kickabout-2.sql and
-- supabase-squads.sql applied, and later changes (supabase-error-log.sql,
-- supabase-pro-1.sql, supabase-leagues-1.sql, supabase-ucl-stages.sql,
-- supabase-emails-1.sql, supabase-bets-1.sql, supabase-practice-1.sql) folded in.
-- Running this on an empty Supabase project rebuilds the backend:
-- tables, access rules (RLS), functions and triggers. It creates no
-- data (no teams or players) except the starting payments and emails
-- settings.
--
-- Keep this file in step with the live database. When you change
-- something in the Supabase dashboard, change it here in the same pull
-- request.
--
-- The admin account is identified by email in the policies and in
-- is_admin() below. Search for pitchmarketadmin@gmail.com to
-- change it.

-- =====================================================================
-- Tables
-- =====================================================================

create table public.teams (
  id            uuid primary key default gen_random_uuid(),
  league        text not null,
  league_label  text not null,
  name          text not null,
  tier          text not null,
  price         numeric not null default 10,
  chg           numeric not null default 0,
  updated_at    timestamptz not null default now(),
  league_order  integer not null default 999,
  -- No trading at all on a closed club (out of, or done with, the
  -- Champions League until reopened).
  closed        boolean not null default false,
  -- How far a Champions League club has got this season.
  ucl_stage     text check (ucl_stage in ('league', 'playoff', 'last16', 'quarters', 'semis',
                                          'final', 'out', 'winners', 'refunded'))
);

create table public.profiles (
  id              uuid primary key references auth.users(id) on delete cascade,
  email           text,
  display_name    text,
  coin_balance    numeric not null default 2000,
  created_at      timestamptz not null default now(),
  is_pro          boolean not null default false,
  pro_expires_at  timestamptz,
  is_ultimate     boolean not null default false,
  -- Set by hand in the SQL Editor for accounts that run the competition
  -- rather than play in it (see get_leaderboard).
  hidden_from_leaderboard boolean not null default false
);
-- Display names are unique, ignoring capitals.
create unique index profiles_display_name_unique on public.profiles (lower(display_name));

create table public.holdings (
  id       uuid primary key default gen_random_uuid(),
  user_id  uuid not null references auth.users(id) on delete cascade,
  team_id  uuid not null references public.teams(id) on delete cascade,
  shares   numeric not null default 0,
  unique (user_id, team_id)
);

create table public.trades (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  team_id     uuid not null references public.teams(id) on delete cascade,
  side        text not null check (side in ('buy', 'sell')),
  qty         numeric not null,
  price       numeric not null,
  created_at  timestamptz not null default now()
);
create index trades_user_created on public.trades (user_id, created_at);

create table public.site_settings (
  key         text primary key,
  value       jsonb not null,
  updated_at  timestamptz not null default now()
);

create table public.match_events (
  id               uuid primary key default gen_random_uuid(),
  source_match_id  text not null unique,
  competition      text,
  home_team_name   text,
  away_team_name   text,
  home_score       integer,
  away_score       integer,
  match_date       timestamptz,
  home_team_id     uuid references public.teams(id),
  away_team_id     uuid references public.teams(id),
  home_delta_pct   numeric,
  away_delta_pct   numeric,
  ai_reason        text,
  ai_provider      text,
  status           text not null default 'pending'
                   check (status in ('pending', 'approved', 'rejected', 'skipped')),
  reviewed_by      text,
  reviewed_at      timestamptz,
  created_at       timestamptz not null default now(),
  skip_reason      text,
  -- Champions League stage result per side, the AI's own move and the
  -- stage multiplier. For a stage event home_delta_pct / away_delta_pct
  -- hold the move to apply (boosted, or -100 for out).
  home_stage       text check (home_stage in ('playoff', 'last16', 'quarters', 'semis', 'final', 'winners', 'out')),
  away_stage       text check (away_stage in ('playoff', 'last16', 'quarters', 'semis', 'final', 'winners', 'out')),
  home_ai_pct      numeric,
  away_ai_pct      numeric,
  home_multiplier  numeric,
  away_multiplier  numeric,
  -- Admin rejected the stage result; the match was applied as a normal one.
  stage_rejected   boolean not null default false,
  -- Why the price job could not work out the stage result (the match was
  -- held for the admin as a normal match).
  stage_note       text
);

create table public.price_history (
  id              uuid primary key default gen_random_uuid(),
  team_id         uuid not null references public.teams(id) on delete cascade,
  price           numeric not null,
  delta_pct       numeric,
  source          text not null default 'match' check (source in ('match', 'admin', 'seed')),
  match_event_id  uuid references public.match_events(id) on delete set null,
  label           text,
  result          char(1) check (result in ('W', 'D', 'L')),
  changed_at      timestamptz not null default now()
);

create table public.watchlist (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references auth.users(id) on delete cascade,
  team_id      uuid not null references public.teams(id) on delete cascade,
  alert_below  numeric,
  alert_above  numeric,
  created_at   timestamptz not null default now(),
  unique (user_id, team_id)
);

create table public.notifications (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  team_id     uuid references public.teams(id) on delete cascade,
  -- For cashout and refund, threshold is the shares paid out and price
  -- the price per share. For bet_target and bet_stop, threshold is the
  -- level hit and price the payout.
  kind        text not null constraint notifications_kind_check
              check (kind in ('below', 'above', 'cashout', 'refund', 'bet_target', 'bet_stop')),
  threshold   numeric not null,
  price       numeric not null,
  team_name   text not null,
  read        boolean not null default false,
  created_at  timestamptz not null default now()
);

-- Upcoming and recent matches, written by the price updater. Used to
-- lock trading on a club between kickoff and its result being priced.
create table public.fixtures (
  source_match_id  text primary key,
  competition      text,
  home_team_id     uuid references public.teams(id) on delete set null,
  away_team_id     uuid references public.teams(id) on delete set null,
  home_team_name   text,
  away_team_name   text,
  kickoff          timestamptz not null,
  feed_status      text,
  updated_at       timestamptz not null default now(),
  stage            text,      -- Champions League stage of the match, if known
  leg              smallint
);
create index fixtures_home_kickoff on public.fixtures (home_team_id, kickoff);
create index fixtures_away_kickoff on public.fixtures (away_team_id, kickoff);

-- Bets on league clubs: Under ('down') or Over ('up'), with an optional
-- target and stop (both or neither, never changed). See place_bet.
create table public.bets (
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
create index bets_user_opened on public.bets (user_id, opened_at);
create index bets_team_open on public.bets (team_id) where closed_at is null;

-- =====================================================================
-- Access rules (row level security)
-- Players never write profiles, holdings or trades directly: every
-- change goes through the trade() function below.
-- =====================================================================

alter table public.teams          enable row level security;
alter table public.profiles       enable row level security;
alter table public.holdings       enable row level security;
alter table public.trades         enable row level security;
alter table public.site_settings  enable row level security;
alter table public.match_events   enable row level security;
alter table public.price_history  enable row level security;
alter table public.watchlist      enable row level security;
alter table public.notifications  enable row level security;
alter table public.fixtures       enable row level security;  -- no policies: service role only
alter table public.bets           enable row level security;

create policy "teams are publicly readable" on public.teams
  for select using (true);
create policy "only admin can edit teams" on public.teams
  for update using ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');
create policy "only admin can insert teams" on public.teams
  for insert with check ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');
create policy "only admin can delete teams" on public.teams
  for delete using ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');

create policy "settings are publicly readable" on public.site_settings
  for select using (true);
create policy "only admin can insert settings" on public.site_settings
  for insert with check ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');
create policy "only admin can update settings" on public.site_settings
  for update using ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');

create policy "users see own profile" on public.profiles
  for select using (auth.uid() = id);
create policy "users see own holdings" on public.holdings
  for select using (auth.uid() = user_id);
create policy "users see own trades" on public.trades
  for select using (auth.uid() = user_id);

-- The price updater writes match events with the service role key,
-- which bypasses these rules.
create policy "admin can view match events" on public.match_events
  for select using ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');

create policy "price history is publicly readable" on public.price_history
  for select using (true);
create policy "only admin can insert price history" on public.price_history
  for insert with check ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');

create policy "users read own watchlist" on public.watchlist
  for select using (auth.uid() = user_id);
create policy "users add to own watchlist" on public.watchlist
  for insert with check (auth.uid() = user_id);
create policy "users update own watchlist" on public.watchlist
  for update using (auth.uid() = user_id);
create policy "users remove from own watchlist" on public.watchlist
  for delete using (auth.uid() = user_id);

create policy "users read own notifications" on public.notifications
  for select using (auth.uid() = user_id);
create policy "users update own notifications" on public.notifications
  for update using (auth.uid() = user_id);
create policy "users delete own notifications" on public.notifications
  for delete using (auth.uid() = user_id);

-- Bets change only through place_bet, cash_out_bet and settle_bets.
create policy "users see own bets" on public.bets
  for select using (auth.uid() = user_id);
revoke all on public.bets from anon, authenticated;
grant select on public.bets to authenticated;
revoke all on sequence public.bets_id_seq from anon, authenticated;

-- =====================================================================
-- Functions
-- =====================================================================

-- Why a club is locked, or null if it isn't. A club is locked from
--    kickoff until its match event is approved or rejected (by admin or
--    auto-apply). Postponed, cancelled or suspended matches don't lock,
--    and no lock lasts more than 72 hours, so a broken updater can't
--    freeze a club forever.
create or replace function public.team_lock_reason(p_team_id uuid)
 returns text
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select 'Trading on this team is paused until its match result ('
         || coalesce(f.home_team_name, '?') || ' v ' || coalesce(f.away_team_name, '?')
         || ') has been priced.'
  from fixtures f
  where p_team_id in (f.home_team_id, f.away_team_id)
    and f.kickoff <= now()
    and f.kickoff > now() - interval '72 hours'
    and coalesce(f.feed_status, '') not in ('POSTPONED', 'CANCELLED', 'SUSPENDED')
    and not exists (
      select 1 from match_events e
      where e.source_match_id = f.source_match_id
        and e.status in ('approved', 'rejected')
    )
  order by f.kickoff
  limit 1;
$function$;
revoke execute on function public.team_lock_reason(uuid) from public, anon, authenticated;

-- Every locked club, for the site to show "Paused" buttons.
create or replace function public.get_locked_teams()
 returns table(team_id uuid)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select distinct t.id
  from fixtures f
  cross join lateral (values (f.home_team_id), (f.away_team_id)) as t(id)
  where t.id is not null
    and f.kickoff <= now()
    and f.kickoff > now() - interval '72 hours'
    and coalesce(f.feed_status, '') not in ('POSTPONED', 'CANCELLED', 'SUSPENDED')
    and not exists (
      select 1 from match_events e
      where e.source_match_id = f.source_match_id
        and e.status in ('approved', 'rejected')
    );
$function$;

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

-- get_leaderboard is in the Plans section at the end (it needs user_tier).

create or replace function public.set_display_name(p_name text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_name text := btrim(p_name);
begin
  if v_name is null or v_name !~ '^[A-Za-z0-9 ._-]{2,24}$' then
    raise exception 'Display name must be 2-24 letters, numbers, spaces, dots, dashes or underscores';
  end if;
  if lower(v_name) like 'trader-%' then
    raise exception 'Names starting with "Trader-" are kept for new accounts. Pick something else.';
  end if;
  begin
    update profiles set display_name = v_name where id = auth.uid();
  exception when unique_violation then
    raise exception 'That name is already taken. Try another.';
  end;
end;
$function$;

create or replace function public.clear_read_notifications()
 returns void
 language sql
 security definer
 set search_path = public
as $function$
  delete from notifications where user_id = auth.uid() and read = true;
$function$;

-- Admin approves or rejects a pending match price change. Rejecting a
-- stage event still applies it, as a normal match (see
-- apply_match_event_core); rejecting a normal or play-off-only event
-- applies nothing.
create or replace function public.approve_match_event(p_event_id uuid, p_approve boolean)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  ev record;
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;

  select * into ev from match_events where id = p_event_id and status = 'pending' for update;
  if ev is null then
    raise exception 'Event not found or already reviewed';
  end if;

  if p_approve then
    perform apply_match_event_core(p_event_id, true, auth.jwt() ->> 'email');
  elsif coalesce(ev.home_stage, 'playoff') <> 'playoff' or coalesce(ev.away_stage, 'playoff') <> 'playoff' then
    -- A real stage (not just a play-off place): apply the AI's own moves.
    perform apply_match_event_core(p_event_id, false, auth.jwt() ->> 'email');
    update match_events set stage_rejected = true where id = p_event_id;
  else
    update match_events set
      status = 'rejected',
      reviewed_by = auth.jwt() ->> 'email',
      reviewed_at = now()
    where id = p_event_id;
  end if;
end;
$function$;

-- Price updater applies a small move without review. Stage results other
-- than a play-off place wait for the admin. Service role only.
create or replace function public.auto_apply_match_event(p_event_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  ev record;
begin
  select * into ev from match_events where id = p_event_id;
  if coalesce(ev.home_stage, 'playoff') <> 'playoff' or coalesce(ev.away_stage, 'playoff') <> 'playoff' then
    raise exception 'Stage results need approval';
  end if;

  -- Marked approved so it shows in your history, but stamped so you can
  -- always tell at a glance which changes you made and which the
  -- pipeline made on its own.
  perform apply_match_event_core(p_event_id, true, 'auto (' || coalesce(ev.ai_provider, 'ai') || ')');
end;
$function$;

revoke execute on function public.auto_apply_match_event(uuid) from public, anon, authenticated;
grant execute on function public.auto_apply_match_event(uuid) to service_role;

-- Turns every holder's shares in a club into coins at its current price,
-- tells them (a notification of p_kind: cashout or refund), and removes
-- the holdings. Returns how many players were paid. Internal.
create or replace function public.ucl_cash_out(p_team_id uuid, p_kind text)
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_team record;
  v_count integer;
begin
  select id, name, price into v_team from teams where id = p_team_id for update;
  if v_team.id is null then
    raise exception 'Team not found';
  end if;

  with paid as (
    select user_id, shares from holdings
    where team_id = p_team_id and shares > 0
    for update
  ), coins as (
    update profiles p set coin_balance = p.coin_balance + round(paid.shares * v_team.price, 2)
    from paid where p.id = paid.user_id
    returning p.id
  )
  insert into notifications (user_id, team_id, kind, threshold, price, team_name)
  select paid.user_id, p_team_id, p_kind, paid.shares, v_team.price, v_team.name from paid;
  get diagnostics v_count = row_count;

  delete from holdings where team_id = p_team_id;
  return v_count;
end;
$function$;

revoke execute on function public.ucl_cash_out(uuid, text) from public, anon, authenticated, service_role;

-- Applies a pending match event: each side's price move, its history row
-- and, with p_use_stage, its Champions League stage (out: price to 0 and
-- closed; winners: holders cashed out and every Champions League club
-- closed). Without p_use_stage a stage event is applied as a normal match
-- with the AI's own move. Internal: approve_match_event,
-- auto_apply_match_event and apply_overdue_stage_events call it.
create or replace function public.apply_match_event_core(p_event_id uuid, p_use_stage boolean, p_reviewer text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  ev record;
  v_side int;
  v_team uuid;
  v_stage text;
  v_pct numeric;
  v_label text;
  v_result char(1);
  v_new_price numeric;
  v_closed uuid[];
begin
  select * into ev from match_events where id = p_event_id and status = 'pending' for update;
  if ev is null then
    raise exception 'Event not found or already reviewed';
  end if;

  -- Clubs already closed (knocked out, crowned or refunded before this
  -- event was approved) are left alone: no price, stage or history row.
  -- Read before either side is applied, so the winners step closing every
  -- club does not stop the final's loser going out.
  perform 1 from teams where id in (ev.home_team_id, ev.away_team_id) order by id for update;
  select coalesce(array_agg(id), '{}') into v_closed from teams
  where id in (ev.home_team_id, ev.away_team_id) and closed;

  for v_side in 1..2 loop
    if v_side = 1 then
      v_team := ev.home_team_id;
      v_stage := ev.home_stage;
      v_pct := case when p_use_stage then ev.home_delta_pct else coalesce(ev.home_ai_pct, ev.home_delta_pct) end;
      v_label := 'v ' || ev.away_team_name || ' ' || ev.home_score || '-' || ev.away_score;
      v_result := case when ev.home_score > ev.away_score then 'W'
                       when ev.home_score = ev.away_score then 'D'
                       else 'L' end;
    else
      v_team := ev.away_team_id;
      v_stage := ev.away_stage;
      v_pct := case when p_use_stage then ev.away_delta_pct else coalesce(ev.away_ai_pct, ev.away_delta_pct) end;
      v_label := '@ ' || ev.home_team_name || ' ' || ev.away_score || '-' || ev.home_score;
      v_result := case when ev.away_score > ev.home_score then 'W'
                       when ev.away_score = ev.home_score then 'D'
                       else 'L' end;
    end if;
    continue when v_team is null or v_team = any(v_closed);

    if p_use_stage and v_stage = 'out' then
      v_pct := -100;
      v_new_price := 0;
    else
      select greatest(0.01, round((price * (1 + v_pct/100))::numeric, 2)) into v_new_price
      from teams where id = v_team for update;
    end if;

    -- History first, then the update with pm.history_written on, so
    -- log_manual_price_change doesn't add a "Manual adjustment" row for
    -- the same move (the row is dated at kickoff, too old for its
    -- 5-second check).
    insert into price_history (team_id, price, delta_pct, source, match_event_id, label, result, changed_at)
    values (v_team, v_new_price, v_pct, 'match', ev.id, v_label, v_result, coalesce(ev.match_date, now()));

    perform set_config('pm.history_written', 'on', true);
    update teams set
      price = v_new_price,
      chg = v_pct,
      updated_at = now(),
      ucl_stage = case when p_use_stage and v_stage is not null then v_stage else ucl_stage end,
      closed = case when p_use_stage and v_stage = 'out' then true else closed end
    where id = v_team;
    perform set_config('pm.history_written', 'off', true);

    if p_use_stage and v_stage = 'winners' then
      perform ucl_cash_out(v_team, 'cashout');
      update teams set closed = true where league = 'championsleague' and not closed;
    end if;
  end loop;

  update match_events set
    status = 'approved',
    reviewed_by = p_reviewer,
    reviewed_at = now()
  where id = p_event_id;
end;
$function$;

revoke execute on function public.apply_match_event_core(uuid, boolean, text) from public, anon, authenticated, service_role;

-- Stage results nobody approved or rejected within 12 hours apply as
-- proposed. Returns how many were applied. Service role only (the price
-- updater calls it on every run).
create or replace function public.apply_overdue_stage_events()
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    select id from match_events
    where status = 'pending'
      and created_at <= now() - interval '12 hours'
      and (coalesce(home_stage, 'playoff') <> 'playoff' or coalesce(away_stage, 'playoff') <> 'playoff')
    order by created_at
    for update skip locked
  loop
    -- Each event in its own block, so one bad event is skipped (and
    -- logged) instead of blocking every later one.
    begin
      perform apply_match_event_core(v_id, true, 'auto (12h)');
      v_count := v_count + 1;
    exception when others then
      raise log 'apply_overdue_stage_events: event % skipped: %', v_id, sqlerrm;
    end;
  end loop;
  return v_count;
end;
$function$;

revoke execute on function public.apply_overdue_stage_events() from public, anon, authenticated;
grant execute on function public.apply_overdue_stage_events() to service_role;

-- ---------- Admin actions on Champions League clubs ----------

-- Knocks a club out: price to 0, closed, stage out. Holders keep their
-- shares (worth nothing) until the club is reopened.
create or replace function public.admin_ucl_knock_out(p_team_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  perform 1 from teams
    where id = p_team_id and league = 'championsleague' and not closed for update;
  if not found then
    raise exception 'Not an open Champions League club';
  end if;

  insert into price_history (team_id, price, delta_pct, source, label)
  values (p_team_id, 0, -100, 'admin', 'Knocked out of the Champions League');

  perform set_config('pm.history_written', 'on', true);
  update teams set price = 0, chg = -100, closed = true, ucl_stage = 'out', updated_at = now()
  where id = p_team_id;
  perform set_config('pm.history_written', 'off', true);
end;
$function$;

-- Crowns a club the winner: every holder is paid at the current price,
-- the club is marked winners, and every Champions League club closes.
-- Returns how many players were paid.
create or replace function public.admin_ucl_crown(p_team_id uuid)
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_paid integer;
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  perform 1 from teams
    where id = p_team_id and league = 'championsleague' and not closed for update;
  if not found then
    raise exception 'Not an open Champions League club';
  end if;

  v_paid := ucl_cash_out(p_team_id, 'cashout');
  update teams set ucl_stage = 'winners', updated_at = now() where id = p_team_id;
  update teams set closed = true where league = 'championsleague' and not closed;
  return v_paid;
end;
$function$;

-- Closes a club and pays every holder back at the current price (for a
-- club that will not play on, e.g. one that never entered). Returns how
-- many players were refunded.
create or replace function public.admin_ucl_close_refund(p_team_id uuid)
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_paid integer;
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  perform 1 from teams
    where id = p_team_id and league = 'championsleague' and not closed for update;
  if not found then
    raise exception 'Not an open Champions League club';
  end if;

  v_paid := ucl_cash_out(p_team_id, 'refund');
  update teams set closed = true, ucl_stage = 'refunded', updated_at = now() where id = p_team_id;
  return v_paid;
end;
$function$;

-- Reopens a closed club for the new competition at a fresh price. Any
-- shares still held (e.g. in a knocked-out club) are removed.
create or replace function public.admin_ucl_reopen(p_team_id uuid, p_price numeric)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  perform 1 from teams
    where id = p_team_id and league = 'championsleague' and closed for update;
  if not found then
    raise exception 'Not a closed Champions League club';
  end if;
  if p_price is null or p_price <= 0 or p_price > 100000 then
    raise exception 'Price must be between 0.01 and 100000';
  end if;

  delete from holdings where team_id = p_team_id;

  insert into price_history (team_id, price, delta_pct, source, label)
  values (p_team_id, p_price, 0, 'admin', 'Reopened for the new Champions League');

  perform set_config('pm.history_written', 'on', true);
  update teams set closed = false, ucl_stage = 'league', price = p_price, chg = 0, updated_at = now()
  where id = p_team_id;
  perform set_config('pm.history_written', 'off', true);
end;
$function$;

-- Open Champions League clubs with no fixture and no Champions League
-- match this season (the competition year starts on 1 July), so the
-- admin can see who did not enter.
create or replace function public.admin_ucl_non_entrants()
 returns table(team_id uuid, name text)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_from timestamptz;
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  v_from := make_date(
    extract(year from now())::int - case when extract(month from now()) >= 7 then 0 else 1 end,
    7, 1)::timestamptz;

  return query
  select t.id, t.name from teams t
  where t.league = 'championsleague' and not t.closed
    and not exists (select 1 from fixtures f where t.id in (f.home_team_id, f.away_team_id))
    and not exists (
      select 1 from match_events m
      where m.competition = 'CL' and m.match_date >= v_from
        and t.id in (m.home_team_id, m.away_team_id))
  order by t.name;
end;
$function$;

revoke execute on function public.admin_ucl_knock_out(uuid) from public, anon, authenticated;
revoke execute on function public.admin_ucl_crown(uuid) from public, anon, authenticated;
revoke execute on function public.admin_ucl_close_refund(uuid) from public, anon, authenticated;
revoke execute on function public.admin_ucl_reopen(uuid, numeric) from public, anon, authenticated;
revoke execute on function public.admin_ucl_non_entrants() from public, anon, authenticated;
grant execute on function public.admin_ucl_knock_out(uuid) to authenticated;
grant execute on function public.admin_ucl_crown(uuid) to authenticated;
grant execute on function public.admin_ucl_close_refund(uuid) to authenticated;
grant execute on function public.admin_ucl_reopen(uuid, numeric) to authenticated;
grant execute on function public.admin_ucl_non_entrants() to authenticated;


-- =====================================================================
-- Trigger functions and triggers
-- =====================================================================

-- Create a profile with 2,000 coins for every new sign-up, and save the
-- weekly emails answer from the sign-up form (weekly_emails in the user
-- metadata) when there is one.
create or replace function public.handle_new_user()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  insert into public.profiles (id, email, display_name, coin_balance)
  values (new.id, new.email, 'Trader-' || substr(new.id::text, 1, 6), 2000);
  if coalesce(new.raw_user_meta_data ? 'weekly_emails', false) then
    insert into public.email_prefs (user_id, recap, preview, answered_at)
    values (new.id,
            coalesce(new.raw_user_meta_data ->> 'weekly_emails' = 'true', false),
            coalesce(new.raw_user_meta_data ->> 'weekly_emails' = 'true', false),
            now());
  end if;
  return new;
end;
$function$;

-- The trigger lives on auth.users, so the export didn't list it. This
-- is the standard Supabase setup; the name on the live project may differ.
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Watchlist size: 2 Free, 5 Pro, 15 Ultimate. Players already over keep
-- their clubs but can't add more.
create or replace function public.watchlist_slot_limit()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_count int;
  v_limit int;
begin
  v_limit := case user_tier(new.user_id) when 'ultimate' then 15 when 'pro' then 5 else 2 end;
  select count(*) into v_count from watchlist where user_id = new.user_id;
  if v_count >= v_limit then
    raise exception 'Watchlist full: your plan allows % clubs.', v_limit;
  end if;
  return new;
end;
$function$;

create trigger watchlist_limit_check
  before insert on public.watchlist
  for each row execute function public.watchlist_slot_limit();

-- Record admin price edits in price_history.
create or replace function public.log_manual_price_change()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if new.price is distinct from old.price then
    -- Skip if the caller has already logged this change: it sets
    -- pm.history_written for the update (see apply_match_event_core), or
    -- logged it a moment ago, so an approved match does not produce two
    -- history rows.
    if coalesce(current_setting('pm.history_written', true), '') <> 'on'
       and not exists (
      select 1 from price_history
      where team_id = new.id and changed_at > now() - interval '5 seconds'
    ) then
      insert into price_history (team_id, price, delta_pct, source, label)
      values (new.id, new.price, new.chg, 'admin', 'Manual adjustment');
    end if;
  end if;
  return new;
end;
$function$;

create trigger log_price_change
  after update on public.teams
  for each row execute function public.log_manual_price_change();

-- Price alerts for Pro and Ultimate players when a team crosses a level.
create or replace function public.fire_price_alerts()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if new.price is not distinct from old.price then
    return new;
  end if;

  -- Downward crossings
  insert into notifications (user_id, team_id, kind, threshold, price, team_name)
  select w.user_id, new.id, 'below', w.alert_below, new.price, new.name
  from watchlist w
  where w.team_id = new.id
    and w.alert_below is not null
    and old.price >= w.alert_below
    and new.price <  w.alert_below
    and user_tier(w.user_id) <> 'free';

  -- Upward crossings
  insert into notifications (user_id, team_id, kind, threshold, price, team_name)
  select w.user_id, new.id, 'above', w.alert_above, new.price, new.name
  from watchlist w
  where w.team_id = new.id
    and w.alert_above is not null
    and old.price <= w.alert_above
    and new.price >  w.alert_above
    and user_tier(w.user_id) <> 'free';

  return new;
end;
$function$;

create trigger price_alert_trigger
  after update on public.teams
  for each row execute function public.fire_price_alerts();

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

create trigger settle_bets
  after update of price on public.teams
  for each row when (new.price is distinct from old.price)
  execute function public.settle_bets();

-- =====================================================================
-- Daily Kickabout games (Scouted, Journeyman, Link-Up, Ball Knowledge)
-- Player data comes from Wikidata through import-players.js.
-- =====================================================================

-- ---------- Tables ----------

-- Each club's Wikidata entry, filled in by the importer. Set it by hand
-- to correct a wrong match; the importer never overwrites one.
alter table public.teams add column if not exists wikidata_id text;

create table if not exists public.players (
  id              text primary key,             -- Wikidata ID, e.g. Q28967995
  name            text not null,
  birth_date      date,
  nationality     text,
  position        text,                         -- as Wikidata has it, e.g. "centre-back"
  position_group  text,                         -- Goalkeeper, Defender, Midfielder or Forward
  height_cm       integer,
  team_id         uuid references public.teams(id) on delete set null,
  club_name       text,
  league          text,
  league_label    text,
  fame            integer not null default 0,   -- Wikipedia languages with a page on them
  active          boolean not null default true,
  updated_at      timestamptz not null default now()
);
create index if not exists players_active_fame on public.players (active, fame desc);
alter table public.players enable row level security;
drop policy if exists "players are publicly readable" on public.players;
create policy "players are publicly readable" on public.players for select using (true);

-- Club-by-club careers. Hidden from players (no policies): reading them
-- would give Journeyman away. Rows reach the page through kickabout_state.
create table if not exists public.player_careers (
  player_id   text not null references public.players(id) on delete cascade,
  seq         integer not null,
  club        text not null,
  start_year  integer,
  end_year    integer,
  apps        integer,
  goals       integer,
  loan        boolean not null default false,
  primary key (player_id, seq)
);
alter table public.player_careers enable row level security;

-- Each day's answer per game. Hidden from players (no policies).
create table if not exists public.daily_puzzles (
  day         date not null,
  game        text not null,
  player_id   text references public.players(id),
  created_at  timestamptz not null default now(),
  primary key (day, game)
);
alter table public.daily_puzzles enable row level security;

-- One row per player, game and day: their guesses so far and the result.
create table if not exists public.game_plays (
  user_id     uuid not null references auth.users(id) on delete cascade,
  day         date not null,
  game        text not null,
  guesses     text[] not null default '{}',
  finished    boolean not null default false,
  won         boolean not null default false,
  coins       integer not null default 0,
  updated_at  timestamptz not null default now(),
  primary key (user_id, day, game)
);
alter table public.game_plays enable row level security;
drop policy if exists "users read own plays" on public.game_plays;
create policy "users read own plays" on public.game_plays for select using (auth.uid() = user_id);

-- ---------- Functions ----------

-- Today's date for the games: midnight UK time, so a whole friend group
-- gets a new puzzle at the same moment.
create or replace function public.kickabout_day()
 returns date
 language sql
 stable
 set search_path = public
as $function$
  select (now() at time zone 'Europe/London')::date;
$function$;

-- ---------- Tables ----------

alter table public.players add column if not exists continent text;
-- Whether we have the player's career, so Link-Up can check their teammates.
alter table public.players add column if not exists has_career boolean not null default false;
-- Whether that career's latest spell is at the player's current club, so
-- Journeyman never shows a trail that stops short.
alter table public.players add column if not exists career_current boolean not null default false;
-- The Wikidata club of each career spell, so teammates are matched on the
-- club itself rather than its name.
alter table public.player_careers add column if not exists club_id text;
create index if not exists player_careers_club on public.player_careers (club_id);
-- Link-Up's second player, and anything else a game needs for the day
-- (Link-Up's best score, Ball Knowledge's questions and answers).
alter table public.daily_puzzles add column if not exists player2_id text references public.players(id);
alter table public.daily_puzzles add column if not exists data jsonb;
-- The club the player is at now: its Wikidata ID, or "fd:<id>" for a club
-- that isn't listed on the site. Players with the same key are teammates.
alter table public.players add column if not exists club_key text;
create index if not exists players_club_key on public.players (club_key) where active;
-- Senior national-team spells, for international teammates. Hidden from
-- players (no policies), like careers.
create table if not exists public.player_intl (
  player_id   text not null references public.players(id) on delete cascade,
  team_id     text not null,      -- the national team, matched on this (its country name)
  team        text not null,      -- the country, e.g. "England"
  start_year  integer not null,
  end_year    integer             -- null: still being picked
);
create index if not exists player_intl_player on public.player_intl (player_id);
create index if not exists player_intl_team on public.player_intl (team_id);
alter table public.player_intl enable row level security;

-- ---------- Teammates ----------

-- Every teammate of the given players, with how they were teammates:
-- kind 1, at the same club at the same time (from careers); kind 2, in the
-- same squad right now; kind 3, capped by the same country at the same time.
-- Spell years are whole years, so a player who left in January and one who
-- joined that August both count.
create or replace function public.teammate_edges(p_ids text[])
 returns table(src text, dst text, via text, kind integer)
 language sql
 stable
 set search_path = public
as $function$
  select a.player_id, b.player_id, a.club, 1
  from player_careers a
  join player_careers b on b.club_id = a.club_id and b.player_id <> a.player_id
  where a.player_id = any(p_ids) and a.club_id is not null
    and a.start_year <= coalesce(b.end_year, extract(year from now())::int)
    and b.start_year <= coalesce(a.end_year, extract(year from now())::int)
  union all
  select a.id, b.id, a.club_name, 2
  from players a
  join players b on b.club_key = a.club_key and b.id <> a.id and b.active
  where a.id = any(p_ids) and a.active and a.club_key is not null
  union all
  select a.player_id, b.player_id, a.team || ' (international)', 3
  from player_intl a
  join player_intl b on b.team_id = a.team_id and b.player_id <> a.player_id
  where a.player_id = any(p_ids)
    and a.start_year <= coalesce(b.end_year, extract(year from now())::int)
    and b.start_year <= coalesce(a.end_year, extract(year from now())::int);
$function$;
revoke execute on function public.teammate_edges(text[]) from public, anon, authenticated;

-- How two players were teammates ("Arsenal", "England (international)"),
-- or null if they never were. A club is named before a country.
create or replace function public.teammate_club(p1 text, p2 text)
 returns text
 language sql
 stable
 set search_path = public
as $function$
  select via from teammate_edges(array[p1]) where dst = p2 order by kind limit 1;
$function$;
revoke execute on function public.teammate_club(text, text) from public, anon, authenticated;

-- Everyone who was ever a teammate of any of the given players.
create or replace function public.teammates_of(p_ids text[])
 returns table(id text)
 language sql
 stable
 set search_path = public
as $function$
  select distinct dst from teammate_edges(p_ids);
$function$;
revoke execute on function public.teammates_of(text[]) from public, anon, authenticated;

-- ---------- Shortest link ----------
--
-- A search outwards from both players at once, through active players
-- only (the ones you can pick). Side 'a' grows from the start player, side
-- 'b' from the target; where they meet is the shortest link.

-- Adds the next ring of teammates on one side.
create or replace function public.link_expand(p_side text, p_depth integer)
 returns integer
 language plpgsql
 set search_path = public
as $function$
declare
  n integer;
begin
  insert into pm_link (side, id, parent, via, depth)
  select distinct on (e.dst) p_side, e.dst, e.src, e.via, p_depth
  from teammate_edges(array(select id from pm_link where side = p_side and depth = p_depth - 1)) e
  join players p on p.id = e.dst and p.active
  order by e.dst, e.kind
  on conflict (side, id) do nothing;
  get diagnostics n = row_count;
  return n;
end;
$function$;
revoke execute on function public.link_expand(text, integer) from public, anon, authenticated;

-- The path where the two sides meet, as [{id, name, via}] from the first
-- player after the start up to the target, or null if they haven't met.
create or replace function public.link_path()
 returns jsonb
 language plpgsql
 set search_path = public
as $function$
declare
  v_meet text;
  v_cur text;
  v_out jsonb := '[]'::jsonb;
  r record;
begin
  select x.id into v_meet from pm_link x join pm_link y on y.id = x.id and y.side = 'b'
  where x.side = 'a' order by x.depth + y.depth, x.depth limit 1;
  if v_meet is null then return null; end if;
  -- Start side: from the meeting player back to the start, added in front.
  v_cur := v_meet;
  loop
    select * into r from pm_link where side = 'a' and id = v_cur;
    exit when r.parent is null;
    v_out := jsonb_build_array(jsonb_build_object('id', r.id, 'name', (select name from players where id = r.id), 'via', r.via)) || v_out;
    v_cur := r.parent;
  end loop;
  -- Target side: from the meeting player on to the target.
  v_cur := v_meet;
  loop
    select * into r from pm_link where side = 'b' and id = v_cur;
    exit when r.parent is null;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', r.parent, 'name', (select name from players where id = r.parent), 'via', r.via));
    v_cur := r.parent;
  end loop;
  return v_out;
end;
$function$;
revoke execute on function public.link_path() from public, anon, authenticated;

-- Starts a fresh search from one or both players.
create or replace function public.link_reset(p_a text, p_b text)
 returns void
 language plpgsql
 set search_path = public
as $function$
begin
  if to_regclass('pg_temp.pm_link') is null then
    create temp table pm_link (side text, id text, parent text, via text, depth integer, primary key (side, id)) on commit drop;
  else
    truncate pm_link;
  end if;
  if p_a is not null then insert into pm_link values ('a', p_a, null, null, 0); end if;
  if p_b is not null then insert into pm_link values ('b', p_b, null, null, 0); end if;
end;
$function$;
revoke execute on function public.link_reset(text, text) from public, anon, authenticated;

-- The shortest link between two players with at most 3 players in
-- between, as link_path() gives it, or null if there's none that short.
create or replace function public.shortest_link(p_a text, p_b text)
 returns jsonb
 language plpgsql
 set search_path = public
as $function$
declare
  v_path jsonb;
begin
  perform link_reset(p_a, p_b);
  v_path := link_path();
  if v_path is not null then return v_path; end if;
  perform link_expand('a', 1);  v_path := link_path(); if v_path is not null then return v_path; end if;
  perform link_expand('b', 1);  v_path := link_path(); if v_path is not null then return v_path; end if;
  perform link_expand('a', 2);  v_path := link_path(); if v_path is not null then return v_path; end if;
  perform link_expand('b', 2);  return link_path();
end;
$function$;
revoke execute on function public.shortest_link(text, text) from public, anon, authenticated;

-- ---------- Ball Knowledge questions ----------

-- One question of the given kind, as {q, options[4], answer}, or null if
-- the data can't make one today. Options are shuffled; "answer" is the
-- index of the right one.
create or replace function public.make_question(p_kind text)
 returns jsonb
 language plpgsql
 volatile
 set search_path = public
as $function$
declare
  v_q text;
  v_right text;
  v_wrong text[];
  v_opts text[];
  r record;
begin
  if p_kind = 'previous_club' then
    -- "Before joining X in 2019, which club did P play for?"
    select p.name, c2.club as joined, c2.start_year, c1.club as prev, p.id into r
    from players p
    join player_careers c2 on c2.player_id = p.id and not c2.loan
    join lateral (
      select c.club, c.club_id from player_careers c
      where c.player_id = p.id and c.seq < c2.seq and not c.loan
      order by c.seq desc limit 1
    ) c1 on c1.club_id is distinct from c2.club_id
    where p.active and p.fame >= 40
    order by random() limit 1;
    if r is null then return null; end if;
    v_q := 'Before joining ' || r.joined || ' in ' || r.start_year || ', which club did ' || r.name || ' play for?';
    v_right := r.prev;
    select array_agg(club) into v_wrong from (
      select club from (select club from player_careers group by club having count(*) >= 15) common
      where club not in (select c.club from player_careers c where c.player_id = r.id)
      order by random() limit 3) x;

  elsif p_kind = 'nationality' then
    select p.name, p.nationality into r from players p
    where p.active and p.fame >= 40 and p.nationality is not null order by random() limit 1;
    if r is null then return null; end if;
    v_q := 'Which country does ' || r.name || ' play for?';
    v_right := r.nationality;
    select array_agg(nationality) into v_wrong from (
      select nationality from players where nationality is not null and nationality <> r.nationality
      group by nationality having count(*) >= 20 order by random() limit 3) x;

  elsif p_kind = 'played_for' then
    -- One player who has played for the club, three who never have.
    select t.name as club, t.wikidata_id into r from teams t
    where t.wikidata_id is not null
      and (select count(distinct c.player_id) from player_careers c join players p on p.id = c.player_id
           where c.club_id = t.wikidata_id and p.fame >= 40) >= 3
    order by random() limit 1;
    if r is null then return null; end if;
    v_q := 'Which of these players has played for ' || r.club || '?';
    select p.name into v_right from players p
    where p.fame >= 40 and exists (select 1 from player_careers c where c.player_id = p.id and c.club_id = r.wikidata_id)
    order by random() limit 1;
    select array_agg(name) into v_wrong from (
      select p.name from players p
      where p.active and p.fame >= 40 and exists (select 1 from player_careers c where c.player_id = p.id)
        and not exists (select 1 from player_careers c where c.player_id = p.id and c.club_id = r.wikidata_id)
      order by random() limit 3) x;

  elsif p_kind = 'oldest' then
    -- Four well-known players born in different years.
    select array_agg(name order by birth_date) into v_opts from (
      select distinct on (extract(year from birth_date)) name, birth_date
      from (select name, birth_date from players where active and fame >= 40 and birth_date is not null order by random() limit 40) s
      order by extract(year from birth_date), random()
    ) y;
    if coalesce(array_length(v_opts, 1), 0) < 4 then return null; end if;
    select array_agg(n) into v_opts from (select unnest(v_opts) as n order by random() limit 4) z;
    select name into v_right from players where name = any(v_opts) and active and fame >= 40 order by birth_date limit 1;
    v_q := 'Which of these players is the oldest?';
    v_wrong := array_remove(v_opts, v_right);

  elsif p_kind = 'league' then
    select t.name, t.league, t.league_label into r from teams t
    where t.league in ('epl','laliga','seriea','bundesliga','ligue1','championship','portugal','eredivisie','brazil')
    order by random() limit 1;
    if r is null then return null; end if;
    v_q := 'Which league are ' || r.name || ' in on PitchMarket?';
    v_right := r.league_label;
    select array_agg(league_label) into v_wrong from (
      select distinct league_label from teams
      where league in ('epl','laliga','seriea','bundesliga','ligue1','championship','portugal','eredivisie','brazil')
        and league_label <> r.league_label
      order by 1) x;
    select array_agg(l) into v_wrong from (select unnest(v_wrong) as l order by random() limit 3) x;

  elsif p_kind = 'riser' then
    -- "Which of these clubs' prices has risen most in the last 7 days?"
    -- Four clubs whose prices moved, compared with their last price
    -- before the week began.
    with moves as (
      select t.name, (t.price - h.price) / nullif(h.price, 0) as pct
      from teams t
      join lateral (select ph.price from price_history ph
                    where ph.team_id = t.id and ph.changed_at <= now() - interval '7 days'
                    order by ph.changed_at desc limit 1) h on true
      where t.price <> h.price
    ), four as (select name, pct from moves order by random() limit 4)
    select array_agg(name order by pct desc) into v_opts from four;
    if coalesce(array_length(v_opts, 1), 0) < 4 then return null; end if;
    v_q := 'Which of these clubs'' prices has risen most in the last 7 days?';
    v_right := v_opts[1];
    v_wrong := v_opts[2:4];
  else
    raise exception 'Unknown question kind';
  end if;

  if v_right is null or coalesce(array_length(v_wrong, 1), 0) < 3 then return null; end if;
  select array_agg(o order by random()) into v_opts from unnest(v_wrong[1:3] || v_right) o;
  return jsonb_build_object('q', v_q, 'options', to_jsonb(v_opts), 'answer', array_position(v_opts, v_right) - 1);
end;
$function$;
revoke execute on function public.make_question(text) from public, anon, authenticated;

-- ---------- Daily puzzles ----------

-- Today's puzzle for a game, made the first time anyone asks for it.
create or replace function public.daily_puzzle(p_game text)
 returns public.daily_puzzles
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_day date := kickabout_day();
  v_row daily_puzzles;
  v_a text;
  v_b text;
  v_data jsonb;
  v_cand text;
  v_path jsonb;
  v_kinds text[];
  v_qs jsonb := '[]'::jsonb;
  v_question jsonb;
  k text;
begin
  select * into v_row from daily_puzzles where day = v_day and game = p_game;
  if found then return v_row; end if;

  if p_game = 'scouted' then
    -- One of the 300 best-known players with every clue filled in, not
    -- used in the last 120 days.
    select id into v_a from (
      select p.id from players p
      where p.active and p.birth_date is not null and p.nationality is not null
        and p.position_group is not null and p.team_id is not null
        and p.id not in (select d.player_id from daily_puzzles d
                         where d.game = p_game and d.day > v_day - 120 and d.player_id is not null)
      order by p.fame desc limit 300) pool
    order by random() limit 1;

  elsif p_game = 'journeyman' then
    -- A proper trail: 4+ spells at 3+ different clubs, every spell dated,
    -- and up to date with the player's current club.
    select id into v_a from (
      select p.id from players p
      where p.active and p.career_current
        and (select count(*) from player_careers c where c.player_id = p.id) >= 4
        and (select count(distinct c.club) from player_careers c where c.player_id = p.id) >= 3
        and not exists (select 1 from player_careers c where c.player_id = p.id and c.start_year is null)
        and p.id not in (select d.player_id from daily_puzzles d
                         where d.game = p_game and d.day > v_day - 120 and d.player_id is not null)
      order by p.fame desc limit 300) pool
    order by random() limit 1;

  elsif p_game = 'linkup' then
    -- Two well-known players who were never teammates. Prefer a pair with
    -- two players in between at best, else one. The shortest link is kept
    -- to show at the end.
    for attempt in 1..15 loop
      select id into v_a from (
        select p.id from players p
        where p.active and exists (select 1 from player_careers c where c.player_id = p.id and c.club_id is not null)
          and p.id not in (select d.player_id from daily_puzzles d
                           where d.game = p_game and d.day > v_day - 60 and d.player_id is not null)
        order by p.fame desc limit 300) pool
      order by random() limit 1;
      exit when v_a is null;
      -- Everyone within two steps of the start player.
      perform link_reset(v_a, null);
      perform link_expand('a', 1);
      perform link_expand('a', 2);
      -- A well-known player further away whose teammates reach that ring:
      -- three steps, two players in between.
      for v_cand in
        select p.id from players p
        where p.active and p.fame >= 30 and exists (select 1 from player_careers c where c.player_id = p.id)
          and not exists (select 1 from pm_link l where l.side = 'a' and l.id = p.id)
        order by random() limit 40
      loop
        delete from pm_link where side = 'b';
        insert into pm_link values ('b', v_cand, null, null, 0);
        perform link_expand('b', 1);
        v_path := link_path();
        if v_path is not null then v_b := v_cand; exit; end if;
      end loop;
      if v_b is null then
        -- Else someone two steps away: one player in between.
        delete from pm_link where side = 'b';
        select l.id into v_b from pm_link l join players p on p.id = l.id
        where l.side = 'a' and l.depth = 2 and p.fame >= 30
          and exists (select 1 from player_careers c where c.player_id = p.id)
        order by random() limit 1;
        if v_b is not null then
          insert into pm_link values ('b', v_b, null, null, 0);
          v_path := link_path();
        end if;
      end if;
      if v_b is not null and v_path is not null then
        v_data := jsonb_build_object('par', jsonb_array_length(v_path) - 1, 'best', v_path);
        exit;
      end if;
      v_b := null;
    end loop;
    if v_b is null then v_a := null; end if;

  elsif p_game = 'ballknowledge' then
    -- Four questions of different kinds, in random order.
    select array_agg(kind order by random()) into v_kinds
    from unnest(array['previous_club','nationality','played_for','oldest','league','riser']) kind;
    foreach k in array v_kinds loop
      exit when jsonb_array_length(v_qs) = 4;
      v_question := make_question(k);
      if v_question is not null then v_qs := v_qs || jsonb_build_array(v_question); end if;
    end loop;
    if jsonb_array_length(v_qs) = 4 then v_data := jsonb_build_object('questions', v_qs); v_a := 'quiz'; end if;
  else
    raise exception 'Unknown game';
  end if;

  if v_a is null then
    raise exception 'Today''s puzzle isn''t ready yet: the player list is still loading. Try again later.';
  end if;
  insert into daily_puzzles (day, game, player_id, player2_id, data)
  values (v_day, p_game, case when p_game = 'ballknowledge' then null else v_a end, v_b, v_data)
  on conflict do nothing;
  select * into v_row from daily_puzzles where day = v_day and game = p_game;
  return v_row;
end;
$function$;
revoke execute on function public.daily_puzzle(text) from public, anon, authenticated;

-- Kept for anything still calling it: today's answer for a one-player game.
create or replace function public.daily_player(p_game text)
 returns text
 language sql
 security definer
 set search_path = public
as $function$
  select (daily_puzzle(p_game)).player_id;
$function$;
revoke execute on function public.daily_player(text) from public, anon, authenticated;

-- ---------- Scouted clues ----------

-- Clues for one guess. "match" green, "close" yellow (nationality: same
-- continent; age: within 2 years), "miss" grey, "unknown" when Wikidata
-- has no value. "dir" says whether the answer is higher ("up") or lower.
create or replace function public.scouted_feedback(g public.players, a public.players, p_day date)
 returns jsonb
 language plpgsql
 stable
 set search_path = public
as $function$
declare
  g_age integer := extract(year from age(p_day, g.birth_date));
  a_age integer := extract(year from age(p_day, a.birth_date));
  g_club text := coalesce(g.club_key, g.team_id::text);
  a_club text := coalesce(a.club_key, a.team_id::text);
begin
  return jsonb_build_object(
    'id', g.id,
    'name', g.name,
    'league', jsonb_build_object('value', g.league_label,
      'result', case when g.league is null then 'unknown' when g.league = a.league then 'match' else 'miss' end),
    'team', jsonb_build_object('value', g.club_name,
      'result', case when g_club is null then 'unknown' when g_club = a_club then 'match' else 'miss' end),
    'nationality', jsonb_build_object('value', g.nationality,
      'result', case when g.nationality is null then 'unknown'
                     when lower(g.nationality) = lower(a.nationality) then 'match'
                     when g.continent is not null and g.continent = a.continent then 'close'
                     else 'miss' end),
    'age', jsonb_build_object('value', g_age,
      'result', case when g_age is null then 'unknown' when g_age = a_age then 'match' when abs(g_age - a_age) <= 2 then 'close' else 'miss' end,
      'dir', case when g_age is null or g_age = a_age then null when a_age > g_age then 'up' else 'down' end),
    'position', jsonb_build_object('value', g.position_group,
      'result', case when g.position_group is null then 'unknown' when g.position_group = a.position_group then 'match' else 'miss' end)
  );
end;
$function$;
revoke execute on function public.scouted_feedback(public.players, public.players, date) from public, anon, authenticated;

-- ---------- Game state ----------

-- A player's clubs in order, without years: shown for Link-Up's two
-- players, who aren't secret.
create or replace function public.club_trail(p_id text)
 returns jsonb
 language sql
 stable
 set search_path = public
as $function$
  select coalesce(jsonb_agg(club order by first_seq), '[]'::jsonb)
  from (select club, min(seq) as first_seq from player_careers where player_id = p_id and not loan group by club) c;
$function$;
revoke execute on function public.club_trail(text) from public, anon, authenticated;

-- Everything the page needs to draw a game for the signed-in player (or a
-- signed-out visitor, who sees a fresh game). Answers only appear once
-- the player has finished.
create or replace function public.kickabout_state(p_game text)
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_day date := kickabout_day();
  v_puzzle daily_puzzles;
  v_answer players;
  v_target players;
  v_play game_plays;
  v_guesses text[];
  v_finished boolean;
  v_rows integer;
  v_shown integer;
  v_result jsonb;
  v_end text;
  v_club text;
  v_best jsonb;
  v_chain jsonb := '[]'::jsonb;
  v_strikes jsonb := '[]'::jsonb;
  v_qs jsonb;
  v_out jsonb := '[]'::jsonb;
  g text;
  i integer;
begin
  if p_game not in ('scouted', 'journeyman', 'linkup', 'ballknowledge') then raise exception 'Unknown game'; end if;
  v_puzzle := daily_puzzle(p_game);
  select * into v_answer from players where id = v_puzzle.player_id;
  select * into v_play from game_plays where user_id = auth.uid() and day = v_day and game = p_game;
  v_guesses := coalesce(v_play.guesses, '{}');
  v_finished := coalesce(v_play.finished, false);

  v_result := jsonb_build_object(
    'game', p_game, 'day', v_day, 'signed_in', auth.uid() is not null,
    'finished', v_finished, 'won', coalesce(v_play.won, false), 'coins', coalesce(v_play.coins, 0));

  if p_game = 'scouted' then
    return v_result || jsonb_build_object(
      'max_guesses', 10,
      'answer', case when v_finished then jsonb_build_object('id', v_answer.id, 'name', v_answer.name) end,
      'guesses', coalesce((
        select jsonb_agg(scouted_feedback(gp, v_answer, v_day) order by u.n)
        from unnest(v_guesses) with ordinality as u(id, n)
        join players gp on gp.id = u.id
      ), '[]'::jsonb));

  elsif p_game = 'journeyman' then
    -- The first spell shows from the start, each wrong guess shows one
    -- more, and with all showing there's one last guess: N spells, N guesses.
    select count(*) into v_rows from player_careers where player_id = v_answer.id;
    v_shown := case when v_finished then v_rows else least(v_rows, 1 + coalesce(array_length(v_guesses, 1), 0)) end;
    return v_result || jsonb_build_object(
      'max_guesses', v_rows, 'total_rows', v_rows,
      'answer', case when v_finished then jsonb_build_object('id', v_answer.id, 'name', v_answer.name) end,
      'rows', coalesce((
        select jsonb_agg(jsonb_build_object('club', c.club, 'start', c.start_year, 'end', c.end_year,
                                            'apps', c.apps, 'goals', c.goals, 'loan', c.loan) order by c.seq)
        from player_careers c where c.player_id = v_answer.id and c.seq <= v_shown), '[]'::jsonb),
      'guesses', coalesce((
        select jsonb_agg(jsonb_build_object('id', gp.id, 'name', gp.name) order by u.n)
        from unnest(v_guesses) with ordinality as u(id, n) join players gp on gp.id = u.id), '[]'::jsonb));

  elsif p_game = 'linkup' then
    -- Replay the guesses: a teammate of the chain's last player joins the
    -- chain, anyone else is a miss. Guessing the target checks the final link.
    select * into v_target from players where id = v_puzzle.player2_id;
    -- The shortest link, worked out once (puzzles made before this update
    -- don't have it yet) and shown when you finish.
    if v_finished and v_puzzle.data->'best' is null then
      v_best := shortest_link(v_answer.id, v_target.id);
      if v_best is not null then
        update daily_puzzles set data = coalesce(data, '{}'::jsonb)
          || jsonb_build_object('best', v_best, 'par', jsonb_array_length(v_best) - 1)
        where day = v_puzzle.day and game = p_game
        returning * into v_puzzle;
      end if;
    end if;
    v_end := v_answer.id;
    foreach g in array v_guesses loop
      v_club := teammate_club(v_end, g);
      if g = v_target.id then
        if v_club is not null then
          v_chain := v_chain || jsonb_build_array(jsonb_build_object('id', g, 'name', v_target.name, 'via', v_club, 'target', true));
        else
          v_strikes := v_strikes || jsonb_build_array(jsonb_build_object('id', g, 'name', v_target.name, 'reason', 'not_linked'));
        end if;
      elsif v_club is not null then
        v_chain := v_chain || jsonb_build_array(jsonb_build_object('id', g, 'name', (select name from players where id = g), 'via', v_club));
        v_end := g;
      else
        v_strikes := v_strikes || jsonb_build_array(jsonb_build_object('id', g, 'name', (select name from players where id = g),
          'reason', 'not_teammates',
          'after', (select name from players where id = v_end)));
      end if;
    end loop;
    return v_result || jsonb_build_object(
      'max_guesses', 6, 'par', v_puzzle.data->'par',
      'start', jsonb_build_object('id', v_answer.id, 'name', v_answer.name, 'club', v_answer.club_name, 'trail', club_trail(v_answer.id)),
      'target', jsonb_build_object('id', v_target.id, 'name', v_target.name, 'club', v_target.club_name, 'trail', club_trail(v_target.id)),
      'chain', v_chain, 'strikes', v_strikes, 'used', coalesce(array_length(v_guesses, 1), 0),
      'best', case when v_finished then v_puzzle.data->'best' end,
      -- How the chain's last player links to the target, once they do.
      'closing', case when not exists (select 1 from jsonb_array_elements(v_chain) e where e->>'target' = 'true')
                 then teammate_club(v_end, v_target.id) end);

  else -- ballknowledge
    v_qs := v_puzzle.data->'questions';
    for i in 0..jsonb_array_length(v_qs) - 1 loop
      v_out := v_out || jsonb_build_array(
        jsonb_build_object('q', v_qs->i->'q', 'options', v_qs->i->'options')
        || case when i < coalesce(array_length(v_guesses, 1), 0)
                then jsonb_build_object('chosen', v_guesses[i + 1]::int, 'answer', v_qs->i->'answer')
                else '{}'::jsonb end);
    end loop;
    return v_result || jsonb_build_object(
      'max_guesses', 4, 'needed', 3, 'questions', v_out,
      'correct', (select count(*) from unnest(v_guesses) with ordinality u(c, n)
                  where u.c::int = (v_qs->(u.n::int - 1)->>'answer')::int));
  end if;
end;
$function$;

-- Make a guess (a player's Wikidata ID, or for Ball Knowledge the chosen
-- option, 0 to 3). Pays 5 Fan Coins for a win, once per game per day, so
-- at most 20 a day (four games).
create or replace function public.kickabout_guess(p_game text, p_player_id text)
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_day date := kickabout_day();
  v_puzzle daily_puzzles;
  v_play game_plays;
  v_count integer;
  v_won boolean := false;
  v_done boolean := false;
  v_state jsonb;
begin
  if auth.uid() is null then raise exception 'Sign in to play.'; end if;
  if p_game not in ('scouted', 'journeyman', 'linkup', 'ballknowledge') then raise exception 'Unknown game'; end if;
  if p_game = 'ballknowledge' then
    if p_player_id is null or p_player_id !~ '^[0-3]$' then raise exception 'Pick one of the four answers.'; end if;
  elsif not exists (select 1 from players where id = p_player_id) then
    raise exception 'Pick a player from the list.';
  end if;

  v_puzzle := daily_puzzle(p_game);
  insert into game_plays (user_id, day, game) values (auth.uid(), v_day, p_game) on conflict do nothing;
  -- Locked, so two guesses sent at once are handled one after the other.
  select * into v_play from game_plays where user_id = auth.uid() and day = v_day and game = p_game for update;

  if v_play.finished then raise exception 'You''ve finished today''s game. A new one starts at midnight UK time.'; end if;
  if p_game <> 'ballknowledge' and p_player_id = any(v_play.guesses) then raise exception 'You''ve already guessed that player.'; end if;
  if p_game = 'linkup' and p_player_id = v_puzzle.player_id then raise exception 'That''s the player you start from.'; end if;
  -- Refused without using a go: someone no longer in any squad, whose
  -- teammates we can't check.
  if p_game = 'linkup' and p_player_id <> v_puzzle.player2_id
     and not exists (select 1 from players where id = p_player_id and active) then
    raise exception 'That player isn''t in a squad in our leagues any more, so Link-Up can''t check their teammates. Try someone else.';
  end if;

  update game_plays set guesses = guesses || p_player_id, updated_at = now()
  where user_id = auth.uid() and day = v_day and game = p_game;
  v_count := coalesce(array_length(v_play.guesses, 1), 0) + 1;

  if p_game = 'scouted' then
    v_won := p_player_id = v_puzzle.player_id;
    v_done := v_won or v_count >= 10;
  elsif p_game = 'journeyman' then
    v_won := p_player_id = v_puzzle.player_id;
    v_done := v_won or v_count >= (select count(*) from player_careers where player_id = v_puzzle.player_id);
  elsif p_game = 'linkup' then
    -- Won once the last player in the chain was a teammate of the target
    -- (or the target was guessed as the final link).
    v_state := kickabout_state(p_game);
    select coalesce(bool_or(e->>'target' = 'true'), false) into v_won
    from jsonb_array_elements(v_state->'chain') e;
    if not v_won then
      v_won := teammate_club(coalesce(v_state->'chain'->-1->>'id', v_puzzle.player_id), v_puzzle.player2_id) is not null;
    end if;
    v_done := v_won or v_count >= 6;
  else -- ballknowledge
    v_done := v_count >= 4;
    if v_done then
      v_won := (select count(*) from unnest(v_play.guesses || p_player_id) with ordinality u(c, n)
                where u.c::int = (v_puzzle.data->'questions'->(u.n::int - 1)->>'answer')::int) >= 3;
    end if;
  end if;

  update game_plays set won = v_won, finished = v_done, coins = case when v_won then 5 else 0 end
  where user_id = auth.uid() and day = v_day and game = p_game;
  if v_won then
    update profiles set coin_balance = coin_balance + 5 where id = auth.uid();
  end if;
  return kickabout_state(p_game);
end;
$function$;

-- ===================================================================
-- Error log (supabase-error-log.sql): browser errors reported by the
-- site, listed in admin under Errors.
-- ===================================================================

create table if not exists public.client_errors (
  id          bigserial primary key,
  first_seen  timestamptz not null default now(),
  last_seen   timestamptz not null default now(),
  count       integer not null default 1,
  message     text not null,
  source      text,              -- file:line:column, e.g. /index.html:3120:14
  page        text,              -- the page and section it happened on
  user_agent  text,              -- the browser and device
  signed_in   boolean not null default false
);
create index if not exists client_errors_last_seen on public.client_errors (last_seen desc);
alter table public.client_errors enable row level security;

drop policy if exists "admin reads errors" on public.client_errors;
create policy "admin reads errors" on public.client_errors
  for select using ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');
drop policy if exists "admin clears errors" on public.client_errors;
create policy "admin clears errors" on public.client_errors
  for delete using ((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com');

-- Called by the site: records one error report.
create or replace function public.log_client_error(p_message text, p_source text, p_page text, p_agent text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_msg text := left(btrim(coalesce(p_message, '')), 500);
  v_src text := left(coalesce(p_source, ''), 300);
  v_id bigint;
begin
  if v_msg = '' then return; end if;
  -- Seen today already: count it.
  select id into v_id from client_errors
  where message = v_msg and coalesce(source, '') = v_src and last_seen > now() - interval '1 day'
  order by last_seen desc limit 1;
  if v_id is not null then
    update client_errors set count = least(count + 1, 1000000), last_seen = now(),
      page = left(p_page, 300), user_agent = left(p_agent, 300), signed_in = auth.uid() is not null
    where id = v_id;
    return;
  end if;
  -- Flood guard: at most 200 new errors an hour, and the newest 2,000 kept.
  if (select count(*) from client_errors where first_seen > now() - interval '1 hour') >= 200 then return; end if;
  insert into client_errors (message, source, page, user_agent, signed_in)
  values (v_msg, nullif(v_src, ''), left(p_page, 300), left(p_agent, 300), auth.uid() is not null);
  delete from client_errors where id in (select id from client_errors order by last_seen desc offset 2000);
end;
$function$;
revoke execute on function public.log_client_error(text, text, text, text) from public;
grant execute on function public.log_client_error(text, text, text, text) to anon, authenticated;

-- ===================================================================
-- Plans (supabase-pro-1.sql): Stripe subscriptions, manual grants,
-- user_tier, the leaderboard with tiers, admin plan tools and portfolio
-- snapshots. The watchlist cap and price alerts above use user_tier.
-- ===================================================================

-- ---------- Tables ----------

-- One row per Stripe subscription (the id is Stripe's subscription id).
create table if not exists public.subscriptions (
  id                    text primary key,
  user_id               uuid not null references auth.users(id) on delete cascade,
  stripe_customer_id    text,
  tier                  text check (tier in ('pro', 'ultimate')),
  status                text not null,
  current_period_start  timestamptz,
  current_period_end    timestamptz,
  cancel_at_period_end  boolean not null default false,
  livemode              boolean not null,
  updated_at            timestamptz not null default now()
);
-- For a database that ran an earlier draft of this file.
alter table public.subscriptions add column if not exists current_period_start timestamptz;
create index if not exists subscriptions_user on public.subscriptions (user_id);
alter table public.subscriptions enable row level security;
drop policy if exists "players read own subscriptions" on public.subscriptions;
create policy "players read own subscriptions" on public.subscriptions
  for select using (auth.uid() = user_id);

-- Plans given by hand from admin. No policies: only the admin functions
-- below read or write it.
create table if not exists public.grants (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  tier        text check (tier in ('pro', 'ultimate')),
  until       timestamptz,          -- null: no end date
  note        text,
  granted_at  timestamptz not null default now()
);
alter table public.grants enable row level security;

-- Players given Pro or Ultimate by hand under the old profiles flags
-- (is_pro, is_ultimate, pro_expires_at) keep it as a grant. A player who
-- already has a grant keeps that one.
insert into public.grants (user_id, tier, until, note)
select id, case when is_ultimate then 'ultimate' else 'pro' end, pro_expires_at, 'migrated from profiles'
from public.profiles
where (is_pro or is_ultimate) and (pro_expires_at is null or pro_expires_at > now())
on conflict (user_id) do nothing;

-- Each player's portfolio value at the end of each day (UK date).
create table if not exists public.portfolio_snapshots (
  user_id  uuid references auth.users(id) on delete cascade,
  day      date,
  value    numeric not null,
  primary key (user_id, day)
);
alter table public.portfolio_snapshots enable row level security;
drop policy if exists "players read own snapshots" on public.portfolio_snapshots;
create policy "players read own snapshots" on public.portfolio_snapshots
  for select using (auth.uid() = user_id);

-- Payments settings, edited in admin. Starts in test mode.
insert into public.site_settings (key, value)
values ('payments', '{"mode":"test","portal_url":"","links":{}}'::jsonb)
on conflict (key) do nothing;

-- ---------- Settings ----------

-- Whether the caller is the admin account.
create or replace function public.is_admin()
 returns boolean
 language sql
 stable
 set search_path = public
as $function$
  select coalesce((auth.jwt() ->> 'email') = 'pitchmarketadmin@gmail.com', false);
$function$;

-- Payments mode (off, test or live), portal link and buy links.
create or replace function public.payments_settings()
 returns jsonb
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select coalesce(
    (select value from site_settings where key = 'payments'),
    '{"mode":"test","portal_url":"","links":{}}'::jsonb);
$function$;

-- When the current season started, or null before the first reset (or if
-- the season row doesn't hold a valid date).
create or replace function public.season_start()
 returns timestamptz
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_start text;
begin
  select value ->> 'start' into v_start from site_settings where key = 'season';
  return nullif(btrim(v_start), '')::timestamptz;
exception when others then
  return null;                      -- not a valid date: no season
end;
$function$;

-- ---------- Plans ----------

-- free 0, pro 1, ultimate 2.
create or replace function public.tier_rank(p_tier text)
 returns integer
 language sql
 immutable
 set search_path = public
as $function$
  select case p_tier when 'ultimate' then 2 when 'pro' then 1 else 0 end;
$function$;

-- Whether a subscription gives its tier now. Active or trialing: until 3
-- days after its period ends (the 3 days only cover a late or lost
-- webhook; a cancelled subscription stops when Stripe reports it
-- canceled). Past due (a failed renewal, where Stripe has already moved
-- the period on): only for 3 days from the start of the new period. A
-- test purchase doesn't count once payments mode is live.
drop function if exists public.subscription_counts(text, timestamptz, boolean);
create or replace function public.subscription_counts(p_status text, p_period_start timestamptz,
  p_period_end timestamptz, p_livemode boolean)
 returns boolean
 language sql
 stable
 set search_path = public
as $function$
  select coalesce(
    p_period_end > now() - interval '3 days'
    and (p_status in ('active', 'trialing')
         or (p_status = 'past_due' and p_period_start > now() - interval '3 days'))
    and (p_livemode or coalesce(payments_settings() ->> 'mode', 'test') <> 'live'),
    false);
$function$;

-- A player's plan: {tier, source, period_end, cancel_at_period_end, test,
-- has_subscription}. The highest tier of a counting subscription and an
-- unexpired grant wins; on a tie the subscription is the source.
create or replace function public.plan_of(p_user uuid)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  s subscriptions%rowtype;
  g grants%rowtype;
  v_sub int := 0;
  v_grant int := 0;
begin
  select * into s from subscriptions
  where user_id = p_user and tier is not null
    and subscription_counts(status, current_period_start, current_period_end, livemode)
  order by tier_rank(tier) desc, current_period_end desc
  limit 1;
  if found then v_sub := tier_rank(s.tier); end if;

  select * into g from grants
  where user_id = p_user and tier is not null and (until is null or until > now());
  if found then v_grant := tier_rank(g.tier); end if;

  if v_sub > 0 and v_sub >= v_grant then
    return jsonb_build_object('tier', s.tier, 'source', 'stripe',
      'period_end', s.current_period_end, 'cancel_at_period_end', s.cancel_at_period_end,
      'test', not s.livemode, 'has_subscription', true);
  elsif v_grant > 0 then
    return jsonb_build_object('tier', g.tier, 'source', 'grant',
      'period_end', g.until, 'cancel_at_period_end', false,
      'test', coalesce(not s.livemode, false), 'has_subscription', s.id is not null);
  else
    return jsonb_build_object('tier', 'free', 'source', 'free',
      'period_end', null, 'cancel_at_period_end', false,
      'test', false, 'has_subscription', false);
  end if;
end;
$function$;

-- 'free', 'pro' or 'ultimate'. Every limit checks this.
create or replace function public.user_tier(p_user uuid)
 returns text
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select plan_of(p_user) ->> 'tier';
$function$;

-- Called by the page: the signed-in player's plan.
create or replace function public.my_plan()
 returns jsonb
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select case when auth.uid() is null
    then jsonb_build_object('tier', 'free', 'source', 'free')
    else plan_of(auth.uid()) end;
$function$;

-- ---------- Leaderboard ----------

-- Also added by supabase-names-and-leaderboard.sql; repeated here so this
-- file works whichever is run first.
alter table public.profiles add column if not exists hidden_from_leaderboard boolean not null default false;

-- Top players by coins plus holdings and open bets at current prices, with their tier
-- for badges. Hidden accounts (the organiser's) are left out.
create function public.get_leaderboard(p_limit integer default 20)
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

-- ---------- Admin ----------

-- Everyone on Pro or Ultimate, plus every grant (even one that has ended).
-- tier/source/until are the plan in force; has_grant, grant_tier and
-- grant_until describe the grant on its own (it may be outranked or ended).
drop function if exists public.admin_list_plans();
create function public.admin_list_plans()
 returns table(user_id uuid, email text, display_name text, tier text, source text, until timestamptz, note text,
   has_grant boolean, grant_tier text, grant_until timestamptz)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
#variable_conflict use_column
begin
  if not is_admin() then
    raise exception 'Admins only.';
  end if;
  return query
  select x.user_id, u.email::text, p.display_name,
    pl.plan ->> 'tier', pl.plan ->> 'source',
    -- The end of the plan in force; for an ended grant (free), the grant's end.
    case when pl.plan ->> 'source' = 'free' then g.until else (pl.plan ->> 'period_end')::timestamptz end,
    g.note,
    g.user_id is not null, g.tier, g.until
  from (select s.user_id from subscriptions s union select gr.user_id from grants gr) x
  join auth.users u on u.id = x.user_id
  left join profiles p on p.id = x.user_id
  left join grants g on g.user_id = x.user_id
  cross join lateral (select plan_of(x.user_id) as plan) pl
  where pl.plan ->> 'tier' <> 'free' or g.user_id is not null
  order by lower(u.email);
end;
$function$;

-- Give a player Pro or Ultimate by email, until a date (null: no end).
-- Replaces any grant they already have.
create or replace function public.admin_grant_plan(p_email text, p_tier text, p_until timestamptz, p_note text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid;
begin
  if not is_admin() then
    raise exception 'Admins only.';
  end if;
  if p_tier is null or p_tier not in ('pro', 'ultimate') then
    raise exception 'Plan must be pro or ultimate.';
  end if;
  select id into v_user from auth.users
  where lower(email) = lower(btrim(coalesce(p_email, '')))
  order by created_at
  limit 1;
  if v_user is null then
    raise exception 'No player with that email.';
  end if;
  insert into grants (user_id, tier, until, note, granted_at)
  values (v_user, p_tier, p_until, nullif(btrim(coalesce(p_note, '')), ''), now())
  on conflict (user_id) do update
    set tier = excluded.tier, until = excluded.until, note = excluded.note, granted_at = now();
end;
$function$;

-- Take away a player's grant. A paid subscription is not affected.
create or replace function public.admin_revoke_grant(p_user uuid)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if not is_admin() then
    raise exception 'Admins only.';
  end if;
  delete from grants where user_id = p_user;
end;
$function$;

-- ---------- Portfolio snapshots ----------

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

-- ---------- Who can call what ----------

grant execute on function public.is_admin() to anon, authenticated;
grant execute on function public.payments_settings() to anon, authenticated;
grant execute on function public.season_start() to anon, authenticated;
grant execute on function public.my_plan() to anon, authenticated;
grant execute on function public.get_leaderboard(integer) to anon, authenticated;

revoke execute on function public.tier_rank(text) from public, anon, authenticated;
revoke execute on function public.subscription_counts(text, timestamptz, timestamptz, boolean) from public, anon, authenticated;
revoke execute on function public.plan_of(uuid) from public, anon, authenticated;
revoke execute on function public.user_tier(uuid) from public, anon, authenticated;
grant execute on function public.plan_of(uuid) to service_role;
grant execute on function public.user_tier(uuid) to service_role;

revoke execute on function public.admin_list_plans() from public, anon;
revoke execute on function public.admin_grant_plan(text, text, timestamptz, text) from public, anon;
revoke execute on function public.admin_revoke_grant(uuid) from public, anon;
grant execute on function public.admin_list_plans() to authenticated;
grant execute on function public.admin_grant_plan(text, text, timestamptz, text) to authenticated;
grant execute on function public.admin_revoke_grant(uuid) to authenticated;

revoke execute on function public.take_portfolio_snapshots() from public, anon, authenticated;
grant execute on function public.take_portfolio_snapshots() to service_role;

-- ===================================================================
-- Private leagues (supabase-leagues-1.sql): leagues and their members
-- (one row per stint), create/join/leave/kick, invite codes, limits,
-- Ultimate branding, weekly scores (closed nightly), the Classic table and
-- Player of the week. Players reach the tables only through these
-- functions.
-- ===================================================================

-- ---------- Tables ----------

create table if not exists public.leagues (
  id           bigserial primary key,
  name         text not null,
  type         text not null check (type in ('classic', 'h2h')),
  owner_id     uuid not null references auth.users(id) on delete cascade,
  invite_code  text not null unique,
  colour       text,                -- a key from set_league_branding's list
  emblem       text,                -- likewise
  created_at   timestamptz default now()
);
create index if not exists leagues_owner on public.leagues (owner_id);
alter table public.leagues enable row level security;

-- One row per stint: leaving and rejoining adds a new row.
create table if not exists public.league_members (
  id          bigserial primary key,
  league_id   bigint not null references public.leagues(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  joined_at   timestamptz not null default now(),
  left_at     timestamptz,
  join_value  numeric not null,
  kicked      boolean not null default false
);
-- For databases that loaded an earlier draft without NOT NULL.
alter table public.league_members alter column league_id set not null;
alter table public.league_members alter column user_id set not null;
create unique index if not exists league_members_current
  on public.league_members (league_id, user_id) where left_at is null;
create index if not exists league_members_user on public.league_members (user_id) where left_at is null;
alter table public.league_members enable row level security;

-- One row per closed matchweek (Monday to Sunday, UK time), keyed by its
-- Sunday. void: a Sunday's snapshots were missing, so nobody scored.
create table if not exists public.matchweeks (
  week_end      date primary key,
  season_start  timestamptz not null,
  status        text not null check (status in ('scored', 'void')),
  closed_at     timestamptz not null default now()
);
alter table public.matchweeks enable row level security;

-- Each player's week score (% change in value over the week), stored once
-- when the week closes.
create table if not exists public.player_week_scores (
  week_end  date references public.matchweeks(week_end) on delete cascade,
  user_id   uuid references auth.users(id) on delete cascade,
  pct       numeric(10,2) not null,
  primary key (week_end, user_id)
);
alter table public.player_week_scores enable row level security;

-- No policies: only the functions below read or write these tables.
revoke all on public.leagues, public.league_members, public.matchweeks, public.player_week_scores
  from anon, authenticated;
revoke all on sequence public.leagues_id_seq, public.league_members_id_seq from anon, authenticated;

-- ---------- Helpers (not callable by players) ----------

-- A player's value: coins plus holdings plus open bets at current prices,
-- as on the leaderboard.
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

-- A fresh, unused invite code: 6 characters from an alphabet without
-- look-alikes (no 0/O, 1/I). Random bytes come from gen_random_uuid, whose
-- first 6 bytes are fully random; 256 is a multiple of 32, so every
-- character is equally likely.
create or replace function public.new_league_code()
 returns text
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_bytes bytea;
  v_code text;
begin
  loop
    v_bytes := uuid_send(gen_random_uuid());
    v_code := '';
    for i in 0..5 loop
      v_code := v_code || substr(v_alphabet, get_byte(v_bytes, i) % 32 + 1, 1);
    end loop;
    exit when not exists (select 1 from leagues where invite_code = v_code);
  end loop;
  return v_code;
end;
$function$;

-- The caller's league, locked, for an owner-only action.
create or replace function public.league_for_owner(p_league bigint)
 returns public.leagues
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_league leagues;
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  select * into v_league from leagues where id = p_league for update;
  if not found or not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null) then
    raise exception 'You''re not in this league.';
  end if;
  if v_league.owner_id <> v_uid then raise exception 'Only the owner can do that.'; end if;
  return v_league;
end;
$function$;

-- A league name with control characters (newlines, tabs, ...) removed and
-- spaces trimmed, or an error if that isn't 1–40 characters.
create or replace function public.league_name_ok(p_name text)
 returns text
 language plpgsql
 immutable
 set search_path = public
as $function$
declare
  v_name text := btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]]', '', 'g'));
begin
  if char_length(v_name) not between 1 and 40 then
    raise exception 'League names are 1–40 characters.';
  end if;
  return v_name;
end;
$function$;

-- A player's join value in a league this season (used by join_league and
-- the Classic table): the join value of their first stint in the league
-- this season, where a stint that was running when the season started
-- counts as 2000 (the reset puts everyone on 2000). So leaving and
-- rejoining never resets a player's percentage. Null if they have no stint
-- this season.
create or replace function public.league_season_join_value(p_league bigint, p_user uuid, p_start timestamptz)
 returns numeric
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select case when m.joined_at < p_start then 2000 else m.join_value end
  from league_members m
  where m.league_id = p_league and m.user_id = p_user
    and (m.left_at is null or m.left_at > p_start)
  order by m.joined_at, m.id
  limit 1;
$function$;

-- ---------- Membership ----------

-- A new Classic or H2H league, with the caller as its owner and first
-- member. Free players own 1, Pro 3, Ultimate 5. Leagues owned above the
-- limit (after a downgrade) are kept; only new ones are refused.
create or replace function public.create_league(p_name text, p_type text)
 returns bigint
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_tier text;
  v_limit integer;
  v_name text;
  v_id bigint;
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  v_tier := user_tier(v_uid);
  v_limit := case v_tier when 'ultimate' then 5 when 'pro' then 3 else 1 end;
  if p_type is null or p_type not in ('classic', 'h2h') then
    raise exception 'Choose Classic or H2H.';
  end if;
  v_name := league_name_ok(p_name);
  -- One league action at a time per player, so limits can't be raced.
  perform pg_advisory_xact_lock(hashtextextended('league-player:' || v_uid::text, 0));
  if (select count(*) from leagues where owner_id = v_uid) >= v_limit then
    raise exception '%', 'You can own up to ' || v_limit
      || case when v_limit = 1 then ' league' else ' leagues' end || ' on your plan.'
      || case v_tier when 'pro' then ' Ultimate lets you own 5.'
                     when 'ultimate' then ''
                     else ' Pro lets you own 3.' end;
  end if;
  if (select count(*) from league_members where user_id = v_uid and left_at is null) >= 10 then
    raise exception 'You can be in up to 10 leagues.';
  end if;

  insert into leagues (name, type, owner_id, invite_code)
  values (v_name, p_type, v_uid, new_league_code())
  returning id into v_id;
  insert into league_members (league_id, user_id, join_value)
  values (v_id, v_uid, coalesce(player_value(v_uid), 0));
  return v_id;
end;
$function$;

-- What an invite link shows before anyone signs in: the league's name,
-- type, member count and whether it is full. Nothing else (no members,
-- no owner, no code). Null when there is no such code.
create or replace function public.league_invite_preview(p_code text)
 returns jsonb
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select jsonb_build_object(
    'name', l.name,
    'type', l.type,
    'members', n.c,
    'full', n.c >= 20)
  from leagues l
  cross join lateral (
    select count(*)::integer as c from league_members m
    where m.league_id = l.id and m.left_at is null
  ) n
  where l.invite_code = upper(btrim(coalesce(p_code, ''), E' \t\r\n'));
$function$;

create or replace function public.join_league(p_code text)
 returns bigint
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_league leagues;
  v_start timestamptz := season_start();
  v_value numeric;
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  -- Lock the league row first: two players taking the last place at the
  -- same moment are counted one after the other.
  select * into v_league from leagues
    where invite_code = upper(btrim(coalesce(p_code, ''), E' \t\r\n'))
    for update;
  if not found then raise exception 'No league with that code.'; end if;
  if exists (select 1 from league_members
             where league_id = v_league.id and user_id = v_uid and left_at is null) then
    raise exception 'You''re already in this league.';
  end if;
  if (select count(*) from league_members where league_id = v_league.id and left_at is null) >= 20 then
    raise exception 'This league is full (20 players).';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('league-player:' || v_uid::text, 0));
  if (select count(*) from league_members where user_id = v_uid and left_at is null) >= 10 then
    raise exception 'You can be in up to 10 leagues.';
  end if;

  -- Rejoining in the same season keeps that season's first join value,
  -- the same value the Classic table uses (2000 for a stint that was
  -- running when the season started). Before a season start, any earlier
  -- stint counts.
  if v_start is not null and now() >= v_start then
    v_value := league_season_join_value(v_league.id, v_uid, v_start);
  else
    select join_value into v_value
    from league_members
    where league_id = v_league.id and user_id = v_uid
    order by joined_at, id
    limit 1;
  end if;
  if v_value is null then v_value := coalesce(player_value(v_uid), 0); end if;

  insert into league_members (league_id, user_id, join_value)
  values (v_league.id, v_uid, v_value);
  return v_league.id;
end;
$function$;

create or replace function public.leave_league(p_league bigint)
 returns void
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_league leagues;
  v_cand uuid;
  v_first uuid;
  v_next uuid;
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  select * into v_league from leagues where id = p_league for update;
  if not found then raise exception 'You''re not in this league.'; end if;
  update league_members set left_at = now()
    where league_id = p_league and user_id = v_uid and left_at is null;
  if not found then raise exception 'You''re not in this league.'; end if;

  select user_id into v_first from league_members
    where league_id = p_league and left_at is null
    order by joined_at, id
    limit 1;
  if v_first is null then
    -- The last member left.
    delete from leagues where id = p_league;
    return;
  end if;
  if v_league.owner_id <> v_uid then return; end if;

  -- The owner left: the league passes to the earliest current member who
  -- owns fewer than 3 leagues, or failing that to the earliest current
  -- member. Every current member's player lock is taken first, in user_id
  -- order (after the league row lock, the order join_league uses), so two
  -- hand-overs can't deadlock; the counts are then read under those locks.
  for v_cand in
    select user_id from league_members
    where league_id = p_league and left_at is null
    order by user_id
  loop
    perform pg_advisory_xact_lock(hashtextextended('league-player:' || v_cand::text, 0));
  end loop;
  for v_cand in
    select user_id from league_members
    where league_id = p_league and left_at is null
    order by joined_at, id
  loop
    if (select count(*) from leagues where owner_id = v_cand) < 3 then
      v_next := v_cand;
      exit;
    end if;
  end loop;
  update leagues set owner_id = coalesce(v_next, v_first) where id = p_league;
end;
$function$;

-- p_member is a league_members id (from league_detail).
create or replace function public.kick_member(p_league bigint, p_member bigint)
 returns void
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_league leagues := league_for_owner(p_league);
  v_user uuid;
begin
  select user_id into v_user from league_members
    where id = p_member and league_id = p_league and left_at is null;
  if not found then raise exception 'That player isn''t in this league.'; end if;
  if v_user = v_league.owner_id then raise exception 'Use Leave or Delete for yourself.'; end if;
  update league_members set left_at = now(), kicked = true where id = p_member;
  -- A new code, so the kicked player can't simply rejoin.
  update leagues set invite_code = new_league_code() where id = p_league;
end;
$function$;

create or replace function public.delete_league(p_league bigint)
 returns void
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
begin
  perform league_for_owner(p_league);
  delete from leagues where id = p_league;
end;
$function$;

create or replace function public.rename_league(p_league bigint, p_name text)
 returns void
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_name text;
begin
  perform league_for_owner(p_league);
  v_name := league_name_ok(p_name);
  update leagues set name = v_name where id = p_league;
end;
$function$;

create or replace function public.regenerate_league_code(p_league bigint)
 returns text
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_code text;
begin
  perform league_for_owner(p_league);
  v_code := new_league_code();
  update leagues set invite_code = v_code where id = p_league;
  return v_code;
end;
$function$;

-- Colour and emblem keys; the page maps them to colours and icons. Nulls
-- clear them.
create or replace function public.set_league_branding(p_league bigint, p_colour text, p_emblem text)
 returns void
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_league leagues := league_for_owner(p_league);
begin
  if user_tier(v_league.owner_id) <> 'ultimate' then
    raise exception 'League branding comes with Ultimate.';
  end if;
  if (p_colour is not null and p_colour not in
        ('claret', 'sky', 'emerald', 'gold', 'crimson', 'navy', 'orange', 'purple'))
     or (p_emblem is not null and p_emblem not in
        ('ball', 'boot', 'whistle', 'trophy', 'net', 'cones', 'flag', 'gloves', 'shirt', 'star', 'crown', 'bolt')) then
    raise exception 'Pick a colour and emblem from the list.';
  end if;
  update leagues set colour = p_colour, emblem = p_emblem where id = p_league;
end;
$function$;

-- ---------- Reading ----------

-- The caller's current leagues. Branding shows only while the owner is on
-- Ultimate. unread: the league chat has a message newer than the newest
-- the caller has seen, not theirs and not deleted. Dropped and made again
-- because supabase-chat-1.sql added unread (the last column). PL/pgSQL, so
-- supabase-schema.sql can make it before the chat tables.
drop function if exists public.my_leagues();
create or replace function public.my_leagues()
 returns table(league_id bigint, name text, type text, is_owner boolean, member_count integer,
               colour text, emblem text, unread boolean)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
begin
  return query
  select l.id, l.name, l.type, l.owner_id = m.user_id,
         (select count(*)::integer from league_members c where c.league_id = l.id and c.left_at is null),
         case when b.branded then l.colour end,
         case when b.branded then l.emblem end,
         exists (select 1 from league_messages g
                 where g.league_id = l.id
                   and g.id > coalesce((select r.last_seen_id from league_chat_reads r
                                        where r.user_id = v_uid and r.league_id = l.id), 0)
                   and g.user_id is distinct from v_uid
                   and g.deleted_at is null)
  from league_members m
  join leagues l on l.id = m.league_id
  cross join lateral (select user_tier(l.owner_id) = 'ultimate' as branded) b
  where m.user_id = v_uid and m.left_at is null
  order by m.joined_at, m.id;
end;
$function$;
revoke execute on function public.my_leagues() from public, anon, authenticated;
grant execute on function public.my_leagues() to authenticated;

-- One league for a member: its settings (the invite code only for the
-- owner) and current members (is_me marks the caller). No emails or user ids.
create or replace function public.league_detail(p_league bigint)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_league leagues;
  v_branded boolean;
  v_start timestamptz := season_start();
begin
  select * into v_league from leagues where id = p_league;
  if v_uid is null or not found or not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null) then
    raise exception 'You''re not in this league.';
  end if;
  v_branded := user_tier(v_league.owner_id) = 'ultimate';
  return jsonb_build_object(
    'id', v_league.id,
    'name', v_league.name,
    'type', v_league.type,
    'is_owner', v_league.owner_id = v_uid,
    'invite_code', case when v_league.owner_id = v_uid then v_league.invite_code end,
    'colour', case when v_branded then v_league.colour end,
    'emblem', case when v_branded then v_league.emblem end,
    'season_started', v_start is not null and v_start <= now(),
    'members', coalesce((
      select jsonb_agg(jsonb_build_object(
               'member_id', m.id,
               'display_name', coalesce(p.display_name, 'Trader'),
               'tier', user_tier(m.user_id),
               'is_owner', m.user_id = v_league.owner_id,
               'is_me', m.user_id = v_uid,
               'joined_at', m.joined_at)
             order by m.joined_at, m.id)
      from league_members m
      left join profiles p on p.id = m.user_id
      where m.league_id = p_league and m.left_at is null), '[]'::jsonb));
end;
$function$;

-- ---------- Weekly scores ----------

-- Closes every finished matchweek not yet closed, oldest first, and returns
-- how many it closed. Run by the nightly backup (~03:23 UTC) after the
-- snapshot step succeeds. A week closes once its Sunday is both on or
-- before the trading day the snapshots use (the UK date 6 hours ago) and
-- over on the UK calendar: Monday's run (trading day Sunday) closes the
-- week just after saving Sunday's snapshot, and a run by hand on Sunday
-- (even after 06:00) closes nothing. A run after 06:00 UK on Monday can't
-- save Sunday's value (it stamps Monday), so if Monday's early run was
-- missed, a late Monday run voids that week. A week counts if its previous
-- Sunday is on or after the season start date; it's scored if both its
-- Sunday and the previous Sunday have snapshots, otherwise void. Each week
-- it closes, it then scores that week's H2H fixtures (h2h_score_week) and
-- writes the week's automatic league chat posts (chat_week_posts; a
-- failure there is only logged, so it never undoes the scoring).
-- After closing, it makes the current week's H2H pairings
-- (h2h_make_pairings): the backup calls this only after the night's
-- snapshots are saved, which the pairings need. Does nothing before a
-- season start. p_now (the time of the run) is for tests only.
drop function if exists public.close_matchweeks(date);   -- an earlier draft
create or replace function public.close_matchweeks(p_now timestamptz default null)
 returns integer
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_start timestamptz := season_start();
  v_now timestamptz := coalesce(p_now, now());
  v_calendar_day date := (v_now at time zone 'Europe/London')::date;
  v_first date;
  v_week date;
  v_closed integer := 0;
begin
  if v_start is null then return 0; end if;
  -- One run at a time.
  perform pg_advisory_xact_lock(hashtextextended('close-matchweeks', 0));
  -- The first Sunday at least 7 days after the season start date.
  -- Weeks are closed for the season recorded now, so recording the next
  -- season's start early stops the current season's remaining weeks
  -- closing: record it when you run the reset.
  v_first := (v_start at time zone 'Europe/London')::date + 7;
  v_first := v_first + (7 - extract(isodow from v_first)::integer) % 7;

  for v_week in
    -- Sundays before today (UK time). That is never later than the
    -- trading day, so a Sunday's snapshots (stamped with that trading day)
    -- were saved by the time it closes: the backup calls this only after
    -- this run's snapshots.
    select d::date
    from generate_series(v_first, v_calendar_day - 1, interval '7 days') d
    where not exists (select 1 from matchweeks w where w.week_end = d::date)
    order by 1
  loop
    if exists (select 1 from portfolio_snapshots where day = v_week)
       and exists (select 1 from portfolio_snapshots where day = v_week - 7) then
      insert into matchweeks (week_end, season_start, status) values (v_week, v_start, 'scored');
      insert into player_week_scores (week_end, user_id, pct)
      select v_week, e.user_id,
             case when b.value = 0 then 0
                  -- Kept within numeric(10,2), so one odd value can't stop
                  -- every later week from closing.
                  else least(greatest(round((e.value / b.value - 1) * 100, 2), -99999999.99), 99999999.99)
             end
      from portfolio_snapshots b
      join portfolio_snapshots e on e.user_id = b.user_id and e.day = v_week
      where b.day = v_week - 7;
    else
      insert into matchweeks (week_end, season_start, status) values (v_week, v_start, 'void');
    end if;
    perform h2h_score_week(v_week);
    begin
      perform chat_week_posts(v_week);
    exception when others then
      raise warning 'Chat posts failed: %', sqlerrm;
    end;
    v_closed := v_closed + 1;
  end loop;
  -- Pairing is isolated: a fault in it must not roll back the Classic
  -- closes above. It is retried every later night while the week runs.
  begin
    perform h2h_make_pairings(v_now);
  exception when others then
    raise warning 'H2H pairings failed: %', sqlerrm;
  end;
  return v_closed;
end;
$function$;

-- A league's Classic table: current members ranked by % gained since they
-- joined (this season); ties share a rank. Empty until the season has
-- started (as league_detail's season_started). Bonus coins (Kickabout and
-- achievements, see bonus_coins) earned since the join don't count as a
-- gain: pct = (value - bonus since the join) / join value - 1. The join is
-- the stint league_season_join_value uses: its join time, or the season
-- start for a stint already running then (its value is 2000). Bonus coins
-- from before the join are already in the join value, so they stay.
create or replace function public.league_classic_table(p_league bigint)
 returns table(rank integer, member_id bigint, display_name text, tier text, pct numeric)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
  v_start timestamptz := season_start();
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  if not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null) then
    raise exception 'You''re not in this league.';
  end if;
  if v_start is null or v_start > now() then return; end if;
  return query
  select (rank() over (order by x.pct desc))::integer, x.id, x.display_name, x.tier, x.pct
  from (
    select m.id, coalesce(p.display_name, 'Trader') as display_name, user_tier(m.user_id) as tier,
           case when coalesce(j.v, 0) = 0 then 0::numeric
                else round(((coalesce(player_value(m.user_id), 0)
                             - bonus_coins(m.user_id, s.since, 'infinity')) / j.v - 1) * 100, 2) end as pct
    from league_members m
    left join profiles p on p.id = m.user_id
    cross join lateral (select league_season_join_value(p_league, m.user_id, v_start) as v) j
    -- When that join value was taken: the same stint as
    -- league_season_join_value picks (same filter and order).
    cross join lateral (
      select greatest(f.joined_at, v_start) as since
      from league_members f
      where f.league_id = p_league and f.user_id = m.user_id
        and (f.left_at is null or f.left_at > v_start)
      order by f.joined_at, f.id
      limit 1) s
    where m.league_id = p_league and m.left_at is null
  ) x
  order by x.pct desc, x.display_name, x.id;
end;
$function$;

-- A league's Player of the week for its latest p_limit closed weeks this
-- season, newest first: the highest week score among members who count
-- that week (in the league from before its Monday 00:00 to after its Sunday
-- 23:59:59, UK time). Ties share it. A void week has no winners.
create or replace function public.league_player_of_week(p_league bigint, p_limit integer default 5)
 returns table(week_end date, status text, winners text[], pct numeric)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
  v_start timestamptz := season_start();
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  if not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null) then
    raise exception 'You''re not in this league.';
  end if;
  if v_start is null then return; end if;
  return query
  with w as (
    select mw.week_end, mw.status
    from matchweeks mw
    where mw.season_start = v_start
    order by mw.week_end desc
    limit greatest(coalesce(p_limit, 5), 0)
  ), s as (
    select w.week_end, coalesce(p.display_name, 'Trader') as name, sc.pct,
           rank() over (partition by w.week_end order by sc.pct desc) as r
    from w
    join player_week_scores sc on sc.week_end = w.week_end
    join league_members m on m.league_id = p_league and m.user_id = sc.user_id
      and m.joined_at < ((w.week_end - 6) + time '00:00') at time zone 'Europe/London'
      and (m.left_at is null
           or m.left_at > (w.week_end + time '23:59:59.999') at time zone 'Europe/London')
    left join profiles p on p.id = m.user_id
  )
  select w.week_end, w.status,
         coalesce(array_agg(s.name order by s.name) filter (where s.r = 1), '{}'::text[]),
         max(s.pct) filter (where s.r = 1)
  from w
  left join s on s.week_end = w.week_end
  group by w.week_end, w.status
  order by w.week_end desc;
end;
$function$;

-- ---------- Who can call what ----------

revoke execute on function public.player_value(uuid) from public, anon, authenticated;
revoke execute on function public.new_league_code() from public, anon, authenticated;
revoke execute on function public.league_for_owner(bigint) from public, anon, authenticated;
revoke execute on function public.league_name_ok(text) from public, anon, authenticated;

revoke execute on function public.create_league(text, text) from public, anon;
revoke execute on function public.join_league(text) from public, anon;
revoke execute on function public.league_invite_preview(text) from public;
revoke execute on function public.leave_league(bigint) from public, anon;
revoke execute on function public.kick_member(bigint, bigint) from public, anon;
revoke execute on function public.delete_league(bigint) from public, anon;
revoke execute on function public.rename_league(bigint, text) from public, anon;
revoke execute on function public.regenerate_league_code(bigint) from public, anon;
revoke execute on function public.set_league_branding(bigint, text, text) from public, anon;
revoke execute on function public.league_detail(bigint) from public, anon;
grant execute on function public.create_league(text, text) to authenticated;
grant execute on function public.join_league(text) to authenticated;
grant execute on function public.league_invite_preview(text) to anon, authenticated;
grant execute on function public.leave_league(bigint) to authenticated;
grant execute on function public.kick_member(bigint, bigint) to authenticated;
grant execute on function public.delete_league(bigint) to authenticated;
grant execute on function public.rename_league(bigint, text) to authenticated;
grant execute on function public.regenerate_league_code(bigint) to authenticated;
grant execute on function public.set_league_branding(bigint, text, text) to authenticated;
grant execute on function public.league_detail(bigint) to authenticated;

revoke execute on function public.league_season_join_value(bigint, uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.close_matchweeks(timestamptz) from public, anon, authenticated;
grant execute on function public.close_matchweeks(timestamptz) to service_role;
revoke execute on function public.league_classic_table(bigint) from public, anon;
revoke execute on function public.league_player_of_week(bigint, integer) from public, anon;
grant execute on function public.league_classic_table(bigint) to authenticated;
grant execute on function public.league_player_of_week(bigint, integer) to authenticated;

-- =====================================================================
-- H2H leagues (supabase-leagues-2.sql): fixtures, fair and random
-- pairings, weekly scoring, the H2H table and matchups. Players reach the
-- fixtures only through functions.
-- =====================================================================

-- ---------- Tables ----------

-- One row per match per week in an H2H league. away_user null: past self.
-- cycle: everyone plays everyone once per cycle (per league, per season).
-- The scores and points are filled in when the week is scored.
create table if not exists public.h2h_fixtures (
  id            bigserial primary key,
  league_id     bigint not null references public.leagues(id) on delete cascade,
  season_start  timestamptz not null,
  week_end      date not null,
  cycle         integer not null,
  home_user     uuid not null references auth.users(id) on delete cascade,
  away_user     uuid references auth.users(id) on delete cascade,
  status        text not null default 'pending'
                  check (status in ('pending', 'scored', 'void', 'cancelled')),
  home_pct      numeric(10,2),
  away_pct      numeric(10,2),
  home_points   integer,
  away_points   integer,
  created_at    timestamptz default now(),
  unique (league_id, week_end, home_user),
  check (away_user is distinct from home_user)
);
create index if not exists h2h_fixtures_cycle on public.h2h_fixtures (league_id, season_start, cycle);
alter table public.h2h_fixtures enable row level security;

-- No policies: only the functions read or write it.
revoke all on public.h2h_fixtures from anon, authenticated;
revoke all on sequence public.h2h_fixtures_id_seq from anon, authenticated;

-- ---------- Pairing helpers (not callable by players) ----------

-- Splits a regular graph into perfect matchings ("rounds"), searching at
-- random: the vertex with the fewest options goes first, partners in random
-- order, backtracking when someone is left without a partner. p_open is
-- the p_n x p_n adjacency matrix, row by row (symmetric, false on the
-- diagonal). Returns (vertex, partner, round) triples, or null if it finds
-- none within a few thousand steps (a few restarts of 1000 steps; a full
-- 20-player cycle normally takes about 200).
create or replace function public.h2h_decompose(p_n integer, p_open boolean[])
 returns integer[]
 language plpgsql
 volatile
 set search_path = public
as $function$
declare
  c_attempts constant integer := 5;
  c_steps constant integer := 1000;
  v_edges integer := 0;
  v_open boolean[];
  v_round_of integer[];             -- the round each vertex was last matched in
  v_round integer;                  -- the round being filled
  v_unmatched integer;              -- vertices not yet matched in it
  v_left integer;                   -- edges not yet used
  v_steps integer;
  -- The search stack: one frame per pick.
  f_v integer[]; f_cand integer[]; f_ncand integer[]; f_pos integer[];
  f_round integer[]; f_unmatched integer[]; f_prev_v integer[]; f_prev_w integer[];
  k integer;
  v integer; w integer; i integer; j integer; c integer;
  v_best integer; v_best_c integer; v_ties integer; v_dead boolean;
  v_out integer[];
begin
  for i in 1..p_n loop
    for j in i + 1..p_n loop
      if p_open[(i - 1) * p_n + j] then v_edges := v_edges + 1; end if;
    end loop;
  end loop;
  if v_edges = 0 or p_n % 2 = 1 then return null; end if;

  <<attempt>>
  for a in 1..c_attempts loop
    v_open := p_open;
    v_round_of := array_fill(0, array[p_n]);
    v_round := 1; v_unmatched := p_n; v_left := v_edges; v_steps := 0; k := 0;
    f_v := '{}'; f_ncand := '{}'; f_pos := '{}'; f_round := '{}'; f_unmatched := '{}';
    f_prev_v := '{}'; f_prev_w := '{}';
    f_cand := array_fill(0, array[v_edges * p_n]);
    loop
      if v_left = 0 and v_unmatched = 0 then
        v_out := '{}';
        for i in 1..k loop
          v_out := v_out || array[f_v[i], f_cand[(i - 1) * p_n + f_pos[i]], f_round[i]];
        end loop;
        return v_out;
      end if;
      if v_unmatched = 0 then
        v_round := v_round + 1; v_unmatched := p_n;
      end if;
      -- The unmatched vertex with the fewest options (ties at random).
      v_best := 0; v_best_c := p_n + 1; v_ties := 0; v_dead := false;
      for i in 1..p_n loop
        continue when v_round_of[i] = v_round;
        c := 0;
        for j in 1..p_n loop
          if v_open[(i - 1) * p_n + j] and v_round_of[j] <> v_round then c := c + 1; end if;
        end loop;
        if c = 0 then v_dead := true; exit; end if;
        if c < v_best_c then
          v_best := i; v_best_c := c; v_ties := 1;
        elsif c = v_best_c then
          v_ties := v_ties + 1;
          if random() * v_ties < 1 then v_best := i; end if;
        end if;
      end loop;
      if not v_dead then
        -- New frame: its candidates in random order.
        k := k + 1;
        f_v[k] := v_best; f_round[k] := v_round; f_unmatched[k] := v_unmatched;
        f_pos[k] := 0; f_ncand[k] := 0;
        for j in 1..p_n loop
          if v_open[(v_best - 1) * p_n + j] and v_round_of[j] <> v_round then
            f_ncand[k] := f_ncand[k] + 1;
            c := 1 + floor(random() * f_ncand[k])::integer;
            f_cand[(k - 1) * p_n + f_ncand[k]] := f_cand[(k - 1) * p_n + c];
            f_cand[(k - 1) * p_n + c] := j;
          end if;
        end loop;
      end if;
      -- Take the top frame's next candidate, backtracking past frames
      -- that have none left.
      loop
        if k = 0 then return null; end if;     -- searched everything: none
        v := f_v[k];
        if f_pos[k] > 0 then
          w := f_cand[(k - 1) * p_n + f_pos[k]];
          v_open[(v - 1) * p_n + w] := true; v_open[(w - 1) * p_n + v] := true;
          v_round_of[v] := f_prev_v[k]; v_round_of[w] := f_prev_w[k];
          v_left := v_left + 1; v_round := f_round[k]; v_unmatched := f_unmatched[k];
        end if;
        f_pos[k] := f_pos[k] + 1;
        if f_pos[k] > f_ncand[k] then
          k := k - 1;
          continue;
        end if;
        v_steps := v_steps + 1;
        continue attempt when v_steps > c_steps;
        w := f_cand[(k - 1) * p_n + f_pos[k]];
        f_prev_v[k] := v_round_of[v]; f_prev_w[k] := v_round_of[w];
        v_open[(v - 1) * p_n + w] := false; v_open[(w - 1) * p_n + v] := false;
        v_round_of[v] := v_round; v_round_of[w] := v_round;
        v_unmatched := v_unmatched - 2; v_left := v_left - 1;
        exit;
      end loop;
    end loop;
  end loop;
  return null;
end;
$function$;

-- The cheapest perfect matching it can find on p_n vertices (p_n even),
-- p_cost being the p_n x p_n cost matrix row by row. Branch and bound:
-- vertices in order (the caller shuffles them), partners cheapest first
-- with ties at random, so the first matching tried is the greedy one. A
-- branch is dropped when even each remaining vertex's cheapest free partner
-- couldn't beat the best found. It stops at cost 0, when the search is
-- done, or after 10000 steps; the best found is then improved by swapping
-- partners between two pairs while that lowers the cost (for big leagues
-- where the search can't finish), and returned as each vertex's partner.
drop function if exists public.h2h_min_matching(integer, integer[]);   -- an earlier draft
create or replace function public.h2h_min_matching(p_n integer, p_cost bigint[])
 returns integer[]
 language plpgsql
 volatile
 set search_path = public
as $function$
declare
  c_steps constant integer := 10000;
  v_pref integer[] := '{}';          -- row v: the others, cheapest first
  v_row integer[];
  v_mate integer[];
  v_cost bigint := 0;
  v_best bigint;
  v_best_mate integer[];
  v_steps integer := 0;
  f_v integer[] := '{}'; f_pos integer[] := '{}'; f_cost bigint[] := '{}';
  k integer := 0;
  m integer := p_n - 1;
  v_bound bigint;                    -- twice a lower bound on the rest
  v_better boolean;
  v integer; w integer; i integer; x integer; a integer; b integer; c integer; d integer;
begin
  if p_n < 2 or p_n % 2 = 1 then return null; end if;
  for i in 1..p_n loop
    select array_agg(j order by p_cost[(i - 1) * p_n + j], random()) into v_row
    from generate_series(1, p_n) j where j <> i;
    v_pref := v_pref || v_row;
  end loop;
  v_mate := array_fill(0, array[p_n]);

  <<search>>
  loop
    v := 0;
    for i in 1..p_n loop
      if v_mate[i] = 0 then v := i; exit; end if;
    end loop;
    if v = 0 then
      if v_best is null or v_cost < v_best then
        v_best := v_cost; v_best_mate := v_mate;
      end if;
      exit search when v_best = 0;
    else
      v_bound := 0;
      if v_best is not null then
        for i in 1..p_n loop
          continue when v_mate[i] <> 0;
          for x in 1..m loop
            w := v_pref[(i - 1) * m + x];
            if v_mate[w] = 0 then
              v_bound := v_bound + p_cost[(i - 1) * p_n + w];
              exit;
            end if;
          end loop;
        end loop;
      end if;
      if v_best is null or 2 * v_cost + v_bound < 2 * v_best then
        k := k + 1; f_v[k] := v; f_pos[k] := 0; f_cost[k] := v_cost;
      end if;
    end if;
    -- The top frame's next partner, backtracking as needed.
    loop
      exit search when k = 0;
      v := f_v[k];
      if f_pos[k] > 0 then
        w := v_pref[(v - 1) * m + f_pos[k]];
        v_mate[v] := 0; v_mate[w] := 0; v_cost := f_cost[k];
      end if;
      loop
        f_pos[k] := f_pos[k] + 1;
        exit when f_pos[k] > m or v_mate[v_pref[(v - 1) * m + f_pos[k]]] = 0;
      end loop;
      if f_pos[k] > m then k := k - 1; continue; end if;
      w := v_pref[(v - 1) * m + f_pos[k]];
      -- Partners are cheapest first: no later one can beat the best.
      if v_best is not null and f_cost[k] + p_cost[(v - 1) * p_n + w] >= v_best then
        k := k - 1; continue;
      end if;
      v_steps := v_steps + 1;
      exit search when v_steps > c_steps and v_best is not null;
      v_mate[v] := w; v_mate[w] := v; v_cost := f_cost[k] + p_cost[(v - 1) * p_n + w];
      exit;
    end loop;
  end loop;

  -- Swaps: pairs a-b and c-d become a-c and b-d, or a-d and b-c.
  if v_best > 0 then
    v_mate := v_best_mate;
    loop
      v_better := false;
      for a in 1..p_n loop
        b := v_mate[a];
        continue when b < a;
        for c in 1..p_n loop
          d := v_mate[c];
          continue when c = a or c = b or d < c;
          if p_cost[(a - 1) * p_n + c] + p_cost[(b - 1) * p_n + d]
             < p_cost[(a - 1) * p_n + b] + p_cost[(c - 1) * p_n + d] then
            v_mate[a] := c; v_mate[c] := a; v_mate[b] := d; v_mate[d] := b;
            v_better := true; exit;
          elsif p_cost[(a - 1) * p_n + d] + p_cost[(b - 1) * p_n + c]
             < p_cost[(a - 1) * p_n + b] + p_cost[(c - 1) * p_n + d] then
            v_mate[a] := d; v_mate[d] := a; v_mate[b] := c; v_mate[c] := b;
            v_better := true; exit;
          end if;
        end loop;
      end loop;
      exit when not v_better;
    end loop;
    v_best_mate := v_mate;
  end if;
  return v_best_mate;
end;
$function$;

-- ---------- Pairings ----------

-- Makes a league's fixtures for the matchweek ending on Sunday p_week_end,
-- unless it has some already; returns how many it made. Paired: members
-- whose current stint began before that week's Monday 00:00 (UK) and who
-- have a snapshot for the previous Sunday. With an odd number, one plays
-- past self (a lone member too).
--
-- Fixtures this cycle (this season, not cancelled; void weeks count) are
-- avoided first: a matching with no pair played this cycle, which also
-- leaves the rest of the cycle playable when everyone is still here (it
-- finds the whole rest of the cycle and takes one of its weeks). When
-- members have joined or left mid-cycle that may be impossible, and the
-- matching with the fewest repeats is used. Past self goes to whoever has
-- had it least this cycle, then to someone who didn't have it last week.
-- Choices among equals are random. When every pair of the members being
-- paired has played this cycle, a new cycle starts.
--
-- Only while the week is in progress (from its Monday 00:00 to its Sunday
-- 23:59:59, UK time): never early (opponents stay hidden) and never for a
-- finished week; otherwise returns 0. p_now (the time of the run) is for
-- tests only.
drop function if exists public.h2h_pair_week(bigint, date);   -- an earlier draft
create or replace function public.h2h_pair_week(p_league bigint, p_week_end date, p_now timestamptz default null)
 returns integer
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_start timestamptz := season_start();
  v_now timestamptz := coalesce(p_now, now());
  v_monday timestamptz;
  v_users uuid[];
  v_n integer;                       -- players paired
  v_size integer;                    -- vertices: players, plus past self if odd
  v_self integer;                    -- the past-self vertex (0 if none)
  v_cycle integer;
  v_played integer[];                -- times each pair played this cycle
  v_selfs integer[];                 -- times each player had past self this cycle
  v_last boolean[];                  -- had past self last week
  v_unplayed integer[];              -- opponents each player hasn't played this cycle
  v_open boolean[];
  v_cost bigint[];
  v_deg integer[];
  v_regular boolean;
  v_rounds integer[];
  v_mate integer[];
  v_pick integer; v_pick_cost bigint; v_ties integer; c integer;
  v_made integer := 0;
  r record;
  i integer; j integer; x integer;
begin
  if v_start is null or p_week_end is null then return 0; end if;
  if extract(isodow from p_week_end) <> 7 then
    raise exception 'A matchweek ends on a Sunday.';
  end if;
  v_monday := ((p_week_end - 6) + time '00:00') at time zone 'Europe/London';
  if v_now < v_monday or v_now >= ((p_week_end + 1) + time '00:00') at time zone 'Europe/London' then
    return 0;                         -- not started yet, or already finished
  end if;
  -- One pairing per league at a time; a second run finds the fixtures.
  perform 1 from leagues where id = p_league and type = 'h2h' for update;
  if not found then return 0; end if;
  if exists (select 1 from h2h_fixtures where league_id = p_league and week_end = p_week_end) then
    return 0;
  end if;

  select array_agg(m.user_id order by random()) into v_users
  from league_members m
  where m.league_id = p_league and m.left_at is null and m.joined_at < v_monday
    and exists (select 1 from portfolio_snapshots s where s.user_id = m.user_id and s.day = p_week_end - 7);
  v_n := coalesce(cardinality(v_users), 0);
  if v_n = 0 then return 0; end if;
  v_size := v_n + v_n % 2;
  v_self := case when v_n % 2 = 1 then v_size else 0 end;

  -- This cycle so far.
  select coalesce(max(cycle), 1) into v_cycle
  from h2h_fixtures
  where league_id = p_league and season_start = v_start and status <> 'cancelled';
  v_played := array_fill(0, array[v_size * v_size]);
  v_selfs := array_fill(0, array[v_n]);
  for r in
    select home_user, away_user from h2h_fixtures
    where league_id = p_league and season_start = v_start and cycle = v_cycle and status <> 'cancelled'
  loop
    i := array_position(v_users, r.home_user);
    if r.away_user is null then
      if i is not null then v_selfs[i] := v_selfs[i] + 1; end if;
    else
      j := array_position(v_users, r.away_user);
      if i is not null and j is not null then
        v_played[(i - 1) * v_size + j] := v_played[(i - 1) * v_size + j] + 1;
        v_played[(j - 1) * v_size + i] := v_played[(j - 1) * v_size + i] + 1;
      end if;
    end if;
  end loop;
  -- Every pair has played: a new cycle.
  if v_n >= 2 and not exists (
      select 1 from generate_series(1, v_n) a, generate_series(1, v_n) b
      where a < b and v_played[(a - 1) * v_size + b] = 0) then
    v_cycle := v_cycle + 1;
    v_played := array_fill(0, array[v_size * v_size]);
    v_selfs := array_fill(0, array[v_n]);
  end if;
  v_last := array_fill(false, array[v_n]);
  for r in
    select home_user from h2h_fixtures
    where league_id = p_league and season_start = v_start and week_end = p_week_end - 7
      and away_user is null and status <> 'cancelled'
  loop
    i := array_position(v_users, r.home_user);
    if i is not null then v_last[i] := true; end if;
  end loop;

  -- Open pairs (not played this cycle; for past self, not had it) and costs,
  -- in order of importance: pairs repeated this cycle; past self to someone
  -- who has had it more often this cycle; past self to someone who had it
  -- last week; how often the repeated pairs have played; and, among equals,
  -- past self to whoever has the most opponents still to play this cycle
  -- (they'll be busy later, so this is their best chance of a turn).
  v_unplayed := array_fill(0, array[v_n]);
  for i in 1..v_n loop
    for j in 1..v_n loop
      if i <> j and v_played[(i - 1) * v_size + j] = 0 then v_unplayed[i] := v_unplayed[i] + 1; end if;
    end loop;
  end loop;
  v_open := array_fill(false, array[v_size * v_size]);
  v_cost := array_fill(0, array[v_size * v_size]);
  v_deg := array_fill(0, array[v_size]);
  for i in 1..v_size loop
    for j in 1..v_size loop
      continue when i = j;
      x := (i - 1) * v_size + j;
      if i = v_self or j = v_self then
        c := least(i, j);              -- the player (past self is the last vertex)
        v_open[x] := v_selfs[c] = 0;
        v_cost[x] := 1000000000::bigint * v_selfs[c] + case when v_last[c] then 100000000 else 0 end
          + (v_n - 1 - v_unplayed[c]);
      else
        v_open[x] := v_played[x] = 0;
        v_cost[x] := case when v_played[x] > 0 then 1000000000000::bigint else 0 end
          + 10000::bigint * v_played[x];
      end if;
      if v_open[x] then v_deg[i] := v_deg[i] + 1; end if;
    end loop;
  end loop;
  v_regular := v_deg[1] >= 1 and not exists (select 1 from unnest(v_deg) d where d <> v_deg[1]);

  -- Everyone can still play everyone left this cycle: split what's left of
  -- the cycle into weeks and take the fairest of them (random among equals).
  if v_regular then
    v_rounds := h2h_decompose(v_size, v_open);
  end if;
  if v_rounds is not null then
    v_pick := 0; v_pick_cost := null; v_ties := 0;
    for r in
      select t.rnd, sum(v_cost[(t.v - 1) * v_size + t.w])::bigint as cost
      from (select v_rounds[3 * g - 2] as v, v_rounds[3 * g - 1] as w, v_rounds[3 * g] as rnd
            from generate_series(1, cardinality(v_rounds) / 3) g) t
      group by t.rnd
    loop
      if v_pick_cost is null or r.cost < v_pick_cost then
        v_pick := r.rnd; v_pick_cost := r.cost; v_ties := 1;
      elsif r.cost = v_pick_cost then
        v_ties := v_ties + 1;
        if random() * v_ties < 1 then v_pick := r.rnd; end if;
      end if;
    end loop;
    v_mate := array_fill(0, array[v_size]);
    for i in 1..cardinality(v_rounds) / 3 loop
      if v_rounds[3 * i] = v_pick then
        v_mate[v_rounds[3 * i - 2]] := v_rounds[3 * i - 1];
        v_mate[v_rounds[3 * i - 1]] := v_rounds[3 * i - 2];
      end if;
    end loop;
  else
    v_mate := h2h_min_matching(v_size, v_cost);
  end if;

  -- The order is random, so home and away are too.
  for i in 1..v_n loop
    continue when v_mate[i] < i;
    insert into h2h_fixtures (league_id, season_start, week_end, cycle, home_user, away_user)
    values (p_league, v_start, p_week_end, v_cycle, v_users[i],
            case when v_mate[i] = v_self then null else v_users[v_mate[i]] end);
    v_made := v_made + 1;
  end loop;
  return v_made;
end;
$function$;

-- For every H2H league, makes the current UK matchweek's pairings (the week
-- ending this coming Sunday, or today on a Sunday) and returns how many
-- fixtures it made. Only once the season has started and from its first
-- matchweek (the first Sunday at least 7 days after the season start
-- date, as close_matchweeks). A week is paired only while it's current, so
-- a missed Monday is made up on Tuesday and a finished week never is.
-- p_now (the time of the run) is for tests only.
create or replace function public.h2h_make_pairings(p_now timestamptz default null)
 returns integer
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_start timestamptz := season_start();
  v_now timestamptz := coalesce(p_now, now());
  v_today date := (v_now at time zone 'Europe/London')::date;
  v_week date;
  v_first date;
  v_made integer := 0;
  v_league bigint;
begin
  if v_start is null or v_start > v_now then return 0; end if;
  v_week := v_today + (7 - extract(isodow from v_today)::integer) % 7;
  v_first := (v_start at time zone 'Europe/London')::date + 7;
  v_first := v_first + (7 - extract(isodow from v_first)::integer) % 7;
  if v_week < v_first then return 0; end if;
  for v_league in select id from leagues where type = 'h2h' order by id loop
    v_made := v_made + h2h_pair_week(v_league, v_week, v_now);
  end loop;
  return v_made;
end;
$function$;

-- ---------- Scoring (called by close_matchweeks) ----------

-- Scores a closed matchweek's pending H2H fixtures in every league and
-- returns how many it changed. close_matchweeks calls it right after
-- closing the week, so each week is scored once. A void week's fixtures
-- become void (no points; their pairs still count as played this cycle).
-- Otherwise each side scores their week score (0 if they have none): higher
-- 3 points, equal (to 2 decimals) 1 each, lower 0. A side who is no longer
-- in the league at the end of the week (no stint from before its Monday
-- 00:00 to its end, UK time; so kicked and back in the same week counts as
-- gone) gets no result (no score or points), and their opponent plays
-- their own previous week instead, as does a past-self fixture: their week
-- score that week this season, or 0.
create or replace function public.h2h_score_week(p_week_end date)
 returns integer
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_week matchweeks;
  v_monday timestamptz := ((p_week_end - 6) + time '00:00') at time zone 'Europe/London';
  v_next timestamptz := ((p_week_end + 1) + time '00:00') at time zone 'Europe/London';
  v_n integer;
begin
  select * into v_week from matchweeks where week_end = p_week_end;
  if not found then return 0; end if;
  if v_week.status = 'void' then
    update h2h_fixtures set status = 'void'
    where week_end = p_week_end and season_start = v_week.season_start and status = 'pending';
    get diagnostics v_n = row_count;
    return v_n;
  end if;

  with sides as (
    select f.id, h.stayed as h_in, h.pct as h_pct, h.prev as h_prev,
           a.stayed as a_in, a.pct as a_pct, a.prev as a_prev
    from h2h_fixtures f
    cross join lateral (
      select exists (select 1 from league_members m
                     where m.league_id = f.league_id and m.user_id = f.home_user
                       and m.joined_at < v_monday and (m.left_at is null or m.left_at >= v_next)) as stayed,
             coalesce((select sc.pct from player_week_scores sc
                       where sc.week_end = p_week_end and sc.user_id = f.home_user), 0) as pct,
             coalesce((select sc.pct from player_week_scores sc
                       join matchweeks w on w.week_end = sc.week_end and w.season_start = v_week.season_start
                       where sc.week_end = p_week_end - 7 and sc.user_id = f.home_user), 0) as prev
    ) h
    cross join lateral (
      select f.away_user is not null and exists (select 1 from league_members m
                     where m.league_id = f.league_id and m.user_id = f.away_user
                       and m.joined_at < v_monday and (m.left_at is null or m.left_at >= v_next)) as stayed,
             coalesce((select sc.pct from player_week_scores sc
                       where sc.week_end = p_week_end and sc.user_id = f.away_user), 0) as pct,
             coalesce((select sc.pct from player_week_scores sc
                       join matchweeks w on w.week_end = sc.week_end and w.season_start = v_week.season_start
                       where sc.week_end = p_week_end - 7 and sc.user_id = f.away_user), 0) as prev
    ) a
    where f.week_end = p_week_end and f.season_start = v_week.season_start and f.status = 'pending'
  ), vs as (
    -- What each side plays against: the opponent, or their own last week.
    select s.*, case when s.a_in then s.a_pct else s.h_prev end as h_opp,
                case when s.h_in then s.h_pct else s.a_prev end as a_opp
    from sides s
  )
  update h2h_fixtures f
  set status = 'scored',
      home_pct = case when vs.h_in then vs.h_pct end,
      away_pct = case when vs.a_in then vs.a_pct end,
      home_points = case when not vs.h_in then null
                         when vs.h_pct > vs.h_opp then 3 when vs.h_pct = vs.h_opp then 1 else 0 end,
      away_points = case when not vs.a_in then null
                         when vs.a_pct > vs.a_opp then 3 when vs.a_pct = vs.a_opp then 1 else 0 end
  from vs
  where f.id = vs.id;
  get diagnostics v_n = row_count;
  return v_n;
end;
$function$;

-- ---------- What members see ----------

-- A league's H2H table for this season: current members with their
-- results this season (results belong to the player, so leaving and
-- rejoining keeps them; former members don't appear). Ranked by points,
-- then total week score % over their matches; ties on both share a rank;
-- then by name. Empty until the season has started.
create or replace function public.league_h2h_table(p_league bigint)
 returns table(rank integer, member_id bigint, display_name text, tier text, played integer, won integer,
               drawn integer, lost integer, points integer, pct_total numeric)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
  v_start timestamptz := season_start();
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  if not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null) then
    raise exception 'You''re not in this league.';
  end if;
  if v_start is null or v_start > now() then return; end if;
  return query
  with res as (
    select f.home_user as user_id, f.home_pct as pct, f.home_points as pts
    from h2h_fixtures f
    where f.league_id = p_league and f.season_start = v_start and f.status = 'scored'
      and f.home_points is not null
    union all
    select f.away_user, f.away_pct, f.away_points
    from h2h_fixtures f
    where f.league_id = p_league and f.season_start = v_start and f.status = 'scored'
      and f.away_points is not null
  ), x as (
    select m.id, coalesce(p.display_name, 'Trader') as name, user_tier(m.user_id) as plan,
           count(res.pts)::integer as p_played,
           (count(*) filter (where res.pts = 3))::integer as p_won,
           (count(*) filter (where res.pts = 1))::integer as p_drawn,
           (count(*) filter (where res.pts = 0))::integer as p_lost,
           coalesce(sum(res.pts), 0)::integer as p_points,
           coalesce(sum(res.pct), 0)::numeric as p_pct
    from league_members m
    left join profiles p on p.id = m.user_id
    left join res on res.user_id = m.user_id
    where m.league_id = p_league and m.left_at is null
    group by m.id, m.user_id, p.display_name
  )
  select (rank() over (order by x.p_points desc, x.p_pct desc))::integer, x.id, x.name, x.plan,
         x.p_played, x.p_won, x.p_drawn, x.p_lost, x.p_points, x.p_pct
  from x
  order by x.p_points desc, x.p_pct desc, x.name, x.id;
end;
$function$;

-- A league's matchups for a member, names only:
--   current: the UK week in progress and its pairings, once the job has
--     made them (null before then; never a later week);
--   recent: the latest p_recent finished weeks this season (scored or
--     void), newest first, with each side's week score and points (null
--     for past self, and for a side with no result), and past_pct: when
--     one side played their own previous week (past self, or the opponent
--     gone), that previous week's score they were compared against (0 if
--     none); null otherwise.
-- {"current": null, "recent": []} until the season has started.
create or replace function public.league_h2h_matchups(p_league bigint, p_recent integer default 3)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_start timestamptz := season_start();
  v_today date := (now() at time zone 'Europe/London')::date;
  v_week date := v_today + (7 - extract(isodow from v_today)::integer) % 7;
  v_fixtures jsonb;
  v_recent jsonb;
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  if not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null) then
    raise exception 'You''re not in this league.';
  end if;
  if v_start is null or v_start > now() then
    return jsonb_build_object('current', null::jsonb, 'recent', '[]'::jsonb);
  end if;

  select jsonb_agg(jsonb_build_object(
           'home', coalesce(h.display_name, 'Trader'),
           'away', case when f.away_user is not null then coalesce(a.display_name, 'Trader') end)
         order by f.id)
  into v_fixtures
  from h2h_fixtures f
  left join profiles h on h.id = f.home_user
  left join profiles a on a.id = f.away_user
  where f.league_id = p_league and f.season_start = v_start and f.week_end = v_week
    and f.status = 'pending';

  select coalesce(jsonb_agg(jsonb_build_object('week_end', w.week_end, 'status', w.status,
                                               'fixtures', w.fixtures)
                            order by w.week_end desc), '[]'::jsonb)
  into v_recent
  from (
    select f.week_end, min(f.status) as status,
           jsonb_agg(jsonb_build_object(
             'home', coalesce(h.display_name, 'Trader'),
             'away', case when f.away_user is not null then coalesce(a.display_name, 'Trader') end,
             'home_pct', f.home_pct, 'away_pct', f.away_pct,
             'home_points', f.home_points, 'away_points', f.away_points,
             'past_pct', case when ps.user_id is not null then
               coalesce((select sc.pct from player_week_scores sc
                         join matchweeks mw on mw.week_end = sc.week_end and mw.season_start = f.season_start
                         where sc.week_end = f.week_end - 7 and sc.user_id = ps.user_id), 0) end)
           order by f.id) as fixtures
    from h2h_fixtures f
    left join profiles h on h.id = f.home_user
    left join profiles a on a.id = f.away_user
    -- Who played their own previous week, if anyone: the side with a
    -- result whose opponent has none (past self, or gone).
    cross join lateral (
      select case when f.status <> 'scored' then null
                  when f.home_points is not null and f.away_points is null then f.home_user
                  when f.home_points is null and f.away_points is not null then f.away_user
             end as user_id
    ) ps
    where f.league_id = p_league and f.season_start = v_start and f.status in ('scored', 'void')
    group by f.week_end
    order by f.week_end desc
    limit greatest(coalesce(p_recent, 3), 0)
  ) w;

  return jsonb_build_object(
    'current', case when v_fixtures is not null
                    then jsonb_build_object('week_end', v_week, 'fixtures', v_fixtures) end,
    'recent', v_recent);
end;
$function$;

-- ---------- Who can call what ----------

revoke execute on function public.h2h_decompose(integer, boolean[]) from public, anon, authenticated;
revoke execute on function public.h2h_min_matching(integer, bigint[]) from public, anon, authenticated;
revoke execute on function public.h2h_pair_week(bigint, date, timestamptz) from public, anon, authenticated;
revoke execute on function public.h2h_make_pairings(timestamptz) from public, anon, authenticated;
revoke execute on function public.h2h_score_week(date) from public, anon, authenticated;
revoke execute on function public.league_h2h_table(bigint) from public, anon;
revoke execute on function public.league_h2h_matchups(bigint, integer) from public, anon;
grant execute on function public.league_h2h_table(bigint) to authenticated;
grant execute on function public.league_h2h_matchups(bigint, integer) to authenticated;

-- =====================================================================
-- League chat (supabase-chat-1.sql): members-only messages in each
-- private league, the text and spam checks, deletes and read markers.
-- Players reach the tables only through these functions.
-- =====================================================================

-- ---------- Tables ----------

-- One row per message. user_id null: an automatic post (kind 'system'),
-- or an author whose account has gone.
create table if not exists public.league_messages (
  id          bigserial primary key,
  league_id   bigint not null references public.leagues(id) on delete cascade,
  user_id     uuid references auth.users(id) on delete set null,
  kind        text not null check (kind in ('user', 'system')),
  body        text not null,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  deleted_by  uuid
);
create index if not exists league_messages_league on public.league_messages (league_id, id);
create index if not exists league_messages_user on public.league_messages (user_id, created_at);
alter table public.league_messages enable row level security;

-- The newest message id each player has seen in each league.
create table if not exists public.league_chat_reads (
  user_id       uuid references auth.users(id) on delete cascade,
  league_id     bigint references public.leagues(id) on delete cascade,
  last_seen_id  bigint not null,
  primary key (user_id, league_id)
);
alter table public.league_chat_reads enable row level security;

-- No policies: only the functions below read or write these tables.
revoke all on public.league_messages, public.league_chat_reads from anon, authenticated;
revoke all on sequence public.league_messages_id_seq from anon, authenticated;

-- Which league weeks have had their automatic post (chat_week_posts), so
-- each is posted at most once.
create table if not exists public.chat_week_posts_done (
  league_id  bigint references public.leagues(id) on delete cascade,
  week_end   date,
  primary key (league_id, week_end)
);
alter table public.chat_week_posts_done enable row level security;
revoke all on public.chat_week_posts_done from anon, authenticated;

-- ---------- Text check (not callable by players) ----------

-- A message with non-breaking spaces made plain spaces, invisible
-- characters (zero-width, soft hyphens, text-direction marks) and control
-- characters (newlines, tabs, ...) removed and spaces trimmed, or an error
-- if it isn't 1–280 characters, looks like a link or has a blocked word.
-- A link is http, www., or a name and a common web address ending such as
-- .com, .bet or .co.uk, where the name has a letter (bet365.com) or the
-- ending has 3 or more letters (888.com, 247.bet). So a number before a
-- 2-letter ending isn't a link: 3.co and 2.de pass, as do 5.8% and 2.1.
-- Words are matched whole and in any case, so "Scunthorpe" passes. The
-- blocked list is kept short: slurs and the strongest
-- swears (mild words like "damn" and "crap" are fine, and so are words
-- with innocent meanings).
create or replace function public.chat_text_ok(p_body text)
 returns text
 language plpgsql
 immutable
 security definer
 set search_path = public
as $function$
declare
  v_body text := regexp_replace(
                   regexp_replace(
                     regexp_replace(translate(coalesce(p_body, ''), chr(160), ' '),
                                    '[\u00AD\u180E\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]', '', 'g'),
                     '[[:cntrl:]]', '', 'g'),
                   '^[[:space:]]+|[[:space:]]+$', '', 'g');
begin
  if char_length(v_body) not between 1 and 280 then
    raise exception 'Messages are 1–280 characters.';
  end if;
  if v_body ~* ('\mhttps?\M|\mwww\.'
                '|[[:alpha:]][[:alnum:]-]*\.(com|net|org|co|uk|io|ly|gg|me|app|xyz|info'
                '|tv|bet|de|fr|eu|ai|to|ru|biz|shop|live|site|online)\M'
                '|[[:digit:]]\.(com|net|org|app|xyz|info|bet|biz|shop|live|site|online)\M') then
    raise exception 'Links aren''t allowed in league chat.';
  end if;
  if v_body ~* ('\m(fuck\w*|motherfuck\w*|cunts?|twats?|nigg(er|a)s?|faggots?|retards?|spastics?|spazz?'
                '|pakis?|kikes?|wogs?|gooks?|trann(y|ies))\M') then
    raise exception 'Please keep it friendly.';
  end if;
  return v_body;
end;
$function$;

-- ---------- Reading, sending, deleting ----------

-- A league's chat for a current member: the latest 50 messages, or with
-- p_after the messages after that id (up to 200), oldest first. name is
-- the author's display name (null for automatic posts); is_me marks the
-- caller's own; can_delete is true for the author, the league owner and
-- admin. A deleted message comes back with deleted true and no body.
-- Marks the newest message returned as seen (never moving the marker back).
create or replace function public.league_chat(p_league bigint, p_after bigint default null)
 returns jsonb
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_moderator boolean;
  v_messages jsonb;
  v_newest bigint;
begin
  if v_uid is null or not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null and not kicked) then
    raise exception 'Not in this league.';
  end if;
  v_moderator := is_admin() or exists (select 1 from leagues where id = p_league and owner_id = v_uid);

  with picked as (
    (select g.* from league_messages g
     where g.league_id = p_league and p_after is null
     order by g.id desc limit 50)
    union all
    (select g.* from league_messages g
     where g.league_id = p_league and g.id > p_after
     order by g.id limit 200)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', x.id,
           'kind', x.kind,
           'name', case when x.kind = 'user' then coalesce(p.display_name, 'Trader') end,
           'is_me', coalesce(x.user_id = v_uid, false),
           'can_delete', x.deleted_at is null and (coalesce(x.user_id = v_uid, false) or v_moderator),
           'deleted', x.deleted_at is not null,
           'body', case when x.deleted_at is null then x.body end,
           'created_at', x.created_at)
         order by x.id), '[]'::jsonb),
         max(x.id)
  into v_messages, v_newest
  from picked x
  left join profiles p on p.id = x.user_id;

  if v_newest is not null then
    insert into league_chat_reads (user_id, league_id, last_seen_id)
    values (v_uid, p_league, v_newest)
    on conflict (user_id, league_id) do update
      set last_seen_id = greatest(league_chat_reads.last_seen_id, excluded.last_seen_id);
  end if;

  return jsonb_build_object('messages', v_messages, 'can_post', true);
end;
$function$;

-- Posts a message from a current member and returns its id. The text is
-- checked by chat_text_ok. At most one message every 3 seconds and 100
-- per UK day per player, across all their leagues.
create or replace function public.league_chat_send(p_league bigint, p_body text)
 returns bigint
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_body text;
  v_id bigint;
begin
  if v_uid is null or not exists (select 1 from league_members
      where league_id = p_league and user_id = v_uid and left_at is null and not kicked) then
    raise exception 'Not in this league.';
  end if;
  v_body := chat_text_ok(p_body);
  -- One send at a time per player, so two sends at once can't both pass
  -- the limits below.
  perform pg_advisory_xact_lock(hashtextextended('chat-player:' || v_uid::text, 0));
  if exists (select 1 from league_messages
             where user_id = v_uid and created_at > now() - interval '3 seconds') then
    raise exception 'Slow down a little.';
  end if;
  if (select count(*) from league_messages
      where user_id = v_uid
        and created_at >= date_trunc('day', now() at time zone 'Europe/London') at time zone 'Europe/London')
     >= 100 then
    raise exception 'That''s the limit of 100 messages today.';
  end if;
  insert into league_messages (league_id, user_id, kind, body)
  values (p_league, v_uid, 'user', v_body)
  returning id into v_id;
  return v_id;
end;
$function$;

-- Deletes a message: allowed for its author or the league owner (while a
-- current member), or admin. The row stays, stamped with who and when;
-- deleting it again changes nothing.
create or replace function public.league_chat_delete(p_message bigint)
 returns void
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_msg league_messages;
begin
  select * into v_msg from league_messages where id = p_message;
  if v_uid is null or not found or not (
       is_admin()
       or (exists (select 1 from league_members
                   where league_id = v_msg.league_id and user_id = v_uid and left_at is null and not kicked)
           and (v_msg.user_id = v_uid
                or exists (select 1 from leagues where id = v_msg.league_id and owner_id = v_uid)))) then
    raise exception 'You can''t delete that message.';
  end if;
  update league_messages set deleted_at = now(), deleted_by = v_uid
  where id = p_message and deleted_at is null;
end;
$function$;

-- ---------- Automatic posts (not callable by players) ----------

-- Posts a closed, scored week's result into the chat of every league with
-- 2 or more current members, and returns how many posts it wrote. Classic:
-- "Week ending 14 Dec: Sam topped the league with +6.2%.", the top week
-- score among the members who count that week, as league_player_of_week
-- (ties share it: "Ann and Bob", "Ann, Bob and Cy"). H2H: "Week ending
-- 14 Dec results: Sam beat Dee, Ann drew with Bob.", the week's scored
-- matches by their points, leaving out past-self matches and matches where
-- either side was no longer in the league (no result for them). Nothing for a league with nothing
-- to say, a void week or a week not closed. Each league's week is posted
-- at most once (chat_week_posts_done). close_matchweeks calls it for each
-- week it closes.
create or replace function public.chat_week_posts(p_week date)
 returns integer
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_week matchweeks;
  v_monday timestamptz := ((p_week - 6) + time '00:00') at time zone 'Europe/London';
  v_end timestamptz := (p_week + time '23:59:59.999') at time zone 'Europe/London';
  v_league leagues;
  v_names text[];
  v_n integer;
  v_pct numeric;
  v_body text;
  v_posted integer := 0;
begin
  select * into v_week from matchweeks where week_end = p_week;
  if not found or v_week.status <> 'scored' then return 0; end if;
  for v_league in
    select l.* from leagues l
    where (select count(*) from league_members m
           where m.league_id = l.id and m.left_at is null and not m.kicked) >= 2
    order by l.id
  loop
    v_body := null;
    if v_league.type = 'h2h' then
      -- d: above 0 the home side won, below 0 the away side, 0 a draw.
      select 'Week ending ' || to_char(p_week, 'FMDD Mon') || ' results: '
             || string_agg(case when x.d > 0 then x.home || ' beat ' || x.away
                                when x.d < 0 then x.away || ' beat ' || x.home
                                else x.home || ' drew with ' || x.away end, ', ' order by x.id)
             || '.'
      into v_body
      from (select f.id, coalesce(ph.display_name, 'Trader') as home, coalesce(pa.display_name, 'Trader') as away,
                   f.home_points - f.away_points as d
            from h2h_fixtures f
            left join profiles ph on ph.id = f.home_user
            left join profiles pa on pa.id = f.away_user
            where f.league_id = v_league.id and f.week_end = p_week and f.season_start = v_week.season_start
              and f.status = 'scored' and f.away_user is not null
              and f.home_points is not null and f.away_points is not null) x;
    else
      select array_agg(s.name order by s.name), max(s.pct)
      into v_names, v_pct
      from (select coalesce(p.display_name, 'Trader') as name, sc.pct,
                   rank() over (order by sc.pct desc) as r
            from player_week_scores sc
            join league_members m on m.league_id = v_league.id and m.user_id = sc.user_id
              and m.joined_at < v_monday and (m.left_at is null or m.left_at > v_end)
            left join profiles p on p.id = m.user_id
            where sc.week_end = p_week) s
      where s.r = 1;
      v_n := cardinality(v_names);
      if v_n > 0 then
        v_body := 'Week ending ' || to_char(p_week, 'FMDD Mon') || ': '
                  || case when v_n = 1 then v_names[1]
                          else array_to_string(v_names[1:v_n - 1], ', ') || ' and ' || v_names[v_n] end
                  || ' topped the league with '
                  || case when round(v_pct, 1) < 0 then '-' else '+' end
                  || to_char(abs(round(v_pct, 1)), 'FM999999990.0') || '%.';
      end if;
    end if;
    if v_body is not null then
      insert into chat_week_posts_done (league_id, week_end) values (v_league.id, p_week)
      on conflict do nothing;
      if found then
        insert into league_messages (league_id, user_id, kind, body)
        values (v_league.id, null, 'system', v_body);
        v_posted := v_posted + 1;
      end if;
    end if;
  end loop;
  return v_posted;
end;
$function$;

-- ---------- Admin ----------

-- For admin: the latest p_limit messages (1 to 500, default 100) across all
-- leagues, newest first, each with its league's name and the author's
-- display name (null for automatic posts). A deleted message comes back
-- with deleted true and no body.
create or replace function public.admin_recent_chat(p_limit integer default 100)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', x.id,
             'league_name', x.league_name,
             'name', x.name,
             'body', x.body,
             'deleted', x.deleted,
             'created_at', x.created_at)
           order by x.id desc), '[]'::jsonb)
    from (select g.id, l.name as league_name,
                 case when g.kind = 'user' then coalesce(p.display_name, 'Trader') end as name,
                 case when g.deleted_at is null then g.body end as body,
                 g.deleted_at is not null as deleted,
                 g.created_at
          from league_messages g
          join leagues l on l.id = g.league_id
          left join profiles p on p.id = g.user_id
          order by g.id desc
          limit least(greatest(coalesce(p_limit, 100), 1), 500)) x);
end;
$function$;

-- ---------- Who can call what ----------

revoke execute on function public.chat_text_ok(text) from public, anon, authenticated;
revoke execute on function public.league_chat(bigint, bigint) from public, anon, authenticated;
revoke execute on function public.league_chat_send(bigint, text) from public, anon, authenticated;
revoke execute on function public.league_chat_delete(bigint) from public, anon, authenticated;
grant execute on function public.league_chat(bigint, bigint) to authenticated;
grant execute on function public.league_chat_send(bigint, text) to authenticated;
grant execute on function public.league_chat_delete(bigint) to authenticated;
revoke execute on function public.chat_week_posts(date) from public, anon, authenticated;
revoke execute on function public.admin_recent_chat(integer) from public, anon, authenticated;
grant execute on function public.admin_recent_chat(integer) to authenticated;
revoke execute on function public.close_matchweeks(timestamptz) from public, anon, authenticated;
grant execute on function public.close_matchweeks(timestamptz) to service_role;

-- ===================================================================
-- Weekly emails (supabase-emails-1.sql): each player's yes/no to the
-- Monday recap and Thursday preview, their last visit, the send log and
-- job runs, the facts each email is built from, unsubscribing and the
-- admin overview. handle_new_user (above) saves the sign-up answer.
-- ===================================================================

-- ---------- Tables ----------

-- Each player's answer to the weekly emails: the Monday recap and the
-- Thursday preview. No row (or answered_at null) means never asked, so no
-- emails.
create table if not exists public.email_prefs (
  user_id      uuid primary key references auth.users(id) on delete cascade,
  recap        boolean not null default false,
  preview      boolean not null default false,
  answered_at  timestamptz,
  updated_at   timestamptz not null default now()
);
alter table public.email_prefs enable row level security;

-- When the player last opened the site (at most once an hour).
alter table public.profiles add column if not exists last_seen_at timestamptz;

-- One row per email sent. week_start is the UK Monday of the send's week,
-- so a player gets each email at most once a week.
create table if not exists public.email_log (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  kind        text not null check (kind in ('recap', 'preview')),
  week_start  date not null,
  sent_at     timestamptz not null default now(),
  resend_id   text,
  unique (user_id, kind, week_start)
);
alter table public.email_log enable row level security;
-- Installs from before user_id and kind were required: a row without them
-- stops nothing being sent twice, so drop any, then require both.
delete from public.email_log where user_id is null or kind is null;
alter table public.email_log alter column user_id set not null, alter column kind set not null;

-- One row per run of the email job, shown in admin.
create table if not exists public.email_runs (
  id           bigserial primary key,
  kind         text,
  started_at   timestamptz default now(),
  finished_at  timestamptz,
  sent         int default 0,
  skipped      int default 0,
  failed       int default 0,
  notes        jsonb default '{}'
);
alter table public.email_runs enable row level security;

-- No policies: only the functions below and the email job (service role)
-- read or write these tables.
revoke all on public.email_prefs, public.email_log, public.email_runs from anon, authenticated;
revoke all on sequence public.email_log_id_seq, public.email_runs_id_seq from anon, authenticated;

-- Email settings, edited in admin. The kill switch starts off.
insert into public.site_settings (key, value)
values ('emails', '{"enabled": false, "daily_limit": 100, "reserve": 20, "news": ""}'::jsonb)
on conflict (key) do nothing;

-- ---------- Player functions ----------

-- The signed-in player's email choices; all false before they answer.
create or replace function public.my_email_prefs()
 returns jsonb
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select jsonb_build_object('recap', coalesce(e.recap, false),
                            'preview', coalesce(e.preview, false),
                            'answered', e.answered_at is not null)
  from (select 1) x
  left join email_prefs e on e.user_id = auth.uid();
$function$;

-- Save the signed-in player's email choices (from the banner or settings).
create or replace function public.set_email_prefs(p_recap boolean, p_preview boolean)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  insert into email_prefs (user_id, recap, preview, answered_at, updated_at)
  values (auth.uid(), coalesce(p_recap, false), coalesce(p_preview, false), now(), now())
  on conflict (user_id) do update
    set recap = excluded.recap, preview = excluded.preview,
        answered_at = coalesce(email_prefs.answered_at, now()), updated_at = now();
end;
$function$;

-- Record that the signed-in player opened the site, at most once an hour.
create or replace function public.touch_last_seen()
 returns void
 language sql
 volatile
 security definer
 set search_path = public
as $function$
  update profiles set last_seen_at = now()
  where id = auth.uid() and (last_seen_at is null or last_seen_at < now() - interval '1 hour');
$function$;

-- ---------- Email job functions (service role only) ----------

-- Players to send this kind of email to this week (p_week_start: the UK
-- Monday): opted in, with a confirmed email address, not yet sent it. Most
-- recent visitors first, so they get it if the daily limit runs out.
create or replace function public.email_recipients(p_kind text, p_week_start date)
 returns table(user_id uuid, email text, display_name text, last_seen_at timestamptz)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select u.id, u.email::text, p.display_name, p.last_seen_at
  from email_prefs e
  join auth.users u on u.id = e.user_id
  join profiles p on p.id = e.user_id
  where case p_kind when 'recap' then e.recap when 'preview' then e.preview else false end
    and coalesce(btrim(u.email::text), '') <> ''
    and u.email_confirmed_at is not null
    and not exists (select 1 from email_log l
                    where l.user_id = e.user_id and l.kind = p_kind and l.week_start = p_week_start)
  order by p.last_seen_at desc nulls last, u.id;
$function$;

-- A player found by email address, ignoring capitals (for test sends).
-- Only confirmed addresses.
create or replace function public.email_user_by_email(p_email text)
 returns table(user_id uuid, email text, display_name text)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select u.id, u.email::text, p.display_name
  from auth.users u
  join profiles p on p.id = u.id
  where lower(u.email::text) = lower(btrim(coalesce(p_email, '')))
    and u.email_confirmed_at is not null
  order by u.created_at, u.id
  limit 1;
$function$;

-- Everything an email says about one player, from the database. Times are
-- ISO strings in UTC; money and prices to 2 decimals, percentages to 1.
create or replace function public.email_facts(p_user uuid, p_kind text)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_today date := (now() at time zone 'Europe/London')::date;
  v_until timestamptz;
  v_profile profiles;
  v_week matchweeks;
  v_holdings jsonb;
  v_fixtures jsonb;
  v_leagues jsonb;
  v_ach jsonb;
  v_from timestamptz;
  v_to timestamptz;
  v_sunday date;
begin
  if p_kind is null or p_kind not in ('recap', 'preview') then raise exception 'Unknown email kind'; end if;
  select * into v_profile from profiles where id = p_user;
  if not found then return null; end if;
  -- Fixtures: the next 7 days for the recap; to the coming Sunday 23:59 UK
  -- for the preview.
  v_until := case when p_kind = 'recap' then now() + interval '7 days'
                  else ((v_today + (7 - extract(isodow from v_today)::integer) % 7 + 1) + time '00:00')
                       at time zone 'Europe/London' end;
  -- The latest closed matchweek (scored or void) of the current season,
  -- if it ended in the last 7 days: an older one is stale news.
  select * into v_week from matchweeks
  where season_start = season_start() and week_end >= v_today - 7
  order by week_end desc limit 1;

  select coalesce(jsonb_agg(jsonb_build_object(
           'team', t.name, 'league', t.league, 'shares', h.shares,
           'price', round(t.price, 2), 'price_week_ago', round(w.price, 2),
           'chg_week_pct', case when w.price = 0 then 0 else round((t.price / w.price - 1) * 100, 1) end,
           'closed', t.closed)
         order by h.shares * t.price desc, t.name), '[]'::jsonb)
  into v_holdings
  from holdings h
  join teams t on t.id = h.team_id
  cross join lateral (
    select coalesce((select ph.price from price_history ph
                     where ph.team_id = t.id and ph.changed_at <= now() - interval '7 days'
                     order by ph.changed_at desc limit 1), t.price) as price) w
  where h.user_id = p_user and h.shares > 0;

  select coalesce(jsonb_agg(jsonb_build_object(
           'team', t.name,
           'opponent', case when f.home_team_id is not distinct from t.id then f.away_team_name else f.home_team_name end,
           'home', f.home_team_id is not distinct from t.id,
           'kickoff', to_char(f.kickoff at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
           'competition', f.competition,
           'match_id', f.source_match_id)
         order by f.kickoff, t.name), '[]'::jsonb)
  into v_fixtures
  from holdings h
  join teams t on t.id = h.team_id
  join fixtures f on f.home_team_id = t.id or f.away_team_id = t.id
  where h.user_id = p_user and h.shares > 0
    and f.kickoff >= now() and f.kickoff < v_until
    and coalesce(f.feed_status, '') not in ('POSTPONED', 'CANCELLED', 'SUSPENDED');

  -- The player's current leagues. With a closed week this season: their
  -- rank and score that week among current members, the members just above
  -- and below, and Player of the week (ties share it).
  select coalesce(jsonb_agg(
           jsonb_build_object('name', l.name, 'members', mc.n)
           || case when v_week.week_end is null then '{}'::jsonb else jsonb_build_object(
                'week_end', to_char(v_week.week_end, 'YYYY-MM-DD'),
                'void', v_week.status = 'void',
                'my_rank', s.my_rank, 'my_pct', s.my_pct,
                'above', s.above, 'below', s.below, 'potw', s.potw) end
         order by m.joined_at, m.id), '[]'::jsonb)
  into v_leagues
  from league_members m
  join leagues l on l.id = m.league_id
  cross join lateral (select count(*)::integer as n from league_members c
                      where c.league_id = l.id and c.left_at is null) mc
  cross join lateral (
    with r as (
      select sc.user_id, coalesce(p.display_name, 'Trader') as name, sc.pct,
             rank() over (order by sc.pct desc) as rk,
             row_number() over (order by sc.pct desc, coalesce(p.display_name, 'Trader'), sc.user_id) as rn
      from league_members c
      join player_week_scores sc on sc.user_id = c.user_id and sc.week_end = v_week.week_end
      left join profiles p on p.id = c.user_id
      where c.league_id = l.id and c.left_at is null
    ), me as (select * from r where r.user_id = p_user)
    select (select me.rk::integer from me) as my_rank,
           (select round(me.pct, 1) from me) as my_pct,
           (select jsonb_build_object('name', r.name, 'pct', round(r.pct, 1)) from r, me where r.rn = me.rn - 1) as above,
           (select jsonb_build_object('name', r.name, 'pct', round(r.pct, 1)) from r, me where r.rn = me.rn + 1) as below,
           coalesce((select jsonb_agg(r.name order by r.name) from r where r.rk = 1), '[]'::jsonb) as potw
  ) s
  where m.user_id = p_user and m.left_at is null;

  -- The recap's achievements box: last week is the UK Monday-to-Sunday
  -- week before the current one. Only where achievements are installed
  -- (dynamic SQL, so this compiles and runs without those tables), and
  -- left out when there is nothing to show: no badges, no weekly challenge
  -- done and no coins (draws alone don't count).
  if p_kind = 'recap' and to_regclass('public.achievements_earned') is not null then
    v_sunday := v_today - extract(isodow from v_today)::integer;
    v_to := ((v_sunday + 1) + time '00:00') at time zone 'Europe/London';
    v_from := ((v_sunday - 6) + time '00:00') at time zone 'Europe/London';
    execute $q$
      select case when jsonb_array_length(x.badges) = 0 and x.weekly_done = 0 and x.coins = 0 then null
                  else jsonb_build_object('badges', x.badges, 'weekly_done', x.weekly_done,
                                          'weekly_of', x.weekly_of, 'coins', x.coins) end
      from (select
        (select coalesce(jsonb_agg(jsonb_build_object(
                  'title', case when a.kind = 'start' then 'Getting started: ' || a.title else a.title end,
                  'reward', e.reward) order by e.earned_at, a.sort), '[]'::jsonb)
         from achievements_earned e join achievements a on a.code = e.code
         where e.user_id = $1 and a.kind in ('start', 'milestone')
           and e.earned_at >= $2 and e.earned_at < $3) as badges,
        (select count(*)::integer from achievement_week_draws d
         where d.user_id = $1 and d.week_end = $4
           and exists (select 1 from achievements_earned e
                       where e.user_id = $1 and e.code = d.code
                         and e.period_key = 'W' || to_char($4, 'YYYY-MM-DD'))) as weekly_done,
        (select count(*)::integer from achievement_week_draws d
         where d.user_id = $1 and d.week_end = $4) as weekly_of,
        (select coalesce(sum(e.reward), 0)::integer from achievements_earned e
         where e.user_id = $1 and e.earned_at >= $2 and e.earned_at < $3) as coins) x
    $q$ into v_ach using p_user, v_from, v_to, v_sunday;
  end if;

  return jsonb_build_object(
    'display_name', v_profile.display_name,
    'last_seen_at', to_char(v_profile.last_seen_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'value_now', round(coalesce(player_value(p_user), 0), 2),
    'holdings', v_holdings,
    'fixtures', v_fixtures,
    'leagues', v_leagues,
    'kickabout_won_today', (select count(*)::integer from game_plays
                            where user_id = p_user and day = kickabout_day() and won),
    'best_value_before', coalesce((select round(max(value), 2) from portfolio_snapshots
                                   where user_id = p_user and day < v_today - 7), 2000))
    || case when v_ach is null then '{}'::jsonb else jsonb_build_object('achievements', v_ach) end;
end;
$function$;

-- Record a sent email. False (no error) if it was already recorded.
create or replace function public.email_log_sent(p_user uuid, p_kind text, p_week_start date, p_resend_id text)
 returns boolean
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  insert into email_log (user_id, kind, week_start, resend_id)
  values (p_user, p_kind, p_week_start, p_resend_id)
  on conflict (user_id, kind, week_start) do nothing;
  return found;
end;
$function$;

-- How many of these emails went out today (UK date).
create or replace function public.email_sent_today()
 returns integer
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select count(*)::integer from email_log
  where (sent_at at time zone 'Europe/London')::date = (now() at time zone 'Europe/London')::date;
$function$;

-- Turn off one email ('recap' or 'preview') or both ('all') for a player,
-- from an unsubscribe link. Counts as an answer. Does nothing for a
-- deleted account.
create or replace function public.email_unsubscribe(p_user uuid, p_kind text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if p_kind is null or p_kind not in ('recap', 'preview', 'all') then raise exception 'Unknown email kind'; end if;
  if not exists (select 1 from auth.users where id = p_user) then return; end if;
  insert into email_prefs (user_id, recap, preview, answered_at, updated_at)
  values (p_user, false, false, now(), now())
  on conflict (user_id) do update
    set recap = case when p_kind in ('recap', 'all') then false else email_prefs.recap end,
        preview = case when p_kind in ('preview', 'all') then false else email_prefs.preview end,
        answered_at = coalesce(email_prefs.answered_at, now()),
        updated_at = now();
end;
$function$;

-- ---------- Admin ----------

-- Counts for the admin Emails section and the last 10 runs, newest first.
create or replace function public.admin_email_overview()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
begin
  if not is_admin() then raise exception 'Not authorized'; end if;
  return jsonb_build_object(
    'recap_yes', (select count(*)::integer from email_prefs where recap),
    'preview_yes', (select count(*)::integer from email_prefs where preview),
    'answered', (select count(*)::integer from email_prefs where answered_at is not null),
    'players', (select count(*)::integer from profiles),
    'sent_today', email_sent_today(),
    'runs', coalesce((select jsonb_agg(to_jsonb(r) order by r.started_at desc, r.id desc)
                      from (select * from email_runs order by started_at desc, id desc limit 10) r),
                     '[]'::jsonb));
end;
$function$;

-- ---------- Who can call what ----------

revoke execute on function public.my_email_prefs() from public, anon, authenticated;
revoke execute on function public.set_email_prefs(boolean, boolean) from public, anon, authenticated;
revoke execute on function public.touch_last_seen() from public, anon, authenticated;
revoke execute on function public.admin_email_overview() from public, anon, authenticated;
grant execute on function public.my_email_prefs() to authenticated;
grant execute on function public.set_email_prefs(boolean, boolean) to authenticated;
grant execute on function public.touch_last_seen() to authenticated;
grant execute on function public.admin_email_overview() to authenticated;

revoke execute on function public.email_recipients(text, date) from public, anon, authenticated;
revoke execute on function public.email_user_by_email(text) from public, anon, authenticated;
revoke execute on function public.email_facts(uuid, text) from public, anon, authenticated;
revoke execute on function public.email_log_sent(uuid, text, date, text) from public, anon, authenticated;
revoke execute on function public.email_sent_today() from public, anon, authenticated;
revoke execute on function public.email_unsubscribe(uuid, text) from public, anon, authenticated;
grant execute on function public.email_recipients(text, date) to service_role;
grant execute on function public.email_user_by_email(text) to service_role;
grant execute on function public.email_facts(uuid, text) to service_role;
grant execute on function public.email_log_sent(uuid, text, date, text) to service_role;
grant execute on function public.email_sent_today() to service_role;
grant execute on function public.email_unsubscribe(uuid, text) to service_role;

-- =====================================================================
-- Visitor stats (supabase-stats-1.sql)
-- =====================================================================

-- ---------- Visitor stats ----------

-- One row per visit. country: a 2-letter code worked out from the visitor's
-- time zone, or null when it couldn't be told. user_id: the player, when
-- signed in; signed-out visitors are never identified.
create table if not exists public.site_visits (
  id       bigserial primary key,
  at       timestamptz not null default now(),
  day      date not null,
  country  text,
  user_id  uuid references auth.users(id) on delete cascade
);
create index if not exists site_visits_day on public.site_visits (day);
create index if not exists site_visits_user_at on public.site_visits (user_id, at);
alter table public.site_visits enable row level security;
revoke all on public.site_visits from anon, authenticated;
revoke all on sequence public.site_visits_id_seq from anon, authenticated;

-- Record a visit. Ignored for admin and hidden accounts; a signed-in player
-- counts at most once per 30 minutes; anonymous visits stop counting past
-- 300 a minute (a script hammering the site). Returns the new row's id (null
-- when nothing was stored), so a tab that signs in can link its visit.
drop function if exists public.log_visit(text);
create or replace function public.log_visit(p_country text)
 returns bigint
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_id bigint;
begin
  if is_admin() then
    return null;
  end if;
  if v_user is not null then
    if exists (select 1 from profiles where id = v_user and hidden_from_leaderboard) then
      return null;
    end if;
    if exists (select 1 from site_visits where user_id = v_user and at > now() - interval '30 minutes') then
      return null;
    end if;
  end if;
  if v_user is null and (select count(*) from site_visits
                         where user_id is null and at > now() - interval '1 minute') >= 300 then
    return null;
  end if;
  insert into site_visits (day, country, user_id)
  values ((now() at time zone 'Europe/London')::date,
          case when p_country ~ '^[A-Z]{2}$' then p_country end,
          v_user)
  returning id into v_id;
  return v_id;
end;
$function$;

-- A tab that was counted signed out and then signs in: the visit becomes the
-- player's instead of counting twice. Only an anonymous row from the last
-- 30 minutes, and only if the player hasn't a visit of their own since.
create or replace function public.link_visit(p_id bigint)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or is_admin()
     or exists (select 1 from profiles where id = v_user and hidden_from_leaderboard) then
    return;
  end if;
  if exists (select 1 from site_visits where user_id = v_user and at > now() - interval '30 minutes') then
    return;
  end if;
  update site_visits set user_id = v_user
  where id = p_id and user_id is null and at > now() - interval '30 minutes';
end;
$function$;

-- Everything the admin Stats tab shows: totals for today, 7 and 30 days,
-- the last 30 days one by one, countries and players (last 30 days).
-- Regular: active on 3+ of the last 7 days. Drifting: no visit for 7+ days.
create or replace function public.admin_visitor_stats()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_today date := (now() at time zone 'Europe/London')::date;
begin
  if not is_admin() then
    raise exception 'Not authorized';
  end if;
  return jsonb_build_object(
    'totals', (
      select jsonb_object_agg(k, jsonb_build_object('visits', visits, 'players', players))
      from (
        select k,
               (select count(*) from site_visits where day > v_today - n) as visits,
               (select count(distinct user_id) from site_visits where day > v_today - n) as players
        from (values ('today', 1), ('d7', 7), ('d30', 30)) w(k, n)
      ) t
    ),
    'daily', (
      select jsonb_agg(jsonb_build_object('day', day, 'visits', visits, 'players', players) order by day)
      from (
        select g::date as day, count(v.id) as visits, count(distinct v.user_id) as players
        from generate_series(v_today - 29, v_today, interval '1 day') g
        left join site_visits v on v.day = g::date
        group by g::date
      ) d
    ),
    'countries', coalesce((
      select jsonb_agg(jsonb_build_object('country', country, 'visits', visits) order by visits desc, country)
      from (select country, count(*) as visits from site_visits where day > v_today - 30 group by country) c
    ), '[]'::jsonb),
    'players', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.display_name, 'last_visit', s.last_visit,
                                          'days_7', s.days_7, 'days_30', s.days_30,
                                          'tag', case when s.days_7 >= 3 then 'regular'
                                                      when s.last_visit < now() - interval '7 days' then 'drifting' end)
                       order by s.days_30 desc, s.last_visit desc)
      from (
        select user_id, max(at) as last_visit,
               count(distinct day) filter (where day > v_today - 7) as days_7,
               count(distinct day) as days_30
        from site_visits
        where user_id is not null and day > v_today - 30
        group by user_id
      ) s
      join profiles p on p.id = s.user_id
    ), '[]'::jsonb)
  );
end;
$function$;

revoke execute on function public.log_visit(text) from public, anon, authenticated;
revoke execute on function public.admin_visitor_stats() from public, anon, authenticated;
revoke execute on function public.link_visit(bigint) from public, anon, authenticated;
grant execute on function public.log_visit(text) to anon, authenticated;
grant execute on function public.admin_visitor_stats() to authenticated;
grant execute on function public.link_visit(bigint) to authenticated;

-- =====================================================================
-- Practice games (supabase-practice-1.sql)
-- =====================================================================
--
-- Pretend-coin mini-seasons are played in the browser; the database only
-- counts games started per UK week (free 1, pro 5, ultimate 10).

create table if not exists public.practice_games (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  started_at  timestamptz not null default now()
);
create index if not exists practice_games_user_started on public.practice_games (user_id, started_at);
alter table public.practice_games enable row level security;
revoke all on public.practice_games from anon, authenticated;
revoke all on sequence public.practice_games_id_seq from anon, authenticated;

-- Games per UK week for a plan.
create or replace function public.practice_limit(p_tier text)
 returns integer
 language sql
 immutable
 set search_path = public
as $function$
  select case p_tier when 'ultimate' then 10 when 'pro' then 5 else 1 end;
$function$;

-- The signed-in player's practice allowance this UK week.
create or replace function public.my_practice()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_week_start timestamptz;
  v_limit integer;
  v_used integer;
begin
  if v_user is null then
    raise exception 'Sign in required';
  end if;
  v_week_start := date_trunc('week', now() at time zone 'Europe/London') at time zone 'Europe/London';
  v_limit := practice_limit(user_tier(v_user));
  select count(*) into v_used from practice_games
  where user_id = v_user and started_at >= v_week_start;
  return jsonb_build_object(
    'limit', v_limit,
    'used', v_used,
    'left', greatest(v_limit - v_used, 0),
    'resets', to_char((date_trunc('week', now() at time zone 'Europe/London') + interval '7 days')::date, 'YYYY-MM-DD')
  );
end;
$function$;

-- Record the start of a practice game if the player has one left this week.
create or replace function public.start_practice()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_week_start timestamptz;
  v_limit integer;
  v_used integer;
begin
  if v_user is null then
    raise exception 'Sign in required';
  end if;
  -- The player's lock: two starts at once take turns.
  perform 1 from profiles where id = v_user for update;
  v_week_start := date_trunc('week', now() at time zone 'Europe/London') at time zone 'Europe/London';
  v_limit := practice_limit(user_tier(v_user));
  select count(*) into v_used from practice_games
  where user_id = v_user and started_at >= v_week_start;
  if v_used >= v_limit then
    return jsonb_build_object(
      'ok', false,
      'left', 0,
      'resets', to_char((date_trunc('week', now() at time zone 'Europe/London') + interval '7 days')::date, 'YYYY-MM-DD')
    );
  end if;
  insert into practice_games (user_id) values (v_user);
  return jsonb_build_object('ok', true, 'left', v_limit - v_used - 1);
end;
$function$;

revoke execute on function public.practice_limit(text) from public, anon, authenticated;
revoke execute on function public.my_practice() from public, anon;
revoke execute on function public.start_practice() from public, anon;
grant execute on function public.my_practice() to authenticated;
grant execute on function public.start_practice() to authenticated;

-- =====================================================================
-- Achievements, part 1 (supabase-achievements-1.sql)
-- =====================================================================

-- ---------- The catalogue ----------

-- kind: weekly (with a tier), monthly, season, start (getting-started
-- badge), milestone (one row per level of a ladder; target = the level) or
-- trophy (given at the season reset, 0 coins).
-- needs_season: left out of draws until season_start() is set; the
-- week-score codes and the monthly H2H and Player of the week codes wait
-- longer, until the period holds a matchweek (see ach_draw_week and
-- ach_draw_month).
-- needs_h2h: left out of a player's weekly draw unless they're in an H2H
-- league with at least 3 members; needs_league likewise unless they're in a
-- league of any type with at least 4 (the fewest a top 3 counts in). The
-- player's stint and the members counted must be open and have started
-- before that week's Monday 00:00 (UK), as for league scoring and H2H
-- pairings.
create table if not exists public.achievements (
  code          text primary key,
  kind          text not null check (kind in ('weekly', 'monthly', 'season', 'start', 'milestone', 'trophy')),
  ladder        text,
  tier          text check (tier in ('easy', 'medium', 'hard')),
  title         text not null,
  description   text not null,
  target        integer not null default 1,
  reward        integer not null,
  needs_season  boolean not null default false,
  needs_h2h     boolean not null default false,
  needs_league  boolean not null default false,
  sort          integer not null,
  check ((kind = 'weekly') = (tier is not null)),
  check ((kind = 'milestone') = (ladder is not null))
);
-- For databases that loaded an earlier draft without it.
alter table public.achievements add column if not exists needs_league boolean not null default false;
alter table public.achievements enable row level security;
revoke all on public.achievements from anon, authenticated;
grant select on public.achievements to anon, authenticated;
drop policy if exists "achievements are publicly readable" on public.achievements;
create policy "achievements are publicly readable" on public.achievements
  for select using (true);

insert into public.achievements (code, kind, ladder, tier, title, description, target, reward, needs_season, needs_h2h, needs_league, sort) values
  -- Weekly, easy (10).
  ('w_trades_3',       'weekly', null, 'easy',   'Busy week',        'Make 3 trades this week',                                     3, 10, false, false, false, 101),
  ('w_kick_3',         'weekly', null, 'easy',   'Kickabout regular', 'Play Kickabout on 3 days this week',                         3, 10, false, false, false, 102),
  ('w_visit_4',        'weekly', null, 'easy',   'Regular visitor',  'Visit PitchMarket on 4 different days this week',             4, 10, false, false, false, 103),
  ('w_leagues_2',      'weekly', null, 'easy',   'Spread out',       'Trade clubs from 2 different leagues this week',              2, 10, false, false, false, 104),
  ('w_practice',       'weekly', null, 'easy',   'Practice makes perfect', 'Play a practice game this week',                        1, 10, false, false, false, 105),
  ('w_watch_2',        'weekly', null, 'easy',   'Scouting',         'Add 2 clubs to your watchlist this week',                     2, 10, false, false, false, 106),
  -- Weekly, medium (20).
  ('w_kick_win_3',     'weekly', null, 'medium', 'On form',          'Win Kickabout on 3 days this week',                           3, 20, false, false, false, 111),
  ('w_levels',         'weekly', null, 'medium', 'Planned trade',    'Place a trade with levels (a target and a stop) this week',   1, 20, false, false, false, 112),
  ('w_trades_8',       'weekly', null, 'medium', 'Market mover',     'Make 8 trades this week',                                     8, 20, false, false, false, 113),
  ('w_hold_5',         'weekly', null, 'medium', 'Squad depth',      'Hold 5 different clubs at once',                              5, 20, false, false, false, 114),
  ('w_sell_profit',    'weekly', null, 'medium', 'Sold high',        'Sell a club for more than you paid',                          1, 20, false, false, false, 115),
  ('w_beat_avg',       'weekly', null, 'medium', 'Above average',    'Beat the average week score of all players',                  1, 20, true,  false, false, 116),
  -- Weekly, hard (35).
  ('w_kick_7',         'weekly', null, 'hard',   'Every single day', 'Play Kickabout every day this week',                          7, 35, false, false, false, 121),
  ('w_hit_target',     'weekly', null, 'hard',   'Bang on target',   'Hit the target on a trade with levels',                       1, 35, false, false, false, 122),
  ('w_called_it',      'weekly', null, 'hard',   'Called it',        'Close an Under bet in profit',                                1, 35, false, false, false, 123),
  ('w_up_3',           'weekly', null, 'hard',   'Good week',        'Finish the week up 3% or more',                               1, 35, true,  false, false, 124),
  ('w_h2h_win',        'weekly', null, 'hard',   'Head to head',     'Win your H2H match this week',                                1, 35, true,  true, false,  125),
  ('w_top3',           'weekly', null, 'hard',   'Podium',           'Get a top 3 week score in one of your leagues',               1, 35, true,  false, true, 126),
  -- Monthly (50).
  ('m_up_5',           'monthly', null, null, 'Strong month',      'Finish the month up 5% or more',                               1, 50, true,  false, false, 201),
  ('m_trades_25',      'monthly', null, null, 'Trader of the month', 'Make 25 trades this month',                                  25, 50, false, false, false, 202),
  ('m_kick_20',        'monthly', null, null, 'Kickabout devotee', 'Play Kickabout on 20 days this month',                         20, 50, false, false, false, 203),
  ('m_targets_3',      'monthly', null, null, 'Sharpshooter',      'Hit 3 targets on trades with levels this month',               3, 50, false, false, false, 204),
  ('m_h2h_3',          'monthly', null, null, 'H2H hat-trick',     'Win 3 H2H matches this month',                                 3, 50, true,  false, false, 205),
  ('m_potw',           'monthly', null, null, 'Star player',       'Be Player of the week in any league this month',               1, 50, true,  false, false, 206),
  ('m_called_it_3',    'monthly', null, null, 'Called it three times', 'Close 3 Under bets in profit this month',                  3, 50, false, false, false, 207),
  ('m_leagues_5',      'monthly', null, null, 'Globetrotter',      'Trade clubs from 5 different leagues this month',              5, 50, false, false, false, 208),
  -- Season.
  ('s_double_up',      'season', null, null, 'Double up',          'Reach a total value of 4,000 coins this season',               1, 250, true, false, false, 301),
  ('s_all_leagues',    'season', null, null, 'Around the world',   'Trade clubs from all 9 club leagues this season',              9, 100, true, false, false, 302),
  ('s_kick_streak_30', 'season', null, null, 'Kickabout marathon', 'Play Kickabout 30 days in a row this season',                 30, 150, true, false, false, 303),
  ('s_targets_10',     'season', null, null, 'Marksman',           'Hit 10 targets on trades with levels this season',            10, 150, true, false, false, 304),
  ('s_h2h_10',         'season', null, null, 'H2H champion',       'Win 10 H2H matches this season',                              10, 150, true, false, false, 305),
  ('s_potw_3',         'season', null, null, 'Player of the season', 'Be Player of the week 3 times this season',                  3, 150, true, false, false, 306),
  -- Getting started (10 each).
  ('b_first_trade',    'start', null, null, 'First trade',          'Make your first trade',                                       1, 10, false, false, false, 401),
  ('b_first_kickabout','start', null, null, 'First Kickabout',      'Finish your first Kickabout game',                            1, 10, false, false, false, 402),
  ('b_first_levels',   'start', null, null, 'First trade with levels', 'Place your first trade with a target and a stop',          1, 10, false, false, false, 403),
  ('b_first_practice', 'start', null, null, 'First practice game',  'Start your first practice game',                              1, 10, false, false, false, 404),
  ('b_join_league',    'start', null, null, 'League player',        'Join a league',                                               1, 10, false, false, false, 405),
  ('b_join_h2h',       'start', null, null, 'Head-to-head player',  'Join an H2H league',                                          1, 10, false, false, false, 406),
  ('b_watchlist',      'start', null, null, 'Watching',             'Add a club to your watchlist',                                1, 10, false, false, false, 407),
  -- Milestones: each level is its own badge.
  ('ms_login_streak_7',   'milestone', 'login_streak', null, 'Login streak: 7 days',   'Visit the site 7 days in a row',            7,  20, false, false, false, 501),
  ('ms_login_streak_30',  'milestone', 'login_streak', null, 'Login streak: 30 days',  'Visit the site 30 days in a row',          30,  50, false, false, false, 502),
  ('ms_login_streak_100', 'milestone', 'login_streak', null, 'Login streak: 100 days', 'Visit the site 100 days in a row',        100, 100, false, false, false, 503),
  ('ms_login_streak_365', 'milestone', 'login_streak', null, 'Login streak: 365 days', 'Visit the site 365 days in a row',        365, 200, false, false, false, 504),
  ('ms_net_worth_10k',    'milestone', 'net_worth', null, 'Net worth: 10,000',         'Reach a total value of 10,000 coins',    10000,  50, false, false, false, 511),
  ('ms_net_worth_100k',   'milestone', 'net_worth', null, 'Net worth: 100,000',        'Reach a total value of 100,000 coins',  100000, 100, false, false, false, 512),
  ('ms_net_worth_1m',     'milestone', 'net_worth', null, 'Net worth: 1,000,000',      'Reach a total value of 1,000,000 coins', 1000000, 250, false, false, false, 513),
  ('ms_trades_10',        'milestone', 'trades', null, 'Trades: 10',                   'Make 10 trades in a season',              10,  20, false, false, false, 521),
  ('ms_trades_100',       'milestone', 'trades', null, 'Trades: 100',                  'Make 100 trades in a season',            100,  50, false, false, false, 522),
  ('ms_trades_1000',      'milestone', 'trades', null, 'Trades: 1,000',                'Make 1,000 trades in a season',         1000, 100, false, false, false, 523),
  ('ms_kick_wins_10',     'milestone', 'kick_wins', null, 'Kickabout wins: 10',        'Win Kickabout on 10 days',                10,  20, false, false, false, 531),
  ('ms_kick_wins_50',     'milestone', 'kick_wins', null, 'Kickabout wins: 50',        'Win Kickabout on 50 days',                50,  50, false, false, false, 532),
  ('ms_kick_wins_250',    'milestone', 'kick_wins', null, 'Kickabout wins: 250',       'Win Kickabout on 250 days',              250, 100, false, false, false, 533),
  ('ms_kick_streak_7',    'milestone', 'kick_streak', null, 'Kickabout streak: 7 days',   'Play Kickabout 7 days in a row',        7,  20, false, false, false, 541),
  ('ms_kick_streak_30',   'milestone', 'kick_streak', null, 'Kickabout streak: 30 days',  'Play Kickabout 30 days in a row',      30,  50, false, false, false, 542),
  ('ms_kick_streak_100',  'milestone', 'kick_streak', null, 'Kickabout streak: 100 days', 'Play Kickabout 100 days in a row',    100, 100, false, false, false, 543),
  ('ms_targets_1',        'milestone', 'targets', null, 'Targets hit: 1',              'Hit a target on a trade with levels in a season',   1,  20, false, false, false, 551),
  ('ms_targets_10',       'milestone', 'targets', null, 'Targets hit: 10',             'Hit 10 targets on trades with levels in a season', 10,  50, false, false, false, 552),
  ('ms_targets_50',       'milestone', 'targets', null, 'Targets hit: 50',             'Hit 50 targets on trades with levels in a season', 50, 100, false, false, false, 553),
  ('ms_called_it_1',      'milestone', 'called_it', null, 'Called it: 1',              'Close an Under bet in profit in a season',          1,  20, false, false, false, 561),
  ('ms_called_it_10',     'milestone', 'called_it', null, 'Called it: 10',             'Close 10 Under bets in profit in a season',        10,  50, false, false, false, 562),
  ('ms_called_it_50',     'milestone', 'called_it', null, 'Called it: 50',             'Close 50 Under bets in profit in a season',        50, 100, false, false, false, 563),
  ('ms_h2h_wins_1',       'milestone', 'h2h_wins', null, 'H2H wins: 1',                'Win an H2H match',                         1,  20, false, false, false, 571),
  ('ms_h2h_wins_10',      'milestone', 'h2h_wins', null, 'H2H wins: 10',               'Win 10 H2H matches',                      10,  50, false, false, false, 572),
  ('ms_h2h_wins_50',      'milestone', 'h2h_wins', null, 'H2H wins: 50',               'Win 50 H2H matches',                      50, 100, false, false, false, 573),
  ('ms_potw_1',           'milestone', 'potw', null, 'Player of the week: 1',          'Be Player of the week in a league',        1,  30, false, false, false, 581),
  ('ms_potw_5',           'milestone', 'potw', null, 'Player of the week: 5',          'Be Player of the week 5 times',            5,  75, false, false, false, 582),
  ('ms_potw_20',          'milestone', 'potw', null, 'Player of the week: 20',         'Be Player of the week 20 times',          20, 150, false, false, false, 583),
  -- Season trophies, given at the season reset (no coins: balances reset).
  ('t_top10',          'trophy', null, null, 'Top 10',             'Finish a season in the overall top 10',                        1, 0, false, false, false, 601),
  ('t_league',         'trophy', null, null, 'League winner',      'Finish a season top of a private league',                      1, 0, false, false, false, 602),
  ('t_h2h',            'trophy', null, null, 'H2H league winner',  'Finish a season top of an H2H league',                          1, 0, false, false, false, 603)
on conflict (code) do update set
  kind = excluded.kind, ladder = excluded.ladder, tier = excluded.tier,
  title = excluded.title, description = excluded.description,
  target = excluded.target, reward = excluded.reward,
  needs_season = excluded.needs_season, needs_h2h = excluded.needs_h2h,
  needs_league = excluded.needs_league,
  sort = excluded.sort;

-- ---------- What players have earned ----------

-- period_key: 'W' || week_end, 'M' || 'YYYY-MM', 'S' || season start,
-- 'B' for a badge, 'T' || season start for a trophy. The unique key is
-- what stops a second payment.
create table if not exists public.achievements_earned (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  code        text not null references public.achievements(code),
  period_key  text not null,
  reward      integer not null,
  earned_at   timestamptz not null default now(),
  unique (user_id, code, period_key)
);
alter table public.achievements_earned enable row level security;
revoke all on public.achievements_earned from anon, authenticated;
revoke all on sequence public.achievements_earned_id_seq from anon, authenticated;
grant select on public.achievements_earned to authenticated;
drop policy if exists "players read own achievements" on public.achievements_earned;
create policy "players read own achievements" on public.achievements_earned
  for select using ((select auth.uid()) = user_id);

-- ---------- The draws ----------

-- Each player's weekly set: one easy, one medium and one hard code.
create table if not exists public.achievement_week_draws (
  user_id   uuid not null references auth.users(id) on delete cascade,
  week_end  date not null,
  code      text not null references public.achievements(code),
  primary key (user_id, week_end, code)
);
alter table public.achievement_week_draws enable row level security;
revoke all on public.achievement_week_draws from anon, authenticated;

-- The month's 3 codes, the same for everyone.
create table if not exists public.achievement_month_draws (
  month  text not null,
  code   text not null references public.achievements(code),
  primary key (month, code)
);
alter table public.achievement_month_draws enable row level security;
revoke all on public.achievement_month_draws from anon, authenticated;

-- ---------- Launch time ----------

-- Set the first time this file runs; a re-run leaves it alone.
insert into public.site_settings (key, value)
values ('achievements_launch', to_jsonb(now()))
on conflict (key) do nothing;

-- When achievements went live. Nothing done before it counts. If the row
-- is missing, now (so nothing is backdated).
create or replace function public.achievements_launch()
 returns timestamptz
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select coalesce(
    (select (value #>> '{}')::timestamptz from site_settings where key = 'achievements_launch'),
    now());
$function$;

-- ---------- UK periods ----------

-- The Sunday (UK time) that ends the Monday-to-Sunday week holding p_at.
create or replace function public.ach_week_end(p_at timestamptz)
 returns date
 language sql
 stable
 set search_path = public
as $function$
  select d + (7 - extract(isodow from d)::int)
  from (select (p_at at time zone 'Europe/London')::date as d) x;
$function$;

-- The UK month holding p_at, as 'YYYY-MM'.
create or replace function public.ach_month(p_at timestamptz)
 returns text
 language sql
 stable
 set search_path = public
as $function$
  select to_char(p_at at time zone 'Europe/London', 'YYYY-MM');
$function$;

-- ---------- Drawing ----------

-- The Sunday that ends the season's first matchweek: the first Sunday at
-- least 7 days after the season start's UK date, the same rule as
-- close_matchweeks (no week before it is ever scored or H2H-paired). Null
-- before a season.
create or replace function public.ach_first_matchweek()
 returns date
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select d + (7 - extract(isodow from d)::integer) % 7
  from (select (season_start() at time zone 'Europe/London')::date + 7 as d) x;
$function$;

-- Draws a player's weekly set once: one random code per tier. Left out:
--   * the week-score codes (the weekly needs_season ones) unless the week
--     is the season's first matchweek or later, so a week that is never
--     scored (before a season, the reset week, or before a recorded start)
--     never offers them;
--   * w_h2h_win unless the player is in an H2H league with 3 or more
--     members (past-self wins count only there; see ach_count);
--   * w_top3 unless the player is in a league with 4 or more members (a
--     top 3 counts only there);
--   * w_visit_4 for hidden and admin accounts, whose visits aren't logged.
-- Leagues and members count from a stint that's open and began before the
-- week's Monday 00:00 UK. A code from the previous week is only drawn when
-- its tier has nothing else. Once drawn, the set never changes. The
-- advisory lock makes two calls at once take turns; it's only taken when
-- the set isn't there yet, so a check that finds it drawn never waits on
-- (or holds) the lock.
create or replace function public.ach_draw_week(p_user uuid, p_week_end date)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_scored boolean;
  v_h2h boolean;
  v_league boolean;
  v_visits boolean;
  v_monday timestamptz;
  v_n integer;
begin
  if p_week_end is null or extract(isodow from p_week_end) <> 7 then
    raise exception 'Weekly draw needs a Sunday, got %', p_week_end;
  end if;
  if exists (select 1 from achievement_week_draws where user_id = p_user and week_end = p_week_end) then
    return;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ach-week:' || p_user::text || ':' || p_week_end::text, 0));
  if exists (select 1 from achievement_week_draws where user_id = p_user and week_end = p_week_end) then
    return;
  end if;
  v_scored := coalesce(p_week_end >= ach_first_matchweek(), false);
  -- Leagues count from a stint that's open and began before the week's
  -- Monday 00:00 (UK), as for league scoring and H2H pairings.
  v_monday := ((p_week_end - 6) + time '00:00') at time zone 'Europe/London';
  v_league := exists (
    select 1 from league_members m
    where m.user_id = p_user and m.left_at is null and m.joined_at < v_monday
      and (select count(*) from league_members o
           where o.league_id = m.league_id and o.left_at is null and o.joined_at < v_monday) >= 4);
  v_h2h := exists (
    select 1 from league_members m join leagues l on l.id = m.league_id
    where m.user_id = p_user and l.type = 'h2h' and m.left_at is null and m.joined_at < v_monday
      and (select count(*) from league_members o
           where o.league_id = m.league_id and o.left_at is null and o.joined_at < v_monday) >= 3);
  -- log_visit records nothing for hidden and admin accounts.
  v_visits := not exists (select 1 from profiles where id = p_user and hidden_from_leaderboard)
              and not exists (select 1 from auth.users where id = p_user and email = 'pitchmarketadmin@gmail.com');

  insert into achievement_week_draws (user_id, week_end, code)
  select p_user, p_week_end, c.code
  from (
    select a.code,
           row_number() over (partition by a.tier order by (p.code is not null), random()) as rn
    from achievements a
    left join achievement_week_draws p
      on p.user_id = p_user and p.week_end = p_week_end - 7 and p.code = a.code
    where a.kind = 'weekly'
      and (v_scored or not a.needs_season)
      and (v_h2h or not a.needs_h2h)
      and (v_league or not a.needs_league)
      and (v_visits or a.code <> 'w_visit_4')
  ) c
  where c.rn = 1;

  get diagnostics v_n = row_count;
  if v_n <> 3 then
    raise exception 'Weekly draw needs one code per tier, got %', v_n;
  end if;
end;
$function$;

-- Draws the month's 3 codes once, the same for everyone. Codes that need a
-- season are left out unless the season has started by the month's end;
-- m_h2h_3 and m_potw (counted by the Monday a week is decided) also unless
-- the first matchweek is decided by then, so a month with no matchweek
-- never offers them. As for the weekly draw, the lock is only taken when
-- the month isn't drawn yet.
create or replace function public.ach_draw_month(p_month text)
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_next date;
  v_season boolean;
  v_scored boolean;
begin
  if p_month is null or p_month !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'Bad month %', p_month;
  end if;
  if exists (select 1 from achievement_month_draws where month = p_month) then
    return;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ach-month:' || p_month, 0));
  if exists (select 1 from achievement_month_draws where month = p_month) then
    return;
  end if;
  v_next := (to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month')::date;
  v_season := coalesce(season_start() < ach_uk_midnight(v_next), false);
  v_scored := coalesce(ach_first_matchweek() + 1 < v_next, false);
  insert into achievement_month_draws (month, code)
  select p_month, a.code
  from achievements a
  where a.kind = 'monthly' and (v_season or not a.needs_season)
    and (v_scored or a.code not in ('m_h2h_3', 'm_potw'))
  order by random()
  limit 3;
end;
$function$;

-- The month holding p_now, drawn in its own call by the nightly job before
-- it checks each player.
create or replace function public.ach_draw_month_now(p_now timestamptz default now())
 returns void
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  perform ach_draw_month(ach_month(p_now));
end;
$function$;

-- ---------- Progress ----------

-- Midnight (UK) at the start of p_day.
create or replace function public.ach_uk_midnight(p_day date)
 returns timestamptz
 language sql
 stable
 set search_path = public
as $function$
  select (p_day + time '00:00') at time zone 'Europe/London';
$function$;

-- The longest run of consecutive days in p_days (0 when empty).
create or replace function public.ach_longest_run(p_days date[])
 returns integer
 language sql
 immutable
 set search_path = public
as $function$
  select coalesce(max(n), 0)::integer
  from (
    select count(*) as n
    from (select d, d - (row_number() over (order by d))::integer as g
          from (select distinct unnest(p_days) as d) x
          where d is not null) y
    group by g
  ) z;
$function$;

-- Indexes for the progress rules: a player's league stints (left ones
-- too), a league's stints, a player's week scores and H2H matches.
create index if not exists league_members_user_joined on public.league_members (user_id, joined_at);
create index if not exists league_members_league on public.league_members (league_id);
create index if not exists player_week_scores_user on public.player_week_scores (user_id, week_end);
create index if not exists h2h_fixtures_home_user on public.h2h_fixtures (home_user);
create index if not exists h2h_fixtures_away_user on public.h2h_fixtures (away_user);

-- A player's place in each of their leagues for a closed week. Only the
-- leagues where p_user counts that week (in the league from before its
-- Monday 00:00 to after its Sunday 23:59:59, UK time, as
-- league_player_of_week) are ranked, among the members who count and have
-- a week score: rank is 1 + those strictly above (ties share it), members
-- how many there are. No rows when p_user has no week score.
drop function if exists public.ach_week_league_ranks(date);
create or replace function public.ach_week_league_ranks(p_week date, p_user uuid)
 returns table(league_id bigint, rank integer, members integer)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select ml.league_id, (1 + r.above)::integer, r.members::integer
  from player_week_scores me
  join league_members ml on ml.user_id = me.user_id
    and ml.joined_at < ach_uk_midnight(p_week - 6)
    and (ml.left_at is null or ml.left_at > (p_week + time '23:59:59.999') at time zone 'Europe/London')
  cross join lateral (
    select count(*) filter (where o.pct > me.pct) as above, count(*) as members
    from league_members om
    join player_week_scores o on o.week_end = p_week and o.user_id = om.user_id
    where om.league_id = ml.league_id
      and om.joined_at < ach_uk_midnight(p_week - 6)
      and (om.left_at is null or om.left_at > (p_week + time '23:59:59.999') at time zone 'Europe/London')
  ) r
  where me.week_end = p_week and me.user_id = p_user;
$function$;

-- One counting rule for a player between p_from (included) and p_to (not
-- included). Each action counts by when it happened:
--   trades           trades rows plus bets placed
--   leagues          different teams.league traded (trades or bets placed)
--   club_leagues     the same, counting only the nine club leagues
--   play_days        UK days with a finished Kickabout game
--   win_days         UK days with a won Kickabout game
--   play_streak      the longest run of consecutive play days
--   visit_days       UK days with a signed-in visit
--   visit_streak     the longest run of consecutive visit days
--   practice         practice games started
--   watch            clubs added to the watchlist
--   league_joins     league stints begun (any type); h2h_joins: H2H only
--   levels           bets placed with a target and a stop
--   targets          bets closed on their target
--   called_it        Under bets closed in profit on the target or cashed
--                    out ahead (never a stop)
--   sell_profit      sells above the average cost of the shares held at
--                    that moment (a sell takes shares off at average cost;
--                    the cost starts again once the player holds none)
--   For targets and called_it a bet counts only with a stake of at least
--   c_min_stake and a target (if it has one) at least c_min_target_move
--   from the entry price, and for called_it a payout of at least
--   c_min_called_gain times the stake (with or without a target); for
--   sell_profit a sale counts only when it brings in at least c_min_sale and
--   its price is at least c_min_sell_gain above the average cost. Tiny or
--   near-certain bets and sales don't count.
--   h2h_wins         H2H matches won, by when the week was decided (the
--                    Monday 00:00 UK after its Sunday). A win against the
--                    player's own last week (no opponent) counts only in a
--                    league with at least 3 members who count that week
--                    (as potw), so a one- or two-player league earns none.
--   potw             weeks the player was Player of the week (rank 1, ties
--                    share it) in any league with at least 3 members who
--                    count that week (ach_week_league_ranks), likewise by
--                    when decided
--   month_up_5       1 when the period has ended (p_to is past) and its
--                    last snapshot is 5% or more above its first
-- These ignore the window: holdings (clubs held now), value (whole coins
-- of player_value), double_up (1 at 4,000 or more).
-- Week-score rules are for the week ending in p_to and give 0 until that
-- week has a scored matchweeks row: week_beat_avg (above the average week
-- score of all players), week_up_3 (3% or more), week_h2h_win (won an H2H
-- match that week, past-self wins as for h2h_wins), week_top3 (rank 3 or
-- better in one of the player's leagues with at least 4 members who count
-- that week).
create or replace function public.ach_count(p_user uuid, p_rule text, p_from timestamptz, p_to timestamptz)
 returns bigint
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  -- The minimums (see above). Change them here.
  c_min_stake constant numeric := 25;          -- coins staked on a bet
  c_min_target_move constant numeric := 0.05;  -- 5%: target's distance from the entry price
  c_min_sale constant numeric := 25;           -- coins a sale brings in
  c_min_sell_gain constant numeric := 0.02;    -- 2%: sale price above the average cost
  c_min_called_gain constant numeric := 1.05;  -- Called it: payout at least stake x 1.05
  v_week date;
  v_n bigint;
  v_team uuid;
  v_shares numeric;
  v_cost numeric;
  v_avg numeric;
  v_t record;
begin
  if p_rule = 'trades' then
    return (select count(*) from trades where user_id = p_user and created_at >= p_from and created_at < p_to)
         + (select count(*) from bets where user_id = p_user and opened_at >= p_from and opened_at < p_to);

  elsif p_rule in ('leagues', 'club_leagues') then
    select count(distinct t.league) into v_n
    from (select team_id from trades where user_id = p_user and created_at >= p_from and created_at < p_to
          union all
          select team_id from bets where user_id = p_user and opened_at >= p_from and opened_at < p_to) x
    join teams t on t.id = x.team_id
    where p_rule = 'leagues'
       or t.league in ('epl', 'laliga', 'seriea', 'bundesliga', 'ligue1', 'championship', 'portugal', 'eredivisie', 'brazil');
    return v_n;

  elsif p_rule in ('play_days', 'win_days', 'play_streak') then
    -- updated_at is when the last guess was made, i.e. when it finished.
    return (
      select case when p_rule = 'play_streak' then ach_longest_run(array_agg(day))
                  else count(distinct day) end
      from game_plays
      where user_id = p_user and finished and (won or p_rule <> 'win_days')
        and updated_at >= p_from and updated_at < p_to);

  elsif p_rule in ('visit_days', 'visit_streak') then
    return (
      select case when p_rule = 'visit_streak' then ach_longest_run(array_agg(day))
                  else count(distinct day) end
      from site_visits
      where user_id = p_user and at >= p_from and at < p_to);

  elsif p_rule = 'practice' then
    return (select count(*) from practice_games where user_id = p_user and started_at >= p_from and started_at < p_to);

  elsif p_rule = 'watch' then
    return (select count(*) from watchlist where user_id = p_user and created_at >= p_from and created_at < p_to);

  elsif p_rule in ('league_joins', 'h2h_joins') then
    return (select count(*) from league_members m join leagues l on l.id = m.league_id
            where m.user_id = p_user and m.joined_at >= p_from and m.joined_at < p_to
              and (p_rule = 'league_joins' or l.type = 'h2h'));

  elsif p_rule = 'levels' then
    return (select count(*) from bets where user_id = p_user and target is not null and stop is not null
              and opened_at >= p_from and opened_at < p_to);

  elsif p_rule = 'targets' then
    return (select count(*) from bets where user_id = p_user and closed_how = 'target'
              and stake >= c_min_stake
              and abs(target - entry_price) >= entry_price * c_min_target_move
              and closed_at >= p_from and closed_at < p_to);

  elsif p_rule = 'called_it' then
    return (select count(*) from bets where user_id = p_user and direction = 'down'
              and closed_how in ('target', 'cashed_out') and payout >= stake * c_min_called_gain
              and stake >= c_min_stake
              and (target is null or abs(target - entry_price) >= entry_price * c_min_target_move)
              and closed_at >= p_from and closed_at < p_to);

  elsif p_rule = 'sell_profit' then
    -- Replays the player's trades in each club they sold in the window.
    v_n := 0;
    for v_t in
      select t.team_id, t.side, t.qty, t.price, t.created_at
      from trades t
      where t.user_id = p_user and t.created_at < p_to
        and t.team_id in (select s.team_id from trades s
                          where s.user_id = p_user and s.side = 'sell'
                            and s.created_at >= p_from and s.created_at < p_to)
      order by t.team_id, t.created_at, (t.side = 'sell')
    loop
      if v_team is distinct from v_t.team_id then
        v_team := v_t.team_id; v_shares := 0; v_cost := 0;
      end if;
      if v_t.side = 'buy' then
        v_shares := v_shares + v_t.qty;
        v_cost := v_cost + v_t.qty * v_t.price;
      elsif v_shares > 0 then
        v_avg := v_cost / v_shares;
        if v_t.created_at >= p_from and v_t.price >= v_avg * (1 + c_min_sell_gain)
           and v_t.qty * v_t.price >= c_min_sale then
          v_n := v_n + 1;
        end if;
        v_shares := v_shares - v_t.qty;
        v_cost := v_cost - v_t.qty * v_avg;
        if v_shares <= 0 then
          v_shares := 0; v_cost := 0;
        end if;
      end if;
    end loop;
    return v_n;

  elsif p_rule = 'holdings' then
    return (select count(*) from holdings where user_id = p_user and shares > 0);

  elsif p_rule = 'value' then
    return coalesce(floor(player_value(p_user)), 0);

  elsif p_rule = 'double_up' then
    return case when coalesce(player_value(p_user), 0) >= 4000 then 1 else 0 end;

  elsif p_rule = 'h2h_wins' then
    return (select count(*) from h2h_fixtures f
            where f.status = 'scored'
              and ((f.home_user = p_user and f.home_points = 3) or (f.away_user = p_user and f.away_points = 3))
              and ach_uk_midnight(f.week_end + 1) >= p_from and ach_uk_midnight(f.week_end + 1) < p_to
              and (f.away_user is not null
                   or exists (select 1 from ach_week_league_ranks(f.week_end, p_user) r
                              where r.league_id = f.league_id and r.members >= 3)));

  elsif p_rule = 'potw' then
    -- Only weeks the player has a score for, ranking only their leagues.
    return (
      select count(*)
      from player_week_scores me
      join matchweeks w on w.week_end = me.week_end and w.status = 'scored'
      where me.user_id = p_user
        and ach_uk_midnight(me.week_end + 1) >= p_from and ach_uk_midnight(me.week_end + 1) < p_to
        and exists (select 1 from ach_week_league_ranks(me.week_end, p_user) r
                    where r.rank = 1 and r.members >= 3));

  elsif p_rule = 'month_up_5' then
    -- Decided only once the month is over.
    if p_to > now() then
      return 0;
    end if;
    return (
      select case when count(*) >= 2
                       and (array_agg(value order by day))[1] > 0
                       and (array_agg(value order by day desc))[1] >= (array_agg(value order by day))[1] * 1.05
                  then 1 else 0 end
      from portfolio_snapshots
      where user_id = p_user
        and day >= (p_from at time zone 'Europe/London')::date
        and day < (p_to at time zone 'Europe/London')::date);

  elsif p_rule in ('week_beat_avg', 'week_up_3', 'week_h2h_win', 'week_top3') then
    v_week := ach_week_end(p_to - interval '1 microsecond');
    if p_from >= p_to
       or not exists (select 1 from matchweeks where week_end = v_week and status = 'scored') then
      return 0;
    end if;
    if p_rule = 'week_h2h_win' then
      return case when exists (
        select 1 from h2h_fixtures f
        where f.week_end = v_week and f.status = 'scored'
          and ((f.home_user = p_user and f.home_points = 3) or (f.away_user = p_user and f.away_points = 3))
          and (f.away_user is not null
               or exists (select 1 from ach_week_league_ranks(v_week, p_user) r
                          where r.league_id = f.league_id and r.members >= 3)))
        then 1 else 0 end;
    end if;
    return coalesce((
      select case
        when p_rule = 'week_beat_avg' then
          me.pct > (select avg(a.pct) from player_week_scores a where a.week_end = v_week)
        when p_rule = 'week_up_3' then me.pct >= 3
        else exists (select 1 from ach_week_league_ranks(v_week, p_user) r
                     where r.rank <= 3 and r.members >= 4)
        end::integer
      from player_week_scores me
      where me.week_end = v_week and me.user_id = p_user), 0);
  end if;

  raise exception 'Unknown achievement rule %', p_rule;
end;
$function$;

-- A milestone ladder's value for a player, the same for every level:
-- all-time counts start at the launch, season counts at the later of the
-- season start and the launch. With no season they count from the launch
-- (counts the reset wipes anyway). While a recorded season start is still
-- ahead they read 0, since they count from it and nothing has happened
-- after it yet: the same as ach_period, which has no season period until
-- then. The value is the same for every level, so a check should work it
-- out once per ladder.
create or replace function public.ach_ladder_metric(p_user uuid, p_ladder text)
 returns bigint
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_launch timestamptz := achievements_launch();
  v_season timestamptz := greatest(coalesce(season_start(), achievements_launch()), achievements_launch());
begin
  if p_ladder is null or p_ladder not in ('login_streak', 'net_worth', 'trades', 'kick_wins', 'kick_streak',
                                          'targets', 'called_it', 'h2h_wins', 'potw') then
    raise exception 'Unknown milestone ladder %', p_ladder;
  end if;
  return case p_ladder
    when 'login_streak' then ach_count(p_user, 'visit_streak', v_launch, 'infinity')
    when 'net_worth'    then ach_count(p_user, 'value', v_launch, 'infinity')
    when 'trades'       then ach_count(p_user, 'trades', v_season, 'infinity')
    when 'kick_wins'    then ach_count(p_user, 'win_days', v_launch, 'infinity')
    when 'kick_streak'  then ach_count(p_user, 'play_streak', v_launch, 'infinity')
    when 'targets'      then ach_count(p_user, 'targets', v_season, 'infinity')
    when 'called_it'    then ach_count(p_user, 'called_it', v_season, 'infinity')
    when 'h2h_wins'     then ach_count(p_user, 'h2h_wins', v_launch, 'infinity')
    when 'potw'         then ach_count(p_user, 'potw', v_launch, 'infinity')
  end;
end;
$function$;

-- A player's progress on one code between p_from (already the later of
-- the period start and the launch) and p_to (the period's end); done when
-- it reaches the code's target. Milestones give their ladder's value and
-- ignore the window. Trophies (given at the season reset) give 0.
create or replace function public.achievement_progress(p_user uuid, p_code text, p_from timestamptz, p_to timestamptz)
 returns integer
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_kind text;
  v_ladder text;
  v_rule text;
begin
  select kind, ladder into v_kind, v_ladder from achievements where code = p_code;
  if not found then
    raise exception 'Unknown achievement %', p_code;
  end if;
  if v_kind = 'milestone' then
    return least(ach_ladder_metric(p_user, v_ladder), 2147483647);
  elsif v_kind = 'trophy' then
    return 0;
  end if;
  v_rule := case p_code
    when 'w_trades_3' then 'trades'         when 'w_trades_8' then 'trades'
    when 'm_trades_25' then 'trades'        when 'b_first_trade' then 'trades'
    when 'w_leagues_2' then 'leagues'       when 'm_leagues_5' then 'leagues'
    when 's_all_leagues' then 'club_leagues'
    when 'w_kick_3' then 'play_days'        when 'm_kick_20' then 'play_days'
    when 'b_first_kickabout' then 'play_days'
    when 'w_kick_win_3' then 'win_days'
    when 'w_kick_7' then 'play_streak'      when 's_kick_streak_30' then 'play_streak'
    when 'w_visit_4' then 'visit_days'
    when 'w_practice' then 'practice'       when 'b_first_practice' then 'practice'
    when 'w_watch_2' then 'watch'           when 'b_watchlist' then 'watch'
    when 'b_join_league' then 'league_joins' when 'b_join_h2h' then 'h2h_joins'
    when 'w_levels' then 'levels'           when 'b_first_levels' then 'levels'
    when 'w_hit_target' then 'targets'      when 'm_targets_3' then 'targets'
    when 's_targets_10' then 'targets'
    when 'w_called_it' then 'called_it'     when 'm_called_it_3' then 'called_it'
    when 'w_sell_profit' then 'sell_profit'
    when 'w_hold_5' then 'holdings'
    when 'm_h2h_3' then 'h2h_wins'          when 's_h2h_10' then 'h2h_wins'
    when 'm_potw' then 'potw'               when 's_potw_3' then 'potw'
    when 'm_up_5' then 'month_up_5'
    when 's_double_up' then 'double_up'
    when 'w_beat_avg' then 'week_beat_avg'  when 'w_up_3' then 'week_up_3'
    when 'w_h2h_win' then 'week_h2h_win'    when 'w_top3' then 'week_top3'
  end;
  if v_rule is null then
    raise exception 'No progress rule for %', p_code;
  end if;
  return least(ach_count(p_user, v_rule, p_from, p_to), 2147483647);
end;
$function$;

-- A code's current period at p_now: its key in achievements_earned, and
-- when it starts (the later of the period start and the launch) and ends
-- (not included). Weekly 'W' + the UK Sunday, Monday 00:00 to the next
-- Monday 00:00 (UK); monthly 'M' + 'YYYY-MM', from the 1st 00:00 (UK);
-- season 'S' + the season start's UK date, open-ended, and no row before
-- the season has started; badges and milestones 'B', from the launch,
-- open-ended. Trophies have no period here (the season reset gives them).
-- Last month's period (to settle m_up_5 once the month is over): call with
-- p_now one second before this month's start, i.e.
-- ach_uk_midnight(to_date(ach_month(now()) || '-01', 'YYYY-MM-DD')) - interval '1 second'.
create or replace function public.ach_period(p_code text, p_now timestamptz)
 returns table(period_key text, starts timestamptz, ends timestamptz)
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_kind text;
  v_launch timestamptz := achievements_launch();
  v_week date;
  v_month date;
  v_season timestamptz;
begin
  select kind into v_kind from achievements where code = p_code;
  if not found then
    raise exception 'Unknown achievement %', p_code;
  end if;
  if v_kind = 'weekly' then
    v_week := ach_week_end(p_now);
    return query select 'W' || to_char(v_week, 'YYYY-MM-DD'),
                        greatest(ach_uk_midnight(v_week - 6), v_launch), ach_uk_midnight(v_week + 1);
  elsif v_kind = 'monthly' then
    v_month := to_date(ach_month(p_now) || '-01', 'YYYY-MM-DD');
    return query select 'M' || ach_month(p_now),
                        greatest(ach_uk_midnight(v_month), v_launch),
                        ach_uk_midnight((v_month + interval '1 month')::date);
  elsif v_kind = 'season' then
    v_season := season_start();
    if v_season is null or v_season > p_now then
      return;
    end if;
    return query select 'S' || to_char(v_season at time zone 'Europe/London', 'YYYY-MM-DD'),
                        greatest(v_season, v_launch), 'infinity'::timestamptz;
  elsif v_kind in ('start', 'milestone') then
    return query select 'B'::text, v_launch, 'infinity'::timestamptz;
  end if;
end;
$function$;

-- ---------- Checking and paying ----------

-- Achievement notifications: threshold is the reward, price 0, team_name
-- the title, no club.
alter table public.notifications drop constraint if exists notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check
  check (kind in ('below', 'above', 'cashout', 'refund', 'bet_target', 'bet_stop', 'achievement'));

-- Records that p_user earned p_code in period p_key and pays its reward,
-- once: the unique key turns a second insert (another check at the same
-- moment, or a re-check) into nothing, and only an insert that happened
-- pays and notifies. Returns whether it paid.
create or replace function public.ach_award(p_user uuid, p_code text, p_key text)
 returns boolean
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_title text;
  v_reward integer;
  v_id bigint;
begin
  select title, reward into v_title, v_reward from achievements where code = p_code;
  if not found then
    raise exception 'Unknown achievement %', p_code;
  end if;
  insert into achievements_earned (user_id, code, period_key, reward)
  values (p_user, p_code, p_key, v_reward)
  on conflict (user_id, code, period_key) do nothing
  returning id into v_id;
  if v_id is null then
    return false;
  end if;
  update profiles set coin_balance = coin_balance + v_reward where id = p_user;
  insert into notifications (user_id, team_id, kind, threshold, price, team_name)
  values (p_user, null, 'achievement', v_reward, 0, v_title);
  return true;
end;
$function$;

-- The check behind check_achievements and my_achievements, at p_now.
-- Draws this week's and this month's sets if missing, then works out and
-- pays: this week's draw, this month's, the season codes (once a season
-- has started), the getting-started badges and the milestone levels; and
-- settles last week's draw and last month's (a week score is only known
-- once the week has closed, an action late on Sunday may come after the
-- nightly check, and m_up_5 is decided at the month's end). Codes that read
-- the present rather than a period (w_hold_5, s_double_up) are never
-- settled for a past period. Each draw, item and ladder is tried on its
-- own: one that fails is skipped with a warning and the rest go on.
-- Only last week is looked at: if the matchweeks job doesn't close a week
-- before the next one ends, that week's week-score items are never paid.
-- The month is drawn before the week, always in that order: a manual
-- sweep_achievements is one transaction, and two checks taking the two
-- draw locks in opposite orders could deadlock.
-- Returns {"earned": [{code, title, reward}], "progress": {code: n} for
-- this week, month, season and badges, "ladders": {ladder: value}}.
create or replace function public.ach_run_check(p_user uuid, p_now timestamptz)
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_week date := ach_week_end(p_now);
  v_month text := ach_month(p_now);
  v_last_week_at timestamptz := ach_uk_midnight(v_week - 6) - interval '1 second';
  v_last_month_at timestamptz := ach_uk_midnight(to_date(v_month || '-01', 'YYYY-MM-DD')) - interval '1 second';
  v_earned jsonb := '[]'::jsonb;
  v_progress jsonb := '{}'::jsonb;
  v_ladders jsonb := '{}'::jsonb;
  v_item record;
  v_level record;
  v_n bigint;
begin
  if p_user is null or not exists (select 1 from profiles where id = p_user) then
    return jsonb_build_object('earned', v_earned, 'progress', v_progress, 'ladders', v_ladders);
  end if;

  begin
    perform ach_draw_month(v_month);
  exception when others then
    raise warning 'Achievements: monthly draw failed for %: %', p_user, sqlerrm;
  end;
  begin
    perform ach_draw_week(p_user, v_week);
  exception when others then
    raise warning 'Achievements: weekly draw failed for %: %', p_user, sqlerrm;
  end;

  for v_item in
    with items as (
      select d.code, true as current, p.period_key, p.starts, p.ends
      from achievement_week_draws d cross join lateral ach_period(d.code, p_now) p
      where d.user_id = p_user and d.week_end = v_week
      union all
      select d.code, false, p.period_key, p.starts, p.ends
      from achievement_week_draws d cross join lateral ach_period(d.code, v_last_week_at) p
      where d.user_id = p_user and d.week_end = v_week - 7 and d.code not in ('w_hold_5')
      union all
      select m.code, true, p.period_key, p.starts, p.ends
      from achievement_month_draws m cross join lateral ach_period(m.code, p_now) p
      where m.month = v_month
      union all
      select m.code, false, p.period_key, p.starts, p.ends
      from achievement_month_draws m cross join lateral ach_period(m.code, v_last_month_at) p
      where m.month = ach_month(v_last_month_at)
      union all
      select a.code, true, p.period_key, p.starts, p.ends
      from achievements a cross join lateral ach_period(a.code, p_now) p
      where a.kind in ('season', 'start')
    )
    select i.code, i.current, i.period_key, i.starts, i.ends, a.title, a.reward, a.target, a.sort
    from items i join achievements a on a.code = i.code
    where not exists (select 1 from achievements_earned e
                      where e.user_id = p_user and e.code = i.code and e.period_key = i.period_key)
    order by a.sort, i.current
  loop
    begin
      v_n := achievement_progress(p_user, v_item.code, v_item.starts, v_item.ends);
      if v_item.current then
        v_progress := v_progress || jsonb_build_object(v_item.code, v_n);
      end if;
      if v_n >= v_item.target and ach_award(p_user, v_item.code, v_item.period_key) then
        v_earned := v_earned || jsonb_build_array(jsonb_build_object(
          'code', v_item.code, 'title', v_item.title, 'reward', v_item.reward));
      end if;
    exception when others then
      raise warning 'Achievements: % failed for %: %', v_item.code, p_user, sqlerrm;
    end;
  end loop;

  -- Milestones: each ladder's value once, then every level it reaches.
  for v_item in
    select ladder from achievements where kind = 'milestone' group by ladder order by min(sort)
  loop
    begin
      v_n := ach_ladder_metric(p_user, v_item.ladder);
    exception when others then
      raise warning 'Achievements: ladder % failed for %: %', v_item.ladder, p_user, sqlerrm;
      continue;
    end;
    v_ladders := v_ladders || jsonb_build_object(v_item.ladder, v_n);
    for v_level in
      select a.code, a.title, a.reward
      from achievements a
      where a.ladder = v_item.ladder and a.target <= v_n
        and not exists (select 1 from achievements_earned e
                        where e.user_id = p_user and e.code = a.code and e.period_key = 'B')
      order by a.target
    loop
      begin
        if ach_award(p_user, v_level.code, 'B') then
          v_earned := v_earned || jsonb_build_array(jsonb_build_object(
            'code', v_level.code, 'title', v_level.title, 'reward', v_level.reward));
        end if;
      exception when others then
        raise warning 'Achievements: % failed for %: %', v_level.code, p_user, sqlerrm;
      end;
    end loop;
  end loop;

  return jsonb_build_object('earned', v_earned, 'progress', v_progress, 'ladders', v_ladders);
end;
$function$;

-- Checks p_user at p_now and pays whatever is newly done (see
-- ach_run_check). Returns {"earned": [{code, title, reward}]}.
create or replace function public.check_achievements(p_user uuid, p_now timestamptz default now())
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  return jsonb_build_object('earned', ach_run_check(p_user, p_now)->'earned');
end;
$function$;

-- The signed-in player's check, for the site after a trade, bet, cash-out,
-- Kickabout play or practice start. Returns {"earned": [...]}.
create or replace function public.check_my_achievements()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Sign in required';
  end if;
  return check_achievements(v_uid);
end;
$function$;

-- The signed-in player's Achievements section, after a check:
--   earned_now  what that check just paid, [{code, title, reward}]
--   weekly      {week_end, items}: this week's draw
--   monthly     {month, ends (its last day), items}: this month's draw
--   season      {started, items}: every season code (idle before a season)
--   badges      the getting-started badges, [{code, title, description,
--               reward, earned_at}]
--   milestones  [{ladder, title, value, levels: [{code, target, reward,
--               earned_at}], next_target}] (next_target null once all are
--               earned)
--   trophies    the trophies earned, [{code, title, season_start, earned_at}]
-- Items are {code, title, description, tier, reward, progress, target,
-- done, earned_at, decided_monday}; a done item shows progress = target;
-- decided_monday marks a week-score code whose week hasn't closed yet.
create or replace function public.my_achievements()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := now();
  v_week date := ach_week_end(v_now);
  v_month text := ach_month(v_now);
  v_check jsonb;
  v_started boolean;
begin
  if v_uid is null then
    raise exception 'Sign in required';
  end if;
  v_check := ach_run_check(v_uid, v_now);
  v_started := exists (select 1 from achievements a cross join lateral ach_period(a.code, v_now) p
                       where a.kind = 'season');

  return jsonb_build_object(
    'earned_now', v_check->'earned',
    'weekly', jsonb_build_object(
      'week_end', to_char(v_week, 'YYYY-MM-DD'),
      'items', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'code', a.code, 'title', a.title, 'description', a.description, 'tier', a.tier,
                 'reward', a.reward,
                 'progress', case when e.id is not null then a.target
                                  else coalesce((v_check->'progress'->>a.code)::bigint, 0) end,
                 'target', a.target, 'done', e.id is not null, 'earned_at', e.earned_at,
                 'decided_monday', e.id is null
                                   and a.code in ('w_beat_avg', 'w_up_3', 'w_h2h_win', 'w_top3')
                                   and not exists (select 1 from matchweeks w where w.week_end = v_week))
               order by a.sort), '[]'::jsonb)
        from achievement_week_draws d
        join achievements a on a.code = d.code
        cross join lateral ach_period(a.code, v_now) p
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = p.period_key
        where d.user_id = v_uid and d.week_end = v_week)),
    'monthly', jsonb_build_object(
      'month', v_month,
      'ends', to_char(to_date(v_month || '-01', 'YYYY-MM-DD') + interval '1 month' - interval '1 day', 'YYYY-MM-DD'),
      'items', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'code', a.code, 'title', a.title, 'description', a.description, 'tier', a.tier,
                 'reward', a.reward,
                 'progress', case when e.id is not null then a.target
                                  else coalesce((v_check->'progress'->>a.code)::bigint, 0) end,
                 'target', a.target, 'done', e.id is not null, 'earned_at', e.earned_at,
                 'decided_monday', false)
               order by a.sort), '[]'::jsonb)
        from achievement_month_draws m
        join achievements a on a.code = m.code
        cross join lateral ach_period(a.code, v_now) p
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = p.period_key
        where m.month = v_month)),
    'season', jsonb_build_object(
      'started', v_started,
      'items', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'code', a.code, 'title', a.title, 'description', a.description, 'tier', a.tier,
                 'reward', a.reward,
                 'progress', case when e.id is not null then a.target
                                  else coalesce((v_check->'progress'->>a.code)::bigint, 0) end,
                 'target', a.target, 'done', e.id is not null, 'earned_at', e.earned_at,
                 'decided_monday', false)
               order by a.sort), '[]'::jsonb)
        from achievements a
        left join lateral ach_period(a.code, v_now) p on true
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = p.period_key
        where a.kind = 'season')),
    'badges', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'code', a.code, 'title', a.title, 'description', a.description, 'reward', a.reward,
               'earned_at', e.earned_at)
             order by a.sort), '[]'::jsonb)
      from achievements a
      left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = 'B'
      where a.kind = 'start'),
    'milestones', (
      select coalesce(jsonb_agg(x.j order by x.sort), '[]'::jsonb)
      from (
        select min(a.sort) as sort,
               jsonb_build_object(
                 'ladder', a.ladder,
                 'title', split_part(min(a.title), ':', 1),
                 'value', coalesce((v_check->'ladders'->>a.ladder)::bigint, 0),
                 'levels', jsonb_agg(jsonb_build_object(
                             'code', a.code, 'target', a.target, 'reward', a.reward, 'earned_at', e.earned_at)
                           order by a.target),
                 'next_target', min(a.target) filter (where e.id is null)) as j
        from achievements a
        left join achievements_earned e on e.user_id = v_uid and e.code = a.code and e.period_key = 'B'
        where a.kind = 'milestone'
        group by a.ladder
      ) x),
    'trophies', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'code', a.code, 'title', a.title, 'season_start', substr(e.period_key, 2),
               'earned_at', e.earned_at)
             order by e.period_key desc, a.sort), '[]'::jsonb)
      from achievements_earned e
      join achievements a on a.code = e.code
      where e.user_id = v_uid and a.kind = 'trophy'));
end;
$function$;

-- ---------- The nightly check ----------

-- For the "active in the last 8 days" query below: everyone's recent
-- visits, trades, bets and Kickabout games, by time.
create index if not exists site_visits_at on public.site_visits (at);
create index if not exists trades_created on public.trades (created_at);
create index if not exists bets_opened on public.bets (opened_at);
create index if not exists game_plays_updated on public.game_plays (updated_at);

-- The players the nightly check looks at: everyone active in the 8 days to
-- p_now (a visit, trade, bet or Kickabout game), as an array (an RPC's set
-- of rows would be cut off at the API's row limit).
create or replace function public.achievement_sweep_players(p_now timestamptz default now())
 returns uuid[]
 language sql
 stable
 security definer
 set search_path = public
as $function$
  select coalesce(array_agg(x.user_id order by x.user_id), '{}')
  from (select user_id from site_visits where at >= p_now - interval '8 days' and at <= p_now and user_id is not null
        union
        select user_id from trades where created_at >= p_now - interval '8 days' and created_at <= p_now
        union
        select user_id from bets where opened_at >= p_now - interval '8 days' and opened_at <= p_now
        union
        select user_id from game_plays where updated_at >= p_now - interval '8 days' and updated_at <= p_now) x
  where exists (select 1 from profiles p where p.id = x.user_id);
$function$;

-- Checks one player for the nightly job and returns how many items were
-- earned. A failure is a warning and returns 0. backup-data.js calls it
-- once per player, each its own short transaction, so no player's locks
-- (their draw, their balance row) are held while the others are checked.
create or replace function public.sweep_achievements_one(p_user uuid, p_now timestamptz default now())
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  return coalesce(jsonb_array_length(check_achievements(p_user, p_now)->'earned'), 0);
exception when others then
  raise warning 'Achievements: check failed for %: %', p_user, sqlerrm;
  return 0;
end;
$function$;

-- The whole nightly check in one call, for a manual run in the SQL Editor:
-- the month's draw, then every active player. It's one transaction, so
-- each player's locks are held until it ends; the nightly job uses the
-- three functions above instead. Returns how many items were earned.
create or replace function public.sweep_achievements(p_now timestamptz default now())
 returns integer
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid;
  v_n integer := 0;
begin
  begin
    perform ach_draw_month_now(p_now);
  exception when others then
    raise warning 'Achievements: monthly draw failed: %', sqlerrm;
  end;
  foreach v_user in array achievement_sweep_players(p_now) loop
    v_n := v_n + sweep_achievements_one(v_user, p_now);
  end loop;
  return v_n;
end;
$function$;

-- ---------- Watchlist dates ----------

-- created_at is when the club was added (w_watch_2 and b_watchlist count
-- by it): stamped on insert, kept on update, whatever the player sends.
create or replace function public.watchlist_stamp_created_at()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if tg_op = 'INSERT' then
    new.created_at := now();
  else
    new.created_at := old.created_at;
  end if;
  return new;
end;
$function$;

drop trigger if exists watchlist_stamp_created_at on public.watchlist;
create trigger watchlist_stamp_created_at
  before insert or update on public.watchlist
  for each row execute function public.watchlist_stamp_created_at();

-- ---------- Who can call what ----------

revoke execute on function public.achievements_launch() from public, anon, authenticated;
revoke execute on function public.ach_week_end(timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_month(timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_draw_week(uuid, date) from public, anon, authenticated;
revoke execute on function public.ach_draw_month(text) from public, anon, authenticated;
revoke execute on function public.ach_first_matchweek() from public, anon, authenticated;
revoke execute on function public.ach_draw_month_now(timestamptz) from public, anon, authenticated;
revoke execute on function public.achievement_sweep_players(timestamptz) from public, anon, authenticated;
revoke execute on function public.sweep_achievements_one(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.watchlist_stamp_created_at() from public, anon, authenticated;
revoke execute on function public.ach_uk_midnight(date) from public, anon, authenticated;
revoke execute on function public.ach_longest_run(date[]) from public, anon, authenticated;
revoke execute on function public.ach_week_league_ranks(date, uuid) from public, anon, authenticated;
revoke execute on function public.ach_count(uuid, text, timestamptz, timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_ladder_metric(uuid, text) from public, anon, authenticated;
revoke execute on function public.achievement_progress(uuid, text, timestamptz, timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_period(text, timestamptz) from public, anon, authenticated;
revoke execute on function public.ach_award(uuid, text, text) from public, anon, authenticated;
revoke execute on function public.ach_run_check(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.check_achievements(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function public.sweep_achievements(timestamptz) from public, anon, authenticated;
grant execute on function public.sweep_achievements(timestamptz) to service_role;
grant execute on function public.ach_draw_month_now(timestamptz) to service_role;
grant execute on function public.achievement_sweep_players(timestamptz) to service_role;
grant execute on function public.sweep_achievements_one(uuid, timestamptz) to service_role;
revoke execute on function public.check_my_achievements() from public, anon;
revoke execute on function public.my_achievements() from public, anon;
grant execute on function public.check_my_achievements() to authenticated;
grant execute on function public.my_achievements() to authenticated;


-- =====================================================================
-- Fair league scores (supabase-fair-1.sql): weekly scores and the Classic
-- table leave out bonus coins (Kickabout wins and achievement rewards), so
-- only trading moves a player up a league. The overall leaderboard still
-- counts them. Kickabout's 5-coin payout is in kickabout_guess and the
-- Classic % in league_classic_table, above.
-- =====================================================================

-- ---------- When each snapshot was taken ----------

-- The time each snapshot's value was read, so a bonus coin can be placed
-- before or after it. A coin paid while a snapshot is being taken can move
-- to the next or previous week, but is never counted twice. Set on insert (the default) and again each
-- time take_portfolio_snapshots re-reads the same trading day (the trigger
-- below; an update that sets taken_at itself keeps that). Snapshots saved
-- before this column existed have none.
alter table public.portfolio_snapshots add column if not exists taken_at timestamptz;
alter table public.portfolio_snapshots alter column taken_at set default now();

create or replace function public.portfolio_snapshot_taken_at()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
begin
  if new.taken_at is not distinct from old.taken_at then
    new.taken_at := now();
  end if;
  return new;
end;
$function$;

drop trigger if exists portfolio_snapshot_taken_at on public.portfolio_snapshots;
create trigger portfolio_snapshot_taken_at
  before update on public.portfolio_snapshots
  for each row execute function public.portfolio_snapshot_taken_at();

-- ---------- Bonus coins ----------

-- The window rule. take_portfolio_snapshots reads each player's value
-- (coins, holdings, open bets) at the moment it runs and stamps it with
-- the UK date 6 hours earlier, so the snapshot for day D is read some time
-- from D 06:00 to D+1 06:00 UK. The nightly job (backup-data.js, ~03:23
-- UTC) reads Sunday's snapshot early on Monday, closes the week straight
-- after, and only then runs the achievement check. So a snapshot holds
-- every coin paid before it was read, and none paid after: a Kickabout win
-- at 01:00 on Monday (Monday's Kickabout day) is in Sunday's snapshot, and
-- the reward the nightly check pays at 03:25 is in the next one. A
-- Kickabout day therefore doesn't map onto a snapshot day, so a win is
-- placed by game_plays.updated_at (the time of the winning guess; a
-- finished game takes no more guesses) and a reward by
-- achievements_earned.earned_at.
-- A bonus counts in week W when it landed after the week-start snapshot
-- (day W-7) was read and no later than the week-end snapshot (day W) was
-- read: the window (start taken_at, end taken_at]. Consecutive weeks share
-- the snapshot between them, so each coin falls in at most one week (a coin
-- paid while the snapshot is being taken can move to the next or previous
-- week, but is never counted twice). A
-- snapshot with no taken_at (saved before it was recorded) is treated as
-- read as late as it could have been for a start (D+1 06:00 UK) and as
-- early as it could have been for an end (D 06:00 UK): a coin in that
-- uncertain span is left out of both weeks, never counted twice.
-- This returns the bonus coins p_user was paid in (p_from, p_to]. Before
-- supabase-achievements-1.sql (no achievements_earned), Kickabout only.
create or replace function public.bonus_coins(p_user uuid, p_from timestamptz, p_to timestamptz)
 returns numeric
 language plpgsql
 stable
 security definer
 set search_path = public
as $function$
declare
  v_kickabout numeric;
  v_achievements numeric := 0;
begin
  select coalesce(sum(coins), 0) into v_kickabout
  from game_plays
  where user_id = p_user and coins <> 0 and updated_at > p_from and updated_at <= p_to;
  if to_regclass('public.achievements_earned') is not null then
    execute 'select coalesce(sum(reward), 0) from achievements_earned
             where user_id = $1 and earned_at > $2 and earned_at <= $3'
      into v_achievements using p_user, p_from, p_to;
  end if;
  return v_kickabout + v_achievements;
end;
$function$;

-- ---------- Weekly scores ----------

-- Sets each new week score from the same two snapshots close_matchweeks
-- uses (the week's Sunday and the Sunday before), with the week's bonus
-- coins taken off the end value: pct = (end - bonus) / start - 1, with
-- close_matchweeks' rounding, clamp and zero-start rule. A trigger rather
-- than a change to close_matchweeks, so running supabase-leagues-2.sql or
-- supabase-chat-1.sql again (each redefines it) keeps fair scores. A row
-- without both snapshots keeps the pct it was given. Saved scores are
-- never recalculated.
create or replace function public.player_week_scores_fair()
 returns trigger
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_start portfolio_snapshots;
  v_end portfolio_snapshots;
  v_bonus numeric;
begin
  select * into v_start from portfolio_snapshots where user_id = new.user_id and day = new.week_end - 7;
  if not found then return new; end if;
  select * into v_end from portfolio_snapshots where user_id = new.user_id and day = new.week_end;
  if not found then return new; end if;
  v_bonus := bonus_coins(new.user_id,
    coalesce(v_start.taken_at, ((v_start.day + 1) + time '06:00') at time zone 'Europe/London'),
    coalesce(v_end.taken_at, (v_end.day + time '06:00') at time zone 'Europe/London'));
  new.pct := case when v_start.value = 0 then 0
                  else least(greatest(round(((v_end.value - v_bonus) / v_start.value - 1) * 100, 2),
                                      -99999999.99), 99999999.99)
             end;
  return new;
end;
$function$;

drop trigger if exists player_week_scores_fair on public.player_week_scores;
create trigger player_week_scores_fair
  before insert on public.player_week_scores
  for each row execute function public.player_week_scores_fair();

-- ---------- Who can call what ----------

revoke execute on function public.portfolio_snapshot_taken_at() from public, anon, authenticated;
revoke execute on function public.bonus_coins(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke execute on function public.player_week_scores_fair() from public, anon, authenticated;
revoke execute on function public.league_classic_table(bigint) from public, anon;
grant execute on function public.league_classic_table(bigint) to authenticated;

-- =====================================================================
-- Earned themes (supabase-earned-themes-1.sql): Gold for a top 10% week.
-- =====================================================================

create table if not exists public.earned_themes (
  user_id    uuid not null references auth.users(id) on delete cascade,
  theme      text not null check (theme in ('gold')),
  week_end   date not null,            -- the week that earned it
  earned_at  timestamptz not null default now(),
  primary key (user_id, theme)
);
alter table public.earned_themes enable row level security;
-- No policies: only my_earned_themes() reads or writes it.
revoke all on public.earned_themes from anon, authenticated;

-- Fast lookups of one week's scores, best first.
create index if not exists player_week_scores_week_pct on public.player_week_scores (week_end, pct desc);

-- A player's place in each of the given weeks (all their weeks when p_weeks
-- is null), among visible players. rank: 1 + those strictly above (ties
-- share the best place: used to earn Gold). last_place: 1 + the others at
-- or above (ties share the worst place: used for "you were in the top N%",
-- so a week where most players scored 0 doesn't tell them all they were near
-- the top). players: visible players that week. pct: the player's own score.
drop function if exists public.top_tenth_weeks(uuid);
drop function if exists public.top_tenth_weeks(uuid, date[]);
create function public.top_tenth_weeks(p_user uuid, p_weeks date[] default null)
 returns table(week_end date, rank integer, last_place integer, players integer, pct numeric)
 language sql
 stable
 security definer
 set search_path = public
as $function$
  with mine as (
    select s.week_end, s.pct from player_week_scores s
    where s.user_id = p_user and (p_weeks is null or s.week_end = any(p_weeks))
  ), others as (
    select o.week_end, o.pct
    from player_week_scores o
    join mine m on m.week_end = o.week_end
    join profiles p on p.id = o.user_id
    where not p.hidden_from_leaderboard and o.user_id <> p_user
  )
  select m.week_end,
         (1 + count(o.pct) filter (where o.pct > m.pct))::integer,
         (1 + count(o.pct) filter (where o.pct >= m.pct))::integer,
         -- visible players: the others, plus the player when they're visible
         (count(o.pct) + case when exists (select 1 from profiles p where p.id = p_user and p.hidden_from_leaderboard) then 0 else 1 end)::integer,
         m.pct
  from mine m
  left join others o on o.week_end = m.week_end
  group by m.week_end, m.pct
  order by m.week_end;
$function$;

-- The site's call. Signed out: { themes: [], last: null } (so the site
-- knows earned themes are on). Signed in: earns Gold if a week qualifies,
-- then { themes: [{ theme, week_end, new }], last }. new is true for a
-- theme earned in this call. last, only while Gold isn't earned, is the
-- player's most recent scored week: { week_end, top_pct, pct }, top_pct the
-- smallest "top N%" that includes them however ties fall (1 to 100), pct
-- their week score.
create or replace function public.my_earned_themes()
 returns jsonb
 language plpgsql
 security definer
 set search_path = public
as $function$
declare
  v_user uuid := auth.uid();
  v_new text := null;
  v_week date;
  v_last_week date;
  v_last_place integer;
  v_players integer;
  v_pct numeric;
begin
  if v_user is null then
    return jsonb_build_object('themes', '[]'::jsonb, 'last', null);
  end if;

  if not exists (select 1 from earned_themes where user_id = v_user and theme = 'gold') then
    -- Only weeks with a gain can qualify, so only those are ranked.
    insert into earned_themes (user_id, theme, week_end)
    select v_user, 'gold', w.week_end
    from top_tenth_weeks(v_user, array(select s.week_end from player_week_scores s where s.user_id = v_user and s.pct > 0)) w
    where w.players > 0 and w.rank <= greatest(1, ceil(w.players * 0.10))
    order by w.week_end
    limit 1
    on conflict do nothing
    returning theme into v_new;

    if v_new is null then
      select max(s.week_end) into v_week from player_week_scores s where s.user_id = v_user;
      if v_week is not null then
        select w.week_end, w.last_place, w.players, w.pct into v_last_week, v_last_place, v_players, v_pct
        from top_tenth_weeks(v_user, array[v_week]) w;
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'themes', coalesce((select jsonb_agg(jsonb_build_object('theme', e.theme, 'week_end', e.week_end, 'new', coalesce(e.theme = v_new, false)) order by e.theme)
                        from earned_themes e where e.user_id = v_user), '[]'::jsonb),
    'last', case when v_last_week is null or coalesce(v_players, 0) < 1 then null
                 else jsonb_build_object('week_end', v_last_week, 'pct', v_pct,
                                         'top_pct', least(100, greatest(1, ceil(least(v_last_place, v_players) * 100.0 / v_players)))::integer) end
  );
end;
$function$;

revoke execute on function public.top_tenth_weeks(uuid, date[]) from public, anon, authenticated;
revoke execute on function public.my_earned_themes() from public;
grant execute on function public.my_earned_themes() to anon, authenticated;
