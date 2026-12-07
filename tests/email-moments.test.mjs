import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildMoments, worthSending, MILESTONES } from '../email-moments.js';

const NOW = new Date('2026-12-07T07:00:00Z');
const DAY = 86400000;
const ago = (days) => new Date(NOW.getTime() - days * DAY).toISOString().replace(/\.\d{3}Z$/, 'Z');

function holding(team, chg, extra = {}) {
  return { team, league: 'Premier League', shares: 10, price: 10, price_week_ago: 10, chg_week_pct: chg, closed: false, ...extra };
}

function facts(over = {}) {
  return {
    display_name: 'Sam',
    last_seen_at: ago(1),
    value_now: 2100,
    holdings: [holding('Chelsea', 2)],
    fixtures: [],
    leagues: [],
    kickabout_won_today: 4,
    best_value_before: 2000,
    ...over,
  };
}

const kinds = (ms) => ms.map((m) => m.kind);

test('nothing happening: no moments and not worth sending', () => {
  const ms = buildMoments(facts(), 'recap', NOW);
  assert.deepEqual(ms, []);
  assert.equal(worthSending(ms), false);
});

test('a holding up 11.7% is a big mover', () => {
  const ms = buildMoments(facts({ holdings: [holding('Chelsea', 11.7)] }), 'recap', NOW);
  const m = ms.find((x) => x.kind === 'big_mover');
  assert.equal(m.team, 'Chelsea');
  assert.equal(m.pct, 11.7);
  assert.equal(worthSending(ms), true);
});

test('at most two big movers, biggest first, never a closed club', () => {
  const ms = buildMoments(facts({ holdings: [
    holding('A', 10), holding('B', -25), holding('C', 15), holding('D', 40, { closed: true }),
  ] }), 'recap', NOW);
  assert.deepEqual(ms.filter((m) => m.kind === 'big_mover').map((m) => [m.team, m.pct]), [['B', -25], ['C', 15]]);
});

test('away 9 days comes first, with the portfolio change', () => {
  const ms = buildMoments(facts({
    last_seen_at: ago(9),
    holdings: [holding('Chelsea', 11.7, { shares: 10, price: 12.4, price_week_ago: 11.1 }),
               holding('Spurs', 0, { shares: 5, price: 8, price_week_ago: 8 })],
  }), 'recap', NOW);
  assert.equal(ms[0].kind, 'away');
  assert.equal(ms[0].days, 9);
  // (124 + 40) / (111 + 40) - 1 = 8.6%
  assert.equal(ms[0].chg_pct, 8.6);
});

test('never seen counts as away with days null; no holdings gives chg_pct null', () => {
  const ms = buildMoments(facts({ last_seen_at: null, holdings: [] }), 'preview', NOW);
  const m = ms.find((x) => x.kind === 'away');
  assert.equal(m.days, null);
  assert.equal(m.chg_pct, null);
});

test('away alone with no holdings is not worth an email', () => {
  const ms = buildMoments(facts({ last_seen_at: ago(9), holdings: [] }), 'recap', NOW);
  assert.deepEqual(kinds(ms), ['away']);
  assert.equal(ms[0].chg_pct, null);
  assert.equal(worthSending(ms), false);
  // With holdings it is: it says how their shares did.
  const held = buildMoments(facts({ last_seen_at: ago(9) }), 'recap', NOW);
  assert.deepEqual(kinds(held), ['away']);
  assert.equal(worthSending(held), true);
  // Away with nothing to say still goes when something else happened.
  const busy = buildMoments(facts({ last_seen_at: ago(9), holdings: [], fixtures: [
    { team: 'Chelsea', opponent: 'Arsenal', home: true, kickoff: '2026-12-12T15:00:00Z', competition: 'PL', match_id: 'm1' },
  ] }), 'recap', NOW);
  assert.equal(worthSending(busy), true);
});

test('away needs at least 7 days', () => {
  assert.ok(!kinds(buildMoments(facts({ last_seen_at: ago(6.9) }), 'recap', NOW)).includes('away'));
  assert.ok(kinds(buildMoments(facts({ last_seen_at: ago(7) }), 'recap', NOW)).includes('away'));
});

function scoredLeague(over = {}) {
  return { name: 'Sunday League', members: 6, week_end: '2026-12-06', void: false,
           my_rank: 2, my_pct: 3.1, above: { name: 'Jake', pct: 3.5 }, below: { name: 'Ali', pct: 1 },
           potw: ['Jake'], ...over };
}

test('Player of the Week comes first', () => {
  const ms = buildMoments(facts({
    last_seen_at: ago(9),
    leagues: [scoredLeague({ my_rank: 1, my_pct: 4.2, above: null, potw: ['Sam'] })],
  }), 'recap', NOW);
  assert.equal(ms[0].kind, 'potw');
  assert.equal(ms[0].league, 'Sunday League');
  assert.equal(ms[0].pct, 4.2);
});

test('league finish and rival from a scored league', () => {
  const ms = buildMoments(facts({ leagues: [scoredLeague()] }), 'recap', NOW);
  assert.deepEqual(kinds(ms), ['league_finish', 'rival']);
  assert.deepEqual(ms[0], { kind: 'league_finish', priority: 90, league: 'Sunday League', rank: 2, of: 6, pct: 3.1 });
  assert.deepEqual(ms[1], { kind: 'rival', priority: 80, league: 'Sunday League', name: 'Jake', gap: 0.4 });
});

test('no rival line when tied with the member above, or the gap rounds to 0.0', () => {
  const tied = buildMoments(facts({ leagues: [scoredLeague({ my_rank: 1, my_pct: 3.5, above: { name: 'Jake', pct: 3.5 }, potw: ['Jake', 'Sam'] })] }), 'preview', NOW);
  assert.ok(!kinds(tied).includes('rival'));
  const tiny = buildMoments(facts({ leagues: [scoredLeague({ my_pct: 3.46, above: { name: 'Jake', pct: 3.49 } })] }), 'preview', NOW);
  assert.ok(!kinds(tiny).includes('rival'));
  const small = buildMoments(facts({ leagues: [scoredLeague({ my_pct: 3.4, above: { name: 'Jake', pct: 3.5 } })] }), 'preview', NOW);
  assert.deepEqual(small.find((m) => m.kind === 'rival'), { kind: 'rival', priority: 80, league: 'Sunday League', name: 'Jake', gap: 0.1 });
});

test('a void week gives no league finish or Player of the Week', () => {
  const ms = buildMoments(facts({ leagues: [scoredLeague({ void: true, my_rank: 1, potw: ['Sam'], above: null })] }), 'recap', NOW);
  assert.deepEqual(ms, []);
});

test('no week score: no league moments', () => {
  const ms = buildMoments(facts({ leagues: [scoredLeague({ my_rank: null, my_pct: null, above: null, below: null })] }), 'recap', NOW);
  assert.deepEqual(ms, []);
});

test('before the season: leagues with only name and members give no league moments', () => {
  const ms = buildMoments(facts({ leagues: [{ name: 'Sunday League', members: 4 }] }), 'recap', NOW);
  assert.deepEqual(ms, []);
  assert.deepEqual(buildMoments(facts({ leagues: [{ name: 'Sunday League', members: 4 }] }), 'preview', NOW), []);
});

test('milestone: highest round number passed since the week before', () => {
  assert.deepEqual(MILESTONES, [3000, 5000, 10000, 20000, 50000]);
  const ms = buildMoments(facts({ value_now: 3100, best_value_before: 2900 }), 'recap', NOW);
  assert.deepEqual(ms.find((m) => m.kind === 'milestone'), { kind: 'milestone', priority: 75, amount: 3000 });
  const big = buildMoments(facts({ value_now: 10500, best_value_before: 2900 }), 'recap', NOW);
  assert.equal(big.find((m) => m.kind === 'milestone').amount, 10000);
  const none = buildMoments(facts({ value_now: 3100, best_value_before: 3050 }), 'recap', NOW);
  assert.ok(!kinds(none).includes('milestone'));
  assert.ok(!kinds(buildMoments(facts({ value_now: 3100, best_value_before: 2900 }), 'preview', NOW)).includes('milestone'));
});

test('preview: high in a league with a falling club is shaky', () => {
  const ms = buildMoments(facts({
    leagues: [scoredLeague({ my_rank: 2 })],
    holdings: [holding('Chelsea', -6), holding('Spurs', 1)],
  }), 'preview', NOW);
  assert.deepEqual(ms.find((m) => m.kind === 'shaky'), { kind: 'shaky', priority: 65, league: 'Sunday League', team: 'Chelsea', pct: -6 });
  assert.ok(!kinds(ms).includes('league_finish'));
  assert.ok(!kinds(buildMoments(facts({
    leagues: [scoredLeague({ my_rank: 4 })], holdings: [holding('Chelsea', -6)],
  }), 'preview', NOW)).includes('shaky'));
});

test('preview: kickabout left, but kickabout alone is not worth sending', () => {
  const ms = buildMoments(facts({ kickabout_won_today: 1 }), 'preview', NOW);
  assert.deepEqual(ms, [{ kind: 'kickabout', priority: 30, left: 3 }]);
  assert.equal(worthSending(ms), false);
  assert.ok(!kinds(buildMoments(facts({ kickabout_won_today: 1 }), 'recap', NOW)).includes('kickabout'));
});

test('fixtures: one game per match, even when both clubs are held', () => {
  const ms = buildMoments(facts({ fixtures: [
    { team: 'Arsenal', opponent: 'Chelsea', home: false, kickoff: '2026-12-12T15:00:00Z', competition: 'PL' },
    { team: 'Chelsea', opponent: 'Arsenal', home: true, kickoff: '2026-12-12T15:00:00Z', competition: 'PL' },
    { team: 'Spurs', opponent: 'Leeds', home: true, kickoff: '2026-12-12T15:00:00Z', competition: 'PL' },
  ] }), 'recap', NOW);
  const f = ms.find((m) => m.kind === 'fixtures');
  assert.deepEqual(f.games, [
    { team: 'Arsenal', opponent: 'Chelsea', home: false, kickoff: '2026-12-12T15:00:00Z', teams: ['Arsenal', 'Chelsea'] },
    { team: 'Spurs', opponent: 'Leeds', home: true, kickoff: '2026-12-12T15:00:00Z', teams: ['Spurs'] },
  ]);
  assert.equal(f.priority, 60);
});

test('fixtures: one game per match_id, even when the feed spells the clubs differently', () => {
  const ms = buildMoments(facts({ fixtures: [
    { team: 'Arsenal', opponent: 'Chelsea FC', home: false, kickoff: '2026-12-12T15:00:00Z', competition: 'PL', match_id: '501' },
    { team: 'Chelsea', opponent: 'Arsenal FC', home: true, kickoff: '2026-12-12T15:00:00Z', competition: 'PL', match_id: '501' },
    { team: 'Spurs', opponent: 'Leeds United FC', home: true, kickoff: '2026-12-12T15:00:00Z', competition: 'PL', match_id: '502' },
  ] }), 'preview', NOW);
  assert.deepEqual(ms.find((m) => m.kind === 'fixtures').games, [
    { team: 'Arsenal', opponent: 'Chelsea FC', home: false, kickoff: '2026-12-12T15:00:00Z', teams: ['Arsenal', 'Chelsea'] },
    { team: 'Spurs', opponent: 'Leeds United FC', home: true, kickoff: '2026-12-12T15:00:00Z', teams: ['Spurs'] },
  ]);
});

test('best and worst need two open holdings', () => {
  const ms = buildMoments(facts({ holdings: [holding('A', 3), holding('B', -2), holding('C', 1), holding('Z', 50, { closed: true })] }), 'recap', NOW);
  assert.deepEqual(ms.find((m) => m.kind === 'best_worst'), {
    kind: 'best_worst', priority: 50, best: { team: 'A', pct: 3 }, worst: { team: 'B', pct: -2 },
  });
  assert.ok(!kinds(buildMoments(facts({ holdings: [holding('A', 3), holding('Z', 1, { closed: true })] }), 'recap', NOW)).includes('best_worst'));
  assert.ok(!kinds(buildMoments(facts({ holdings: [holding('A', 3), holding('B', 1)] }), 'preview', NOW)).includes('best_worst'));
});

test('moments are sorted by priority', () => {
  const ms = buildMoments(facts({
    last_seen_at: ago(10), value_now: 5200, best_value_before: 4000,
    holdings: [holding('A', 12), holding('B', -7)],
    leagues: [scoredLeague()],
    fixtures: [{ team: 'A', opponent: 'X', home: true, kickoff: '2026-12-08T20:00:00Z' }],
  }), 'recap', NOW);
  assert.deepEqual(kinds(ms), ['league_finish', 'away', 'rival', 'milestone', 'big_mover', 'fixtures', 'best_worst']);
  for (let i = 1; i < ms.length; i++) assert.ok(ms[i - 1].priority >= ms[i].priority);
});

test('achievements: a recap with achievement facts gets the moment, and it alone is worth sending', () => {
  const ach = { badges: [{ title: 'Getting started: First trade', reward: 10 }], weekly_done: 2, weekly_of: 3, coins: 85 };
  const f = { display_name: 'Sam', last_seen_at: '2026-12-06T10:00:00Z', value_now: 2100, best_value_before: 2000,
              holdings: [], fixtures: [], leagues: [], kickabout_won_today: 0, achievements: ach };
  const ms = buildMoments(f, 'recap', new Date('2026-12-07T08:00:00Z'));
  assert.deepEqual(ms.map((m) => m.kind), ['achievements']);
  assert.deepEqual(ms[0].achievements, ach);
  assert.equal(worthSending(ms), true);
  assert.deepEqual(buildMoments({ ...f, achievements: undefined }, 'recap', new Date('2026-12-07T08:00:00Z')), []);
  assert.ok(!buildMoments(f, 'preview', new Date('2026-12-07T08:00:00Z')).some((m) => m.kind === 'achievements'));
});

test('achievements: an inactive player with draws but nothing done, no badges and no coins is not worth sending', () => {
  // Seen 66 days ago, no holdings: away has nothing to say, and the draws alone don't count.
  const ach = { badges: [], weekly_done: 0, weekly_of: 3, coins: 0 };
  const ms = buildMoments(facts({ last_seen_at: ago(66), holdings: [], achievements: ach }), 'recap', NOW);
  assert.ok(!ms.some((m) => m.kind === 'achievements'), 'no achievements moment');
  assert.equal(worthSending(ms), false);
  // Any one of a badge, a done challenge or coins is enough.
  for (const over of [{ badges: [{ title: 'Trades: 10', reward: 20 }] }, { weekly_done: 1 }, { coins: 5 }]) {
    const got = buildMoments(facts({ last_seen_at: ago(66), holdings: [], achievements: { ...ach, ...over } }), 'recap', NOW);
    assert.ok(got.some((m) => m.kind === 'achievements'), JSON.stringify(over));
    assert.equal(worthSending(got), true);
  }
});
