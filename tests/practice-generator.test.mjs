// The practice season generator (practice.js generateSeason): a brand-new
// random 8-club, 5-matchday season every game, built from practice/clubs.json.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

await import('../practice.js');
const P = globalThis.PitchPractice;
const POOL = JSON.parse(readFileSync(new URL('../practice/clubs.json', import.meta.url), 'utf8'));

const SEEDS = Array.from({ length: 500 }, (_, i) => i * 7919 + 1);
const SEASONS = SEEDS.map((seed) => P.generateSeason(POOL, P.seededRandom(seed)));
const is2dp = (x) => Math.abs(x * 100 - Math.round(x * 100)) < 1e-6;

// Replays a season with the engine; for every fixture, the clubs' prices just
// before it was played.
function replay(scenario) {
  let state = P.newGame(scenario);
  const played = [];
  for (const md of scenario.matchdays) {
    for (const f of md.fixtures) played.push({ f, before: { ...state.prices } });
    state = P.playMatchday(state, scenario).state;
  }
  return { state, played };
}

test('the club pool: at least 40 distinct made-up names', () => {
  assert.ok(Array.isArray(POOL));
  assert.ok(POOL.length >= 40, 'only ' + POOL.length + ' names');
  for (const n of POOL) assert.ok(typeof n === 'string' && n.trim() === n && n.length > 0, JSON.stringify(n));
  const lower = POOL.map((n) => n.toLowerCase());
  assert.equal(new Set(lower).size, POOL.length, 'duplicate names');
});

test('seededRandom is deterministic and in [0, 1)', () => {
  const a = P.seededRandom(42), b = P.seededRandom(42), c = P.seededRandom(43);
  const xs = Array.from({ length: 1000 }, () => a());
  assert.deepEqual(Array.from({ length: 1000 }, () => b()), xs);
  assert.notDeepEqual(Array.from({ length: 1000 }, () => c()), xs);
  for (const x of xs) assert.ok(x >= 0 && x < 1);
});

test('the same seed gives the same season; different seeds differ', () => {
  assert.deepEqual(P.generateSeason(POOL, P.seededRandom(123)), P.generateSeason(POOL, P.seededRandom(123)));
  assert.notDeepEqual(SEASONS[0], SEASONS[1]);
  assert.equal(new Set(SEASONS.map((s) => JSON.stringify(s))).size, SEASONS.length);
});

test('every season has the shape the engine plays', () => {
  for (const s of SEASONS) {
    assert.deepEqual(JSON.parse(JSON.stringify(s)), s, 'JSON-serialisable');
    assert.deepEqual(Object.keys(s).sort(), ['clubs', 'id', 'matchdays'], 'no hidden strength or extras');
    assert.ok(typeof s.id === 'string' && s.id.length >= 4 && s.id.length <= 12);

    assert.equal(s.clubs.length, 8);
    const keys = s.clubs.map((c) => c.key);
    assert.equal(new Set(keys).size, 8, 'keys unique');
    assert.equal(new Set(s.clubs.map((c) => c.name)).size, 8, 'names distinct');
    for (const c of s.clubs) {
      assert.deepEqual(Object.keys(c).sort(), ['key', 'name', 'price']);
      assert.ok(POOL.includes(c.name), c.name);
      assert.match(c.key, /^[a-z]+$/);
      assert.ok(c.price >= 10 && c.price <= 120 && is2dp(c.price), 'price ' + c.price);
    }

    assert.equal(s.matchdays.length, 5);
    const pairs = new Set(), home = Object.fromEntries(keys.map((k) => [k, 0]));
    for (const md of s.matchdays) {
      assert.deepEqual(Object.keys(md), ['fixtures']);
      assert.equal(md.fixtures.length, 4);
      const today = md.fixtures.flatMap((f) => [f.home, f.away]);
      assert.deepEqual([...today].sort(), [...keys].sort(), 'each club exactly once per matchday');
      for (const f of md.fixtures) {
        assert.deepEqual(Object.keys(f).sort(), ['away', 'home', 'moves', 'score']);
        const pair = [f.home, f.away].sort().join('|');
        assert.ok(!pairs.has(pair), 'pairing repeated: ' + pair);
        pairs.add(pair);
        home[f.home]++;
        assert.equal(f.score.length, 2);
        for (const g of f.score) assert.ok(Number.isInteger(g) && g >= 0 && g <= 5, 'score ' + f.score);
        assert.deepEqual(Object.keys(f.moves).sort(), [f.home, f.away].sort());
        for (const pct of Object.values(f.moves)) {
          assert.ok(Number.isFinite(pct) && Math.abs(pct) <= 25 && is2dp(pct), 'move ' + pct);
        }
      }
    }
    for (const [k, n] of Object.entries(home)) assert.ok(n >= 1 && n <= 4, k + ' home ' + n + ' of 5');
  }
});

test('moves follow the result: winners up, losers down, draws small', () => {
  for (const s of SEASONS) {
    for (const md of s.matchdays) {
      for (const { home, away, score: [h, a], moves } of md.fixtures) {
        if (h === a) {
          assert.ok(Math.abs(moves[home]) <= 2 && Math.abs(moves[away]) <= 2, 'draw moves ' + JSON.stringify(moves));
        } else {
          const [w, l] = h > a ? [home, away] : [away, home];
          assert.ok(moves[w] >= 0.5, 'winner move ' + moves[w]);
          assert.ok(moves[l] <= -0.5, 'loser move ' + moves[l]);
        }
      }
    }
  }
});

test('playMatchday replays every season; prices stay above 0.01', () => {
  for (const s of SEASONS) {
    const { state } = replay(s);
    assert.equal(state.day, 5);
    for (const p of Object.values(state.prices)) assert.ok(p > 0.01, 'price ' + p);
  }
});

test('results: draws about a quarter, the favourite wins about 60% of decisive games', () => {
  let games = 0, draws = 0, favWins = 0, favLosses = 0, homeWins = 0, awayWins = 0;
  const totals = new Map();
  for (const s of SEASONS) {
    // The starting price reflects the hidden strength, so it stands in for it.
    const start = Object.fromEntries(s.clubs.map((c) => [c.key, c.price]));
    for (const md of s.matchdays) {
      for (const { home, away, score: [h, a] } of md.fixtures) {
        games++;
        totals.set(h + a, (totals.get(h + a) || 0) + 1);
        if (h === a) { draws++; continue; }
        if (h > a) homeWins++; else awayWins++;
        if (start[home] === start[away]) continue;
        const favHome = start[home] > start[away];
        if ((h > a) === favHome) favWins++; else favLosses++;
      }
    }
  }
  const drawRate = draws / games;
  assert.ok(drawRate >= 0.15 && drawRate <= 0.35, 'draw rate ' + drawRate);
  // Like real football: the favourite wins more often, but far from always.
  const favShare = favWins / (favWins + favLosses);
  assert.ok(favShare >= 0.52 && favShare <= 0.68, `favourites won ${favWins}, lost ${favLosses}`);
  assert.ok(homeWins > awayWins, `home wins ${homeWins}, away wins ${awayWins}`);
  // Mostly low-scoring, with the odd goal-fest.
  const low = [0, 1, 2, 3, 4].reduce((n, t) => n + (totals.get(t) || 0), 0);
  assert.ok(low / games > 0.75, 'low-scoring share ' + low / games);
});

test('upsets (the cheaper club wins) move more than ordinary wins', () => {
  const upset = [], ordinary = [];
  for (const s of SEASONS) {
    for (const { f: { home, away, score: [h, a], moves }, before } of replay(s).played) {
      if (h === a || before[home] === before[away]) continue;
      const [w, l] = h > a ? [home, away] : [away, home];
      (before[w] < before[l] ? upset : ordinary).push({ w: moves[w], l: moves[l] });
    }
  }
  const mean = (xs) => xs.reduce((t, x) => t + x, 0) / xs.length;
  assert.ok(upset.length > 200 && ordinary.length > 200);
  assert.ok(mean(upset.map((m) => m.w)) > mean(ordinary.map((m) => m.w)) * 1.5, 'winner moves');
  assert.ok(mean(upset.map((m) => -m.l)) > mean(ordinary.map((m) => -m.l)), 'loser moves');
  // Not mirror images, and not all the same: there is some randomness.
  assert.ok(new Set(ordinary.map((m) => m.w)).size > 100);
  assert.ok(ordinary.filter((m) => m.w !== -m.l).length > ordinary.length * 0.9);
});

test('generateSeason needs 8 names and uses only the given random source', () => {
  assert.throws(() => P.generateSeason(POOL.slice(0, 7), P.seededRandom(1)), /8/);
  const orig = Math.random;
  Math.random = () => { throw new Error('Math.random used'); };
  try { P.generateSeason(POOL, P.seededRandom(9)); } finally { Math.random = orig; }
  // Keys stay letters-only and unique even for awkward names.
  const odd = ['São Tomé', 'Sao Tome', 'SÃO TOMÉ!', '1909', 'Ünïon', 'Union', 'A.B.', 'AB'];
  const s = P.generateSeason(odd, P.seededRandom(5));
  const keys = s.clubs.map((c) => c.key);
  assert.equal(new Set(keys).size, 8);
  for (const k of keys) assert.match(k, /^[a-z]+$/);
});
