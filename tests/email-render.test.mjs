import { test } from 'node:test';
import assert from 'node:assert/strict';
import { renderEmail, formatUkTime } from '../email-render.js';
import { buildMoments } from '../email-moments.js';

const links = {
  site: 'https://pitchmarketgame.com',
  settings: 'https://pitchmarketgame.com/#email-settings',
  unsubscribe: 'https://pitchmarketgame.com/#unsubscribe=abc.def',
};

const facts = {
  display_name: 'Sam',
  last_seen_at: '2026-12-06T10:00:00Z',
  value_now: 2100,
  holdings: [
    { team: 'Chelsea', league: 'Premier League', shares: 10, price: 12.4, price_week_ago: 11.1, chg_week_pct: 11.7, closed: false },
    { team: 'Spurs', league: 'Premier League', shares: 5, price: 8, price_week_ago: 8.5, chg_week_pct: -5.9, closed: false },
  ],
  fixtures: [{ team: 'Chelsea', opponent: 'Arsenal', home: true, kickoff: '2026-12-05T15:00:00Z', competition: 'PL' }],
  leagues: [],
  kickabout_won_today: 0,
  best_value_before: 2000,
};

const fixturesMoment = { kind: 'fixtures', priority: 60, games: [{ team: 'Chelsea', opponent: 'Arsenal', home: true, kickoff: '2026-12-05T15:00:00Z' }] };

function render(moments, kind = 'recap', over = {}) {
  return renderEmail({ kind, facts, moments, news: '', links, ...over });
}
const subject = (m, kind) => render([m], kind).subject;

test('subject wording for each top moment', () => {
  assert.equal(subject({ kind: 'potw', priority: 95, league: 'Sunday League', pct: 4.2 }), 'You were Player of the Week in Sunday League 🏆');
  assert.equal(subject({ kind: 'league_finish', priority: 90, league: 'Sunday League', rank: 2, of: 6, pct: 3.1 }), 'You finished 2nd of 6 in Sunday League');
  assert.equal(subject({ kind: 'away', priority: 85, days: 9, chg_pct: 8.6 }), "Here's what happened while you were away");
  assert.equal(subject({ kind: 'rival', priority: 80, league: 'Sunday League', name: 'Jake', gap: 0.4 }), '0.4% behind Jake in Sunday League');
  assert.equal(subject({ kind: 'milestone', priority: 75, amount: 3000 }), 'You passed 3,000 coins 🎉');
  assert.equal(subject({ kind: 'big_mover', priority: 70, team: 'Chelsea', pct: 11.7 }), 'Chelsea up 11.7% this week');
  assert.equal(subject({ kind: 'big_mover', priority: 70, team: 'Chelsea', pct: -12 }), 'Chelsea down 12.0% this week');
  assert.equal(subject({ kind: 'shaky', priority: 65, league: 'Sunday League', team: 'Chelsea', pct: -6 }, 'preview'), 'Chelsea down 6.0% — keep or sell?');
  assert.equal(subject(fixturesMoment, 'recap'), 'Your clubs this week');
  assert.equal(subject(fixturesMoment, 'preview'), 'Your clubs this weekend');
  assert.equal(render([], 'recap').subject, 'Your PitchMarket week');
  assert.equal(render([{ kind: 'kickabout', priority: 30, left: 2 }], 'preview').subject, 'Your PitchMarket weekend');
});

test('subject skips a top moment without its own wording', () => {
  const ms = [{ kind: 'best_worst', priority: 50, best: { team: 'A', pct: 3 }, worst: { team: 'B', pct: -2 } }];
  assert.equal(render(ms, 'recap').subject, 'Your PitchMarket week');
});

test('ordinals', () => {
  const s = (rank) => subject({ kind: 'league_finish', priority: 90, league: 'L', rank, of: 30, pct: 1 });
  assert.deepEqual([1, 2, 3, 4, 11, 12, 13, 21, 22].map(s).map((x) => x.split(' ')[2]),
    ['1st', '2nd', '3rd', '4th', '11th', '12th', '13th', '21st', '22nd']);
});

test('player text is escaped in the html', () => {
  const out = render([{ kind: 'rival', priority: 80, league: 'L & "co"', name: '<i>y</i>', gap: 1 }], 'recap',
    { facts: { ...facts, display_name: '<b>x</b>' } });
  assert.ok(out.html.includes('Hi &lt;b&gt;x&lt;/b&gt;,'));
  assert.ok(!out.html.includes('<b>x</b>'));
  assert.ok(!out.html.includes('<i>y</i>'));
  assert.ok(out.html.includes('L &amp; &quot;co&quot;'));
});

test('kickoff times in UK time, GMT and BST', () => {
  assert.equal(formatUkTime('2026-12-05T15:00:00Z'), '3pm Sat');
  assert.equal(formatUkTime('2026-07-04T14:30:00Z'), '3:30pm Sat');
  assert.equal(formatUkTime('2026-12-08T20:00:00Z'), '8pm Tue');
  assert.equal(formatUkTime('2026-12-05T12:00:00Z'), '12pm Sat');
  const out = render([fixturesMoment]);
  assert.ok(out.html.includes('Trading on Chelsea locks at kickoff, 3pm Sat.'));
  assert.ok(out.text.includes('Trading on Chelsea locks at kickoff, 3pm Sat.'));
});

test('both clubs held in one match share one lock line', () => {
  const games = [{ team: 'Arsenal', opponent: 'Chelsea', home: false, kickoff: '2026-12-05T15:00:00Z', teams: ['Chelsea', 'Arsenal'] }];
  const out = render([{ kind: 'fixtures', priority: 60, games }]);
  assert.ok(out.text.includes('Trading on Arsenal and Chelsea locks at kickoff, 3pm Sat.'));
});

test('same match_id with feed spellings: one game, one lock line naming both held clubs', () => {
  const both = { ...facts, fixtures: [
    { team: 'Arsenal', opponent: 'Chelsea FC', home: false, kickoff: '2026-12-05T15:00:00Z', competition: 'PL', match_id: '501' },
    { team: 'Chelsea', opponent: 'Arsenal FC', home: true, kickoff: '2026-12-05T15:00:00Z', competition: 'PL', match_id: '501' },
  ] };
  const moments = buildMoments(both, 'preview', new Date('2026-12-03T18:00:00Z'));
  const out = renderEmail({ kind: 'preview', facts: both, moments, news: '', links });
  const locks = out.text.split('\n').filter((l) => l.startsWith('Trading on'));
  assert.deepEqual(locks, ['Trading on Arsenal and Chelsea locks at kickoff, 3pm Sat.']);
  assert.equal(out.html.split('locks at kickoff').length - 1, 1);
});

test('html has the unsubscribe and settings links, the button and the footer reason', () => {
  const recap = render([fixturesMoment], 'recap');
  assert.ok(recap.html.includes(`href="${links.unsubscribe}"`));
  assert.ok(recap.html.includes(`href="${links.settings}"`));
  assert.ok(recap.html.includes(`href="${links.site}"`));
  assert.ok(recap.html.includes('Open PitchMarket'));
  assert.ok(recap.html.includes("You're getting this because you asked for the Monday recap"));
  assert.ok(recap.text.includes(links.unsubscribe));
  const preview = render([fixturesMoment], 'preview');
  assert.ok(preview.html.includes("You're getting this because you asked for the Thursday preview"));
});

test('the shares table lists each holding with its week change', () => {
  const out = render([fixturesMoment]);
  assert.ok(out.html.includes('Your shares'));
  assert.ok(out.html.includes('12.40'));
  assert.ok(out.html.includes('+11.7%'));
  assert.ok(out.html.includes('-5.9%'));
  assert.ok(out.text.includes('Spurs'));
});

test('text has no markup', () => {
  const out = render([
    { kind: 'big_mover', priority: 70, team: 'Chelsea', pct: 11.7 },
    fixturesMoment,
    { kind: 'best_worst', priority: 50, best: { team: 'Chelsea', pct: 11.7 }, worst: { team: 'Spurs', pct: -5.9 } },
  ], 'recap', { news: 'New: leagues' });
  assert.ok(!out.text.includes('<'));
  assert.ok(out.text.startsWith('Hi Sam,'));
  assert.ok(out.text.includes('Chelsea up 11.7% this week'));
});

test('news only in the recap', () => {
  const news = 'Leagues are here & ready';
  const recap = render([fixturesMoment], 'recap', { news });
  assert.ok(recap.html.includes('Leagues are here &amp; ready'));
  assert.ok(recap.text.includes(news));
  const preview = render([fixturesMoment], 'preview', { news });
  assert.ok(!preview.html.includes('Leagues are here'));
  assert.ok(!preview.text.includes('Leagues are here'));
});

const ach = {
  badges: [{ title: 'Getting started: First trade', reward: 10 }, { title: 'Trades: 10', reward: 20 }],
  weekly_done: 2, weekly_of: 3, coins: 85,
};
const achMoment = { kind: 'achievements', priority: 55, achievements: ach };
const withAch = { ...facts, achievements: ach };

test('render: the achievements box, exactly, in HTML and text', () => {
  const r = render([fixturesMoment, achMoment], 'recap', { facts: withAch });
  for (const line of ['Your achievements', '🏅 Getting started: First trade (+10)', '🏅 Trades: 10 (+20)',
                      'Weekly challenges: 2 of 3 done', '+85 coins from achievements this week']) {
    assert.ok(r.html.includes(line), `html has ${line}`);
    assert.ok(r.text.includes(line), `text has ${line}`);
  }
  assert.ok(!/Your achievements/.test(render([fixturesMoment]).html), 'no box without facts.achievements');
  assert.ok(!/Your achievements/.test(render([fixturesMoment], 'preview').text));
});

test('render: an achievements-only recap keeps the default subject and escapes badge titles', () => {
  const evil = { ...ach, badges: [{ title: '<b>x</b>', reward: 5 }] };
  const r = render([{ ...achMoment, achievements: evil }], 'recap', { facts: { ...facts, achievements: evil } });
  assert.equal(r.subject, 'Your PitchMarket week');
  assert.ok(r.html.includes('&lt;b&gt;x&lt;/b&gt; (+5)') && !r.html.includes('<b>x'));
  assert.ok(!r.html.includes('>This week<'), 'no moment heading without moment lines');
});

test('render: ai intro comes first, escaped; ai subject replaces the template subject', () => {
  const r = render([fixturesMoment], 'recap', { ai: { subject: 'Big week, Sam', intro: 'Nice one <b>mate</b>.' } });
  assert.equal(r.subject, 'Big week, Sam');
  assert.ok(r.html.includes('<title>Big week, Sam</title>'));
  assert.ok(r.html.includes('Nice one &lt;b&gt;mate&lt;/b&gt;.') && !r.html.includes('<b>mate'));
  assert.ok(r.html.indexOf('Nice one') < r.html.indexOf('Your clubs this week'));
  assert.ok(r.text.indexOf('Nice one <b>mate</b>.') < r.text.indexOf('Your clubs this week'));
  const none = render([fixturesMoment]);
  assert.equal(none.subject, 'Your clubs this week');
  assert.deepEqual(render([fixturesMoment], 'recap', { ai: null }), none);
});

test('render: headings and the Open PitchMarket button', () => {
  const recap = render([fixturesMoment]);
  assert.ok(recap.html.includes('>This week</h2>'));
  assert.ok(/<a href="https:\/\/pitchmarketgame\.com"[^>]*>Open PitchMarket<\/a>/.test(recap.html));
  assert.ok(recap.text.includes('This week\nYour clubs this week:'));
  const preview = render([fixturesMoment], 'preview');
  assert.ok(preview.html.includes('>This weekend</h2>'));
  assert.ok(preview.text.includes('This weekend\n'));
  assert.ok(preview.text.includes('Open PitchMarket: https://pitchmarketgame.com'));
});

test('render: the box leaves out the weekly challenges line when none are done', () => {
  const none = { ...ach, weekly_done: 0 };
  const r = render([fixturesMoment, { ...achMoment, achievements: none }], 'recap', { facts: { ...facts, achievements: none } });
  assert.ok(r.text.includes('Your achievements') && r.text.includes('🏅 Trades: 10 (+20)'));
  assert.ok(!r.text.includes('Weekly challenges') && !r.html.includes('Weekly challenges'));
});

test('render: the plain text never has two blank lines in a row', () => {
  const noHold = { ...facts, holdings: [], fixtures: [] };
  const intro = { subject: 'Hi', intro: 'A quiet week.' };
  const cases = [
    render([achMoment], 'recap', { facts: { ...noHold, achievements: ach } }),
    render([achMoment], 'recap', { facts: { ...noHold, achievements: ach }, ai: intro }),
    render([], 'recap', { facts: noHold, ai: intro }),
    render([], 'recap', { facts: noHold }),
    render([], 'preview', { facts: noHold, ai: intro }),
    render([fixturesMoment, achMoment], 'recap', { facts: withAch, ai: intro, news: 'News here' }),
    render([fixturesMoment], 'preview'),
  ];
  for (const r of cases) assert.ok(!r.text.includes('\n\n\n'), JSON.stringify(r.text));
});
