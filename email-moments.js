// Moments for the weekly emails: the real things that happened to a player,
// worked out from their facts (email_facts in the database). No imports, no
// I/O; every number comes from the facts.

export const BIG_MOVE_PCT = 10;
export const AWAY_DAYS = 7;
export const MILESTONES = [3000, 5000, 10000, 20000, 50000];
export const SHAKY_DROP_PCT = 5;
const KICKABOUT_WINS_PER_DAY = 4;
const MAX_BIG_MOVERS = 2;
const DAY_MS = 24 * 60 * 60 * 1000;

const round1 = (n) => Math.round(n * 10) / 10;
const isNum = (n) => typeof n === 'number' && Number.isFinite(n);

// One entry per match: a player holding both clubs gets the fixture twice
// from the database. Keyed on match_id; without one, on kickoff and the two
// team names, either order. Each entry gets `teams`: the held clubs playing.
export function dedupeFixtures(fixtures) {
  const byKey = new Map();
  for (const f of fixtures || []) {
    const key = f.match_id != null && f.match_id !== ''
      ? `id|${f.match_id}`
      : ['names', f.kickoff, ...[f.team, f.opponent].map((s) => String(s ?? '')).sort()].join('|');
    const seen = byKey.get(key);
    if (seen) {
      if (!seen.teams.includes(f.team)) seen.teams.push(f.team);
    } else {
      byKey.set(key, { ...f, teams: [f.team] });
    }
  }
  return [...byKey.values()];
}

// Holdings value now against the same shares at week-ago prices, as a %.
function portfolioChange(holdings) {
  let now = 0;
  let before = 0;
  for (const h of holdings) {
    now += Number(h.shares) * Number(h.price);
    before += Number(h.shares) * Number(h.price_week_ago);
  }
  if (!holdings.length || !(before > 0)) return null;
  return round1((now / before - 1) * 100);
}

export function buildMoments(facts, kind, now) {
  const recap = kind === 'recap';
  const holdings = Array.isArray(facts?.holdings) ? facts.holdings : [];
  const open = holdings.filter((h) => !h.closed && isNum(h.chg_week_pct));
  const leagues = Array.isArray(facts?.leagues) ? facts.leagues : [];
  // Only leagues with a closed, scored week the player has a score in.
  const scored = leagues.filter((l) => l && !l.void && isNum(l.my_rank));
  const moments = [];
  const add = (k, priority, fields) => moments.push({ kind: k, priority, ...fields });

  if (recap) {
    // my_rank 1 is exactly the Player of the Week set (ties share it).
    for (const l of scored) {
      if (l.my_rank === 1 && Array.isArray(l.potw) && l.potw.length) add('potw', 95, { league: l.name, pct: l.my_pct });
    }
    for (const l of scored) add('league_finish', 90, { league: l.name, rank: l.my_rank, of: l.members, pct: l.my_pct });
  }

  const lastSeen = facts?.last_seen_at ? new Date(facts.last_seen_at) : null;
  const awayMs = lastSeen ? now.getTime() - lastSeen.getTime() : null;
  if (awayMs === null || awayMs >= AWAY_DAYS * DAY_MS) {
    add('away', 85, { days: awayMs === null ? null : Math.floor(awayMs / DAY_MS), chg_pct: portfolioChange(holdings) });
  }

  for (const l of scored) {
    // Only a real gap: a tie (or one that rounds to 0.0) isn't "behind".
    const gap = l.above && isNum(l.above.pct) && isNum(l.my_pct) ? round1(l.above.pct - l.my_pct) : 0;
    if (gap > 0) add('rival', 80, { league: l.name, name: l.above.name, gap });
  }

  if (recap && isNum(facts?.value_now) && isNum(facts?.best_value_before)) {
    const passed = MILESTONES.filter((m) => facts.value_now >= m && m > facts.best_value_before);
    if (passed.length) add('milestone', 75, { amount: passed[passed.length - 1] });
  }

  open.filter((h) => Math.abs(h.chg_week_pct) >= BIG_MOVE_PCT)
    .sort((a, b) => Math.abs(b.chg_week_pct) - Math.abs(a.chg_week_pct))
    .slice(0, MAX_BIG_MOVERS)
    .forEach((h) => add('big_mover', 70, { team: h.team, pct: h.chg_week_pct }));

  if (!recap) {
    const high = scored.filter((l) => l.my_rank <= 3).sort((a, b) => a.my_rank - b.my_rank)[0];
    const falling = open.filter((h) => h.chg_week_pct <= -SHAKY_DROP_PCT).sort((a, b) => a.chg_week_pct - b.chg_week_pct)[0];
    if (high && falling) add('shaky', 65, { league: high.name, team: falling.team, pct: falling.chg_week_pct });
  }

  const games = dedupeFixtures(facts?.fixtures)
    .map((f) => ({ team: f.team, opponent: f.opponent, home: f.home, kickoff: f.kickoff, teams: f.teams }));
  if (games.length) add('fixtures', 60, { games });

  if (recap && open.length >= 2) {
    const byChange = [...open].sort((a, b) => b.chg_week_pct - a.chg_week_pct);
    const best = byChange[0];
    const worst = byChange[byChange.length - 1];
    add('best_worst', 50, { best: { team: best.team, pct: best.chg_week_pct }, worst: { team: worst.team, pct: worst.chg_week_pct } });
  }

  // The recap's achievements box. The renderer draws it from the facts; the
  // moment makes an achievements-only week worth sending. Weekly draws alone
  // don't count: it needs a badge, a challenge done or coins.
  const ach = facts?.achievements;
  if (recap && ach && typeof ach === 'object'
      && ((Array.isArray(ach.badges) && ach.badges.length) || Number(ach.weekly_done) > 0 || Number(ach.coins) > 0)) {
    add('achievements', 55, { achievements: ach });
  }

  if (!recap && isNum(facts?.kickabout_won_today) && facts.kickabout_won_today < KICKABOUT_WINS_PER_DAY) {
    add('kickabout', 30, { left: KICKABOUT_WINS_PER_DAY - facts.kickabout_won_today });
  }

  // Stable sort keeps the order above within the same priority.
  return moments.sort((a, b) => b.priority - a.priority);
}

// Achievements alone are worth an email. Kickabout alone isn't, and nor is "away" without holdings
// (with no portfolio change it has nothing to say).
export function worthSending(moments) {
  return (moments || []).some((m) => m.kind !== 'kickabout' && !(m.kind === 'away' && m.chg_pct == null));
}
