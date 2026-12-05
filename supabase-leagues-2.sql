-- PitchMarket private leagues, part 2b: H2H leagues (fixtures, pairings,
-- scoring, the H2H table and matchups), 4 Dec 2026.
-- Run once in the Supabase SQL Editor (paste all of it, click Run), after
-- supabase-practice-1.sql. Safe to run more than once. supabase-schema.sql
-- already includes it.
--
-- What changes:
--   * New private table h2h_fixtures: one row per H2H match per week in a
--     league (home_user against away_user; away_user empty = the player
--     plays their own previous week, "past self"), with the season, the
--     fixture cycle (everyone plays everyone once per cycle) and, once the
--     week is scored, each side's week score and points. Players can't
--     read or write it directly.
--   * h2h_pair_week(league, week): makes a week's pairings once, and only
--     while that week is in progress (UK time), so opponents can't be
--     made early or for a finished week. Paired:
--     current members who joined before the week's Monday 00:00 (UK) and
--     have a snapshot for the previous Sunday. Pairs not yet played this
--     cycle come first, then past self goes to whoever has had it least
--     this cycle and didn't have it last week; choices among equals are
--     random. A new cycle starts when every pair of those members has
--     played in this one.
--   * h2h_make_pairings(time): for every H2H league, makes the current UK
--     week's pairings, from the season's first matchweek on. Never for a
--     finished week.
--   * close_matchweeks (the nightly job) now also scores each week it
--     closes in every H2H league (h2h_score_week: 3 points for the higher
--     week score, 1 each for equal, 0; past self plays their own previous
--     week, 0% if none; a void week gives no points; a member gone by the
--     end of the week gets no result and their opponent plays past self),
--     then makes the current week's pairings.
--   * None of these can be called by players.
--   * New for members: league_h2h_table (played, won, drawn, lost,
--     points, total %) and league_h2h_matchups (this week's pairings and
--     recent results, names only).
--   * create_league now creates H2H leagues too.
--   * league_detail now marks the caller's own member row (is_me).

begin;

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

-- ---------- Replaced from supabase-leagues-1.sql ----------

-- create_league: H2H leagues can now be created.
-- league_detail: each member now says whether it's the caller (is_me), so
--   the site can highlight the player's own row in the H2H table.
-- close_matchweeks: now scores H2H fixtures and makes the pairings.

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

-- A new Classic or H2H league (Pro or Ultimate only), with the caller as
-- its owner and first member.
create or replace function public.create_league(p_name text, p_type text)
 returns bigint
 language plpgsql
 volatile
 security definer
 set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_name text;
  v_id bigint;
begin
  if v_uid is null then raise exception 'Sign in to use leagues.'; end if;
  if user_tier(v_uid) not in ('pro', 'ultimate') then
    raise exception 'Create leagues with Pro or Ultimate.';
  end if;
  if p_type is null or p_type not in ('classic', 'h2h') then
    raise exception 'Choose Classic or H2H.';
  end if;
  v_name := league_name_ok(p_name);
  -- One league action at a time per player, so limits can't be raced.
  perform pg_advisory_xact_lock(hashtextextended('league-player:' || v_uid::text, 0));
  if (select count(*) from leagues where owner_id = v_uid) >= 3 then
    raise exception 'You can own up to 3 leagues.';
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
-- it closes, it then scores that week's H2H fixtures (h2h_score_week).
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

-- ---------- Who can call what ----------

revoke execute on function public.h2h_decompose(integer, boolean[]) from public, anon, authenticated;
revoke execute on function public.h2h_min_matching(integer, bigint[]) from public, anon, authenticated;
revoke execute on function public.h2h_pair_week(bigint, date, timestamptz) from public, anon, authenticated;
revoke execute on function public.h2h_make_pairings(timestamptz) from public, anon, authenticated;
revoke execute on function public.h2h_score_week(date) from public, anon, authenticated;
revoke execute on function public.league_h2h_table(bigint) from public, anon;
revoke execute on function public.league_h2h_matchups(bigint, integer) from public, anon;
revoke execute on function public.league_detail(bigint) from public, anon;
grant execute on function public.league_h2h_table(bigint) to authenticated;
grant execute on function public.league_h2h_matchups(bigint, integer) to authenticated;
grant execute on function public.league_detail(bigint) to authenticated;

commit;
