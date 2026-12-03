// The practice engine (practice.js): the real game's bet maths and rules,
// played on a made-up mini-season with pretend coins.
import { test } from 'node:test';
import assert from 'node:assert/strict';

await import('../practice.js');
const P = globalThis.PitchPractice;

// Two matchdays: Alpha 70 -> 60 -> 92, Beta 50 -> 55 -> 0.01 (floored),
// Gamma 10 -> 9 -> 9.9, Delta 40 -> 40 -> 36.
const SCENARIO = {
  id: 't1',
  title: 'Test season',
  league: 'Test League',
  clubs: [
    { key: 'alp', name: 'Alpha', price: 70 },
    { key: 'bet', name: 'Beta', price: 50 },
    { key: 'gam', name: 'Gamma', price: 10 },
    { key: 'del', name: 'Delta', price: 40 },
  ],
  matchdays: [
    { fixtures: [
      { home: 'alp', away: 'bet', score: [0, 1], moves: { alp: (60 / 70 - 1) * 100, bet: 10 } },
      { home: 'gam', away: 'del', score: [1, 1], moves: { gam: -10, del: 0 } },
    ] },
    { fixtures: [
      { home: 'bet', away: 'gam', score: [0, 5], moves: { bet: -100, gam: 10 } },
      { home: 'del', away: 'alp', score: [0, 3], moves: { del: -10, alp: (92 / 60 - 1) * 100 } },
    ] },
  ],
};

const ok = (r) => { assert.equal(r.error, undefined, 'unexpected error: ' + r.error); assert.equal(r.ok, true); return r.state; };
const refused = (r, msg) => assert.deepEqual(r, { ok: false, error: msg });
const fresh = () => P.newGame(SCENARIO);

test('the shared formulas give the real game numbers', () => {
  assert.equal(P.round2(P.betValue('down', 100, 70, 60) + P.betBonus(100, 70, 60)), 128.57);
  assert.equal(P.round2(P.betValue('down', 100, 70, 92)), 68.57);
  assert.equal(P.round2(P.betValue('down', 100, 70, 70) - P.betFee(100, 70, 85)), 89.29);
  assert.equal(P.betBonus(100, 70, 140), 25, 'bonus capped at a quarter of the stake');
  assert.equal(P.betBonus(100, 70, null), 0);
  assert.equal(P.betFee(100, 70, null), 0);
  assert.equal(P.betValue('down', 100, 70, 200), 0, 'Under never below 0');
  assert.equal(P.round2(P.betValue('up', 100, 70, 140)), 200);
  assert.equal(P.round2(1.005), 1.01);
  assert.equal(P.levelHit('down', 60, 85, 60), 'target');
  assert.equal(P.levelHit('down', 60, 85, 92), 'stop');
  assert.equal(P.levelHit('down', 60, 85, 70), null);
  assert.equal(P.levelHit('up', 140, 60, 150), 'target');
  assert.equal(P.levelHit('up', 140, 60, 60), 'stop');
  assert.equal(P.levelHit('down', null, null, 1), null, 'no levels never settles');
});

test('newGame starts with 2,000 coins at the scenario prices', () => {
  const s = fresh();
  assert.equal(s.scenarioId, 't1');
  assert.equal(s.coins, 2000);
  assert.equal(s.day, 0);
  assert.deepEqual(s.prices, { alp: 70, bet: 50, gam: 10, del: 40 });
  assert.deepEqual(s.shares, { alp: 0, bet: 0, gam: 0, del: 0 });
  assert.deepEqual(s.bets, []);
  assert.deepEqual(s.log, []);
  assert.equal(P.value(s), 2000);
});

test('buy and sell move coins at the current price and never touch the input', () => {
  const s0 = fresh();
  const s1 = ok(P.buy(s0, 'alp', 3));
  assert.equal(s1.coins, 1790);
  assert.equal(s1.shares.alp, 3);
  assert.equal(s0.coins, 2000, 'input unchanged');
  assert.equal(s0.shares.alp, 0, 'input unchanged');
  const s2 = ok(P.sell(s1, 'alp', 2));
  assert.equal(s2.coins, 1930);
  assert.equal(s2.shares.alp, 1);
  assert.equal(P.value(s2), 2000);

  refused(P.buy(s0, 'alp', 29), 'Not enough Fan Coins for this trade');
  assert.equal(ok(P.buy(s0, 'gam', 200)).coins, 0, 'spending every coin is fine');
  refused(P.sell(s1, 'alp', 4), 'You do not own that many shares');
  refused(P.sell(s0, 'alp', 1), 'You do not own that many shares');
  for (const q of [0, -1, 1.5, NaN, Infinity, '2']) {
    refused(P.buy(s0, 'alp', q), 'Quantity must be a whole number greater than zero');
    refused(P.sell(s1, 'alp', q), 'Quantity must be a whole number greater than zero');
  }
  refused(P.buy(s0, 'zzz', 1), 'Team not found');
});

test('placing a bet takes the stake and records the entry price', () => {
  const s0 = fresh();
  const s1 = ok(P.placeBet(s0, { club: 'alp', direction: 'down', stake: 100, target: 60, stop: 85 }));
  assert.equal(s1.coins, 1900);
  assert.deepEqual(s1.bets, [{ id: 1, club: 'alp', direction: 'down', stake: 100, entry: 70,
    target: 60, stop: 85, open: true, payout: null, closedHow: null }]);
  assert.deepEqual(s0.bets, [], 'input unchanged');
  assert.equal(P.value(s1), 2000, 'a bet is worth its stake at the entry price');
  const s2 = ok(P.placeBet(s1, { club: 'bet', direction: 'up', stake: 50, target: 60, stop: 40 }));
  assert.equal(s2.bets[1].id, 2, 'ids count up');
  const s3 = ok(P.placeBet(s2, { club: 'gam', direction: 'down', stake: 10 }));
  assert.equal(s3.bets[2].target, null, 'Under levels are optional');
  assert.equal(s3.bets[2].stop, null);
});

test('every refusal uses the real game message', () => {
  const s0 = fresh();
  const bet = (o, s = s0) => P.placeBet(s, { club: 'alp', direction: 'down', stake: 100, ...o });
  for (const stake of [0, 0.5, 1.5, -3, NaN, Infinity, null, '10']) {
    refused(bet({ stake }), 'Stake must be a whole number of coins, at least 1');
  }
  refused(bet({ stake: 2001 }), 'Not enough Fan Coins for this bet');
  refused(bet({ direction: 'sideways' }), 'Invalid bet direction');
  refused(bet({ club: 'zzz' }), 'Team not found');
  refused(bet({ target: 60 }), 'Set both a target and a stop, or neither');
  refused(bet({ stop: 85 }), 'Set both a target and a stop, or neither');
  refused(bet({ direction: 'up' }), 'Over bets need a target and a stop');
  const UNDER_SIDES = 'For an Under bet the target must be below the price and the stop above it';
  const OVER_SIDES = 'For an Over bet the target must be above the price and the stop below it';
  refused(bet({ target: 75, stop: 85 }), UNDER_SIDES);
  refused(bet({ target: 60, stop: 65 }), UNDER_SIDES);
  refused(bet({ target: 70, stop: 85 }), UNDER_SIDES);
  refused(bet({ target: 60, stop: Infinity }), UNDER_SIDES);
  refused(bet({ target: NaN, stop: 85 }), UNDER_SIDES);
  refused(bet({ direction: 'up', target: 65, stop: 60 }), OVER_SIDES);
  refused(bet({ direction: 'up', target: 80, stop: 75 }), OVER_SIDES);
  refused(bet({ direction: 'up', target: Infinity, stop: 60 }), OVER_SIDES);
  refused(bet({ target: 0.001, stop: 85 }), 'Target and stop must be at least 0.01');

  const withBet = ok(bet({}));
  refused(bet({}, withBet), 'You already have a bet on this club');
  refused(bet({ direction: 'up', target: 80, stop: 60 }, withBet), 'You already have a bet on this club');

  const withShares = ok(P.buy(s0, 'alp', 1));
  refused(bet({}, withShares), 'You can\'t bet Under on a club you own shares in');
  ok(bet({ direction: 'up', target: 80, stop: 60 }, withShares));
  refused(P.buy(withBet, 'alp', 1), 'You can\'t buy shares in a club you have an Under bet on');
  ok(P.sell(ok(P.buy(s0, 'alp', 1)), 'alp', 1));

  refused(P.cashOut(s0, 1), 'Bet not found or already closed');
  const cashed = ok(P.cashOut(withBet, 1));
  refused(P.cashOut(cashed, 1), 'Bet not found or already closed');
  ok(bet({}, cashed));
});

test('cashing out early with levels pays the value less the fee', () => {
  const s1 = ok(P.placeBet(fresh(), { club: 'alp', direction: 'down', stake: 100, target: 60, stop: 85 }));
  const s2 = ok(P.cashOut(s1, 1));
  assert.equal(s2.coins, 1989.29);
  assert.deepEqual(s2.bets[0], { ...s1.bets[0], open: false, payout: 89.29, closedHow: 'cashed_out' });
  assert.equal(s1.bets[0].open, true, 'input unchanged');
  // Without levels there is no fee.
  const s3 = ok(P.placeBet(fresh(), { club: 'alp', direction: 'down', stake: 100 }));
  assert.equal(ok(P.cashOut(s3, 1)).coins, 2000);
});

test('a matchday moves prices, floors at 0.01 and settles levels at the new price', () => {
  let s = fresh();
  s = ok(P.placeBet(s, { club: 'alp', direction: 'down', stake: 100, target: 60, stop: 85 }));
  s = ok(P.placeBet(s, { club: 'bet', direction: 'up', stake: 100, target: 200, stop: 20 }));
  s = ok(P.buy(s, 'gam', 10));
  const before = structuredClone(s);

  const d1 = P.playMatchday(s, SCENARIO);
  assert.deepEqual(s, before, 'input unchanged');
  assert.equal(d1.state.day, 1);
  assert.deepEqual(d1.state.prices, { alp: 60, bet: 55, gam: 9, del: 40 });
  assert.deepEqual(d1.results, SCENARIO.matchdays[0].fixtures.map(({ home, away, score, moves }) => ({ home, away, score, moves })));
  assert.deepEqual(d1.settled, [{ betId: 1, how: 'target', payout: 128.57 }]);
  assert.equal(d1.state.coins, 1828.57);
  assert.deepEqual(d1.state.bets[0], { ...s.bets[0], open: false, payout: 128.57, closedHow: 'target' });
  assert.equal(d1.state.bets[1].open, true, 'Over not at a level yet');

  const d2 = P.playMatchday(d1.state, SCENARIO);
  assert.equal(d2.state.day, 2);
  assert.deepEqual(d2.state.prices, { alp: 92, bet: 0.01, gam: 9.9, del: 36 });
  assert.deepEqual(d2.settled, [{ betId: 2, how: 'stop', payout: 0.02 }]);
  assert.throws(() => P.playMatchday(d2.state, SCENARIO), /season is over/);
});

test('an Under passing its stop pays the value at the new price', () => {
  // Alpha goes 70 -> 60 -> 92: an Under placed at 60 with stop 85 is stopped at 92.
  let s = P.playMatchday(fresh(), SCENARIO).state;
  s = ok(P.placeBet(s, { club: 'alp', direction: 'down', stake: 100, target: 50, stop: 85 }));
  const { settled } = P.playMatchday(s, SCENARIO);
  assert.deepEqual(settled, [{ betId: 1, how: 'stop', payout: P.round2(100 * (2 - 92 / 60)) }]);
  // The brief's example: Under 100 at 70, stop 85, price 92 pays 68.57.
  assert.equal(P.round2(P.betValue('down', 100, 70, 92)), 68.57);
});

test('value and summary', () => {
  let s = fresh();
  s = ok(P.buy(s, 'gam', 100));                                                   // 1000 coins in Gamma at 10
  s = ok(P.placeBet(s, { club: 'alp', direction: 'down', stake: 100, target: 60, stop: 85 }));
  s = ok(P.placeBet(s, { club: 'del', direction: 'down', stake: 100 }));          // no levels: stays open
  s = P.playMatchday(s, SCENARIO).state;                                         // Gamma 9, Alpha target hit
  s = ok(P.sell(s, 'gam', 50));                                                   // +450
  s = P.playMatchday(s, SCENARIO).state;                                         // Gamma 9.9, Delta 36
  // coins 2000 - 1000 - 100 - 100 + 128.57 + 450 = 1378.57; 50 Gamma at 9.9 = 495;
  // Delta Under at 36: 100 × (2 − 36/40) = 110.
  assert.equal(P.value(s), 1983.57);
  const sum = P.summary(s, SCENARIO);
  assert.deepEqual(sum, {
    finalValue: 1983.57,
    pct: -0.82,
    bestCall: { club: 'alp', kind: 'under', profit: 28.57 },
    targetsHit: 1,
  });
  assert.equal(P.summary(fresh(), SCENARIO).bestCall, null, 'no calls, no best call');
  // Shares can be the best call: Gamma bought at 9, held to 9.9.
  let g = P.playMatchday(fresh(), SCENARIO).state;
  g = ok(P.buy(g, 'gam', 100));
  g = P.playMatchday(g, SCENARIO).state;
  assert.deepEqual(P.summary(g, SCENARIO).bestCall, { club: 'gam', kind: 'shares', profit: 90 });
});

test('state is JSON-serialisable and round-trips', () => {
  let s = fresh();
  s = ok(P.buy(s, 'gam', 5));
  s = ok(P.placeBet(s, { club: 'alp', direction: 'down', stake: 100, target: 60, stop: 85 }));
  s = P.playMatchday(s, SCENARIO).state;
  s = ok(P.placeBet(s, { club: 'del', direction: 'up', stake: 30, target: 50, stop: 30 }));
  const back = JSON.parse(JSON.stringify(s));
  assert.deepEqual(back, s);
  // The engine carries on from the round-tripped state the same way.
  assert.deepEqual(P.playMatchday(back, SCENARIO), P.playMatchday(s, SCENARIO));
  assert.deepEqual(P.cashOut(back, 2), P.cashOut(s, 2));
});
