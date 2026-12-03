// PitchMarket practice games, and the bet maths shared with the real trade box.
//
// A classic script with no imports or exports: it sets globalThis.PitchPractice.
// index.html loads it with <script src="practice.js"> before its main script;
// Node tests load it with `await import('../practice.js')`.
//
// The formulas are the database's (supabase-bets-1.sql: bet_value, bet_bonus,
// bet_fee, settle_bets, cash_out_bet), and the practice game follows the real
// rules and messages of trade() and place_bet. Practice has no match locks and
// no gap between trades. Every game function takes a state and returns a new
// one; the state is plain JSON, so it can be saved in the browser.
(function () {
  'use strict';

  const START_COINS = 2000;

  // Rounds to 2 decimal places; the tiny nudge makes 1.005 round up, as the
  // database's round(x, 2) does.
  const round2 = (x) => Math.round(x * 100 + 1e-7) / 100;

  // What a bet of `stake` coins placed at `entry` is worth at `price`, before
  // any bonus or fee. Under ('down'): stake × (2 − price/entry), never below 0.
  // Over ('up'): stake × price/entry.
  function betValue(direction, stake, entry, price) {
    return direction === 'down' ? Math.max(0, stake * (2 - price / entry)) : stake * price / entry;
  }

  // The bonus for hitting the target: stake × |target/entry − 1|, at most a
  // quarter of the stake. 0 with no target.
  function betBonus(stake, entry, target) {
    return target == null ? 0 : Math.min(stake * Math.abs(target / entry - 1), 0.25 * stake);
  }

  // The fee for cashing out a bet with levels early: half the loss at the stop.
  // 0 with no stop.
  function betFee(stake, entry, stop) {
    return stop == null ? 0 : 0.5 * stake * Math.abs(stop / entry - 1);
  }

  // Which level a price reaches or passes: 'target', 'stop', or null (also
  // null for a bet with no levels).
  function levelHit(direction, target, stop, price) {
    if (target == null || stop == null) return null;
    if (direction === 'down') return price <= target ? 'target' : price >= stop ? 'stop' : null;
    return price >= target ? 'target' : price <= stop ? 'stop' : null;
  }

  // ---------- The game ----------

  function newGame(scenario) {
    const prices = {}, shares = {};
    for (const c of scenario.clubs) { prices[c.key] = c.price; shares[c.key] = 0; }
    return { scenarioId: scenario.id, coins: START_COINS, day: 0, prices, shares, bets: [], nextBetId: 1, log: [] };
  }

  const fail = (error) => ({ ok: false, error });
  const done = (state) => ({ ok: true, state });
  const isWhole = (n) => typeof n === 'number' && Number.isInteger(n);
  const openBet = (state, club) => state.bets.find((b) => b.open && b.club === club);

  // Whole shares at the current price, with trade()'s messages.
  function buy(state, club, qty) {
    if (!isWhole(qty) || qty <= 0 || qty > 1000000) return fail('Quantity must be a whole number greater than zero');
    if (!(club in state.prices)) return fail('Team not found');
    const b = openBet(state, club);
    if (b && b.direction === 'down') return fail('You can\'t buy shares in a club you have an Under bet on');
    const price = state.prices[club];
    const cost = price * qty;
    if (state.coins < cost) return fail('Not enough Fan Coins for this trade');
    const s = structuredClone(state);
    s.coins = round2(s.coins - cost);
    s.shares[club] += qty;
    s.log.push({ type: 'buy', day: s.day, club, qty, price });
    return done(s);
  }

  function sell(state, club, qty) {
    if (!isWhole(qty) || qty <= 0 || qty > 1000000) return fail('Quantity must be a whole number greater than zero');
    if (!(club in state.prices)) return fail('Team not found');
    if (state.shares[club] < qty) return fail('You do not own that many shares');
    const price = state.prices[club];
    const s = structuredClone(state);
    s.coins = round2(s.coins + price * qty);
    s.shares[club] -= qty;
    s.log.push({ type: 'sell', day: s.day, club, qty, price });
    return done(s);
  }

  // An Under ('down') or Over ('up') bet at the current price, with place_bet's
  // checks and messages, in the same order. Levels settle only in playMatchday.
  function placeBet(state, { club, direction, stake, target = null, stop = null }) {
    if (direction !== 'up' && direction !== 'down') return fail('Invalid bet direction');
    if (!(club in state.prices)) return fail('Team not found');
    if (!isWhole(stake) || stake < 1) return fail('Stake must be a whole number of coins, at least 1');
    if (stake > state.coins) return fail('Not enough Fan Coins for this bet');
    if ((target == null) !== (stop == null)) return fail('Set both a target and a stop, or neither');
    if (direction === 'up' && target == null) return fail('Over bets need a target and a stop');
    const price = state.prices[club];
    if (target != null) {
      // Written so NaN and Infinity fail, as in the database.
      if (direction === 'down' && !(target < price && price < stop && stop < Infinity)) {
        return fail('For an Under bet the target must be below the price and the stop above it');
      }
      if (direction === 'up' && !(stop < price && price < target && target < Infinity)) {
        return fail('For an Over bet the target must be above the price and the stop below it');
      }
      if (target < 0.01 || stop < 0.01) return fail('Target and stop must be at least 0.01');
    }
    if (price <= 0) return fail('This club can\'t take bets at a price of 0');
    if (openBet(state, club)) return fail('You already have a bet on this club');
    if (direction === 'down' && state.shares[club] > 0) return fail('You can\'t bet Under on a club you own shares in');

    const s = structuredClone(state);
    const id = s.nextBetId++;
    s.coins = round2(s.coins - stake);
    s.bets.push({ id, club, direction, stake, entry: price, target, stop, open: true, payout: null, closedHow: null });
    s.log.push({ type: 'bet', day: s.day, betId: id });
    return done(s);
  }

  // Closes an open bet at the current price: its value less the early-exit fee
  // when it has levels, never below 0, rounded to 2 dp once (cash_out_bet).
  function cashOut(state, betId) {
    const i = state.bets.findIndex((b) => b.id === betId && b.open);
    if (i < 0) return fail('Bet not found or already closed');
    const s = structuredClone(state);
    const b = s.bets[i];
    const payout = round2(Math.max(0, betValue(b.direction, b.stake, b.entry, s.prices[b.club]) - betFee(b.stake, b.entry, b.stop)));
    Object.assign(b, { open: false, payout, closedHow: 'cashed_out' });
    s.coins = round2(s.coins + payout);
    s.log.push({ type: 'cashout', day: s.day, betId, payout });
    return done(s);
  }

  // Plays the next matchday: each club's price becomes price × (1 + pct/100),
  // rounded to 2 dp and at least 0.01; then every open bet whose target or stop
  // the new price reaches or passes pays out at that price (settle_bets).
  function playMatchday(state, scenario) {
    const md = scenario.matchdays[state.day];
    if (!md) throw new Error('The season is over: every matchday has been played');
    const s = structuredClone(state);
    const results = md.fixtures.map(({ home, away, score, moves }) => ({ home, away, score: [...score], moves: { ...moves } }));
    for (const f of md.fixtures) {
      for (const [club, pct] of Object.entries(f.moves)) {
        s.prices[club] = Math.max(0.01, round2(s.prices[club] * (1 + pct / 100)));
      }
    }
    const settled = [];
    for (const b of s.bets) {
      if (!b.open) continue;
      const price = s.prices[b.club];
      const how = levelHit(b.direction, b.target, b.stop, price);
      if (!how) continue;
      const payout = round2(betValue(b.direction, b.stake, b.entry, price) + (how === 'target' ? betBonus(b.stake, b.entry, b.target) : 0));
      Object.assign(b, { open: false, payout, closedHow: how });
      s.coins = round2(s.coins + payout);
      settled.push({ betId: b.id, how, payout });
    }
    s.day += 1;
    s.log.push({ type: 'matchday', day: s.day, results, settled });
    return { state: s, results, settled };
  }

  // Coins, plus shares and open bets at current prices (no bonus, no fee), as
  // player_value counts them.
  function value(state) {
    let v = state.coins;
    for (const [club, n] of Object.entries(state.shares)) v += n * state.prices[club];
    for (const b of state.bets) if (b.open) v += betValue(b.direction, b.stake, b.entry, state.prices[b.club]);
    return round2(v);
  }

  // The end of a game: final value, % change from the start, the call that made
  // the most (a bet, or a club's shares: sales plus shares still held at the
  // current price, less what they cost), null when nothing made a profit, and
  // how many bets hit their target.
  function summary(state, scenario) {
    const finalValue = value(state);
    const calls = state.bets.map((b) => ({
      club: b.club,
      kind: b.direction === 'down' ? 'under' : 'over',
      profit: round2((b.open ? betValue(b.direction, b.stake, b.entry, state.prices[b.club]) : b.payout) - b.stake),
    }));
    const traded = {};
    for (const e of state.log) {
      if (e.type !== 'buy' && e.type !== 'sell') continue;
      traded[e.club] = (traded[e.club] || 0) + (e.type === 'buy' ? -1 : 1) * e.qty * e.price;
    }
    for (const [club, cash] of Object.entries(traded)) {
      calls.push({ club, kind: 'shares', profit: round2(cash + state.shares[club] * state.prices[club]) });
    }
    let bestCall = null;
    for (const c of calls) if (c.profit > 0 && (!bestCall || c.profit > bestCall.profit)) bestCall = c;
    return {
      finalValue,
      pct: round2((finalValue / START_COINS - 1) * 100),
      bestCall,
      targetsHit: state.bets.filter((b) => b.closedHow === 'target').length,
    };
  }

  // ---------- A random season ----------

  // A small deterministic random source (mulberry32), for tests and replays.
  function seededRandom(seed) {
    let a = seed >>> 0;
    return function () {
      a = (a + 0x6D2B79F5) >>> 0;
      let t = a;
      t = Math.imul(t ^ (t >>> 15), t | 1);
      t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
  }

  const CLUBS = 8, MATCHDAYS = 5;
  const HOME_EDGE = 0.2;    // in strength units (strength runs 0–1)

  // Picks from `weights` (an array of relative weights) and returns the index.
  function pickWeighted(rand, weights) {
    let r = rand() * weights.reduce((t, w) => t + w, 0);
    for (let i = 0; i < weights.length; i++) { r -= weights[i]; if (r < 0) return i; }
    return weights.length - 1;
  }

  // A club key from its name: its letters, lowercased and without accents,
  // made unique with a letter suffix when needed.
  function clubKey(name, taken) {
    const base = name.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z]/g, '') || 'club';
    let key = base;
    for (let i = 0; taken.has(key); i++) key = base + String.fromCharCode(97 + (i % 26)).repeat(Math.floor(i / 26) + 1);
    taken.add(key);
    return key;
  }

  // The first MATCHDAYS rounds of a round-robin (circle method) over the clubs
  // in the order given: no pairing repeats and every club plays once a round.
  // Each fixture's home side is the club with fewer home games so far (a coin
  // toss on a tie), so home and away stay mixed.
  function drawFixtures(keys, rand) {
    const ring = keys.slice(1), homeGames = Object.fromEntries(keys.map((k) => [k, 0]));
    const rounds = [];
    for (let r = 0; r < MATCHDAYS; r++) {
      const order = [keys[0], ...ring];
      const pairs = [];
      for (let i = 0; i < CLUBS / 2; i++) pairs.push([order[i], order[CLUBS - 1 - i]]);
      rounds.push(pairs.map(([x, y]) => {
        const xHome = homeGames[x] < homeGames[y] || (homeGames[x] === homeGames[y] && rand() < 0.5);
        const [home, away] = xHome ? [x, y] : [y, x];
        homeGames[home]++;
        return { home, away };
      }));
      ring.unshift(ring.pop());
    }
    return rounds;
  }

  // A result from the strength gap plus a small home edge: draws about a
  // quarter of the time, fewer when the sides are far apart; the stronger side
  // wins more often but not always. Scores 0–5 per side.
  function playResult(rand, homeStrength, awayStrength) {
    const gap = homeStrength - awayStrength + HOME_EDGE;
    const pDraw = 0.3 * (1 - 0.4 * Math.min(1, Math.abs(gap)));
    const pHome = (1 - pDraw) / (1 + Math.exp(-1.3 * gap));
    const r = rand();
    if (r >= pHome && r < pHome + pDraw) {
      const g = pickWeighted(rand, [30, 40, 22, 8]);
      return [g, g];
    }
    const loser = pickWeighted(rand, [45, 35, 15, 5]);
    const winner = Math.min(5, loser + 1 + pickWeighted(rand, [50, 30, 15, 5]));
    return r < pHome ? [winner, loser] : [loser, winner];
  }

  // Price moves in the real game's style: judged by whether the result was
  // expected from the current prices, amplified a little by the margin, never
  // mirror images, with a little randomness. Winners gain at least 0.5%,
  // losers lose at least 0.5%, draws stay within ±2%.
  function priceMoves(rand, score, homePrice, awayPrice) {
    const [h, a] = score;
    const noise = () => 0.85 + 0.3 * rand();
    if (h === a) {
      // The cheaper side gains a little, the dearer side loses a little.
      const gap = Math.min(1, Math.abs(Math.log(homePrice / awayPrice)) / Math.log(4));
      const tilt = homePrice === awayPrice ? 0 : 0.2 + 1.2 * gap;
      const jitter = () => (rand() - 0.5) * 0.6;
      const homeSign = homePrice < awayPrice ? 1 : -1;
      const clampDraw = (x) => round2(Math.max(-2, Math.min(2, x))) || 0;   // never -0, which JSON loses
      return [clampDraw(homeSign * tilt + jitter()), clampDraw(-homeSign * tilt + jitter())];
    }
    const homeWon = h > a;
    const [winnerPrice, loserPrice] = homeWon ? [homePrice, awayPrice] : [awayPrice, homePrice];
    const gap = Math.min(1, Math.abs(Math.log(winnerPrice / loserPrice)) / Math.log(4));
    const upset = winnerPrice < loserPrice;
    const margin = 1 + 0.12 * (Math.abs(h - a) - 1);
    const up = upset ? 4 + 8 * gap : 1 + 3 * (1 - gap);
    const down = upset ? 3 + 5 * gap : 1.5 + 2 * (1 - gap);
    const winner = round2(Math.min(20, Math.max(0.5, up * margin * noise())));
    const loser = round2(-Math.min(20, Math.max(0.5, down * margin * noise())));
    return homeWon ? [winner, loser] : [loser, winner];
  }

  // A brand-new season of CLUBS clubs drawn from `clubPool` and MATCHDAYS
  // matchdays, using only `rand` for randomness. Each club has a hidden
  // strength that sets both its starting price and its odds; the strength is
  // not in the result, which is plain JSON in the shape playMatchday plays.
  function generateSeason(clubPool, rand = Math.random) {
    const pool = [...new Set(clubPool)];
    if (pool.length < CLUBS) throw new Error('A season needs at least ' + CLUBS + ' different club names');
    for (let i = 0; i < CLUBS; i++) {
      const j = i + Math.floor(rand() * (pool.length - i));
      [pool[i], pool[j]] = [pool[j], pool[i]];
    }
    const taken = new Set(), strength = {}, prices = {};
    const clubs = pool.slice(0, CLUBS).map((name) => {
      const key = clubKey(name, taken);
      strength[key] = rand();
      const price = round2(Math.max(10, Math.min(120, 10 + 110 * strength[key] + (rand() - 0.5) * 40)));
      prices[key] = price;
      return { key, name, price };
    });

    const matchdays = drawFixtures(clubs.map((c) => c.key), rand).map((pairs) => {
      const fixtures = pairs.map(({ home, away }) => {
        const score = playResult(rand, strength[home], strength[away]);
        const [hm, am] = priceMoves(rand, score, prices[home], prices[away]);
        return { home, away, score, moves: { [home]: hm, [away]: am } };
      });
      // Move prices as playMatchday will, so the next matchday judges upsets
      // by the prices players will see.
      for (const f of fixtures) {
        for (const [club, pct] of Object.entries(f.moves)) prices[club] = Math.max(0.01, round2(prices[club] * (1 + pct / 100)));
      }
      return { fixtures };
    });

    const id = Array.from({ length: 8 }, () => '0123456789abcdefghijklmnopqrstuvwxyz'[Math.floor(rand() * 36)]).join('');
    return { id, clubs, matchdays };
  }

  globalThis.PitchPractice = {
    round2, betValue, betBonus, betFee, levelHit,
    newGame, buy, sell, placeBet, cashOut, playMatchday, value, summary,
    seededRandom, generateSeason,
  };
})();
