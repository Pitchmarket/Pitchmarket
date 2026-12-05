import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runNightlyJobs } from '../backup-data.js';

// A stand-in Supabase client: records each rpc call (name and arguments);
// `fail` maps a function name to an error message (or 'throw' to reject),
// or to a function of the arguments that returns one (or nothing).
function fakeClient(fail = {}, ids = ['p1', 'p2', 'p3']){
  const calls = [];
  return {
    calls,
    names(){ return calls.map(c => c.name); },
    async rpc(name, args){
      calls.push({ name, args });
      const f = typeof fail[name] === 'function' ? fail[name](args) : fail[name];
      if(f === 'throw') throw new Error(`${name} network down`);
      if(f) return { data: null, error: { message: f } };
      if(name === 'achievement_sweep_players') return { data: ids, error: null };
      if(name === 'sweep_achievements_one') return { data: 2, error: null };
      return { data: 1, error: null };
    },
  };
}

// Runs fn with console.log and console.error captured.
async function captured(fn){
  const out = [];
  const { log, error } = console;
  console.log = (...a) => out.push(a.join(' '));
  console.error = (...a) => out.push(a.join(' '));
  try{ await fn(); }finally{ console.log = log; console.error = error; }
  return out;
}

const SWEEP = ['ach_draw_month_now', 'achievement_sweep_players',
               'sweep_achievements_one', 'sweep_achievements_one', 'sweep_achievements_one'];

test('the achievements sweep runs after closing the matchweeks: month, ids, then each player', async () => {
  const sb = fakeClient();
  const out = await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.names(), ['take_portfolio_snapshots', 'close_matchweeks', ...SWEEP]);
  const sweep = sb.calls.slice(2);
  const now = sweep[0].args.p_now;
  assert.ok(!isNaN(Date.parse(now)), 'p_now is a time');
  assert.ok(sweep.every(c => c.args.p_now === now), 'every call uses the same moment');
  assert.deepEqual(sweep.slice(2).map(c => c.args.p_user), ['p1', 'p2', 'p3']);
  assert.ok(out.includes('Achievements: 3 player(s) checked, 6 earned.'), out.join('\n'));
});

test('the sweep still runs when tonight\'s snapshots failed', async () => {
  const sb = fakeClient({ take_portfolio_snapshots: 'boom' });
  await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.names(), ['take_portfolio_snapshots', ...SWEEP]);
});

test('the sweep still runs when closing the matchweeks failed', async () => {
  const sb = fakeClient({ close_matchweeks: 'throw' });
  await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.names(), ['take_portfolio_snapshots', 'close_matchweeks', ...SWEEP]);
});

test('one player\'s failed check is a warning and the others are still checked', async () => {
  for(const how of ['statement timeout', 'throw']){
    const sb = fakeClient({ sweep_achievements_one: a => a.p_user === 'p2' ? how : null });
    const out = await captured(() => runNightlyJobs(sb));
    assert.deepEqual(sb.names().slice(2), SWEEP);
    assert.equal(out.filter(l => l.startsWith('::warning::Achievements check for a player failed: ')).length, 1, out.join('\n'));
    assert.ok(out.includes('Achievements: 3 player(s) checked, 4 earned, 1 failed.'), out.join('\n'));
  }
});

test('a failed month draw is a warning and the players are still checked', async () => {
  const sb = fakeClient({ ach_draw_month_now: 'throw' });
  const out = await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.names().slice(2), SWEEP);
  assert.ok(out.some(l => l.startsWith('::warning::Achievements month draw failed: ')), out.join('\n'));
});

test('a failed sweep is a warning, not a failed backup', async () => {
  for(const how of ['Could not find the function achievement_sweep_players', 'throw']){
    const sb = fakeClient({ ach_draw_month_now: how, achievement_sweep_players: how });
    const out = await captured(() => runNightlyJobs(sb));
    assert.deepEqual(sb.names().slice(2), ['ach_draw_month_now', 'achievement_sweep_players']);
    assert.ok(out.some(l => l.startsWith('::warning::Achievements sweep failed: ')), out.join('\n'));
  }
});

test('no active players: nothing checked', async () => {
  const sb = fakeClient({}, []);
  const out = await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.names().slice(2), ['ach_draw_month_now', 'achievement_sweep_players']);
  assert.ok(out.includes('Achievements: 0 player(s) checked, 0 earned.'), out.join('\n'));
});
