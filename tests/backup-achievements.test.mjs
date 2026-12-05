import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runNightlyJobs } from '../backup-data.js';

// A stand-in Supabase client: records each rpc call; `fail` maps a
// function name to an error message (or 'throw' to reject).
function fakeClient(fail = {}){
  const calls = [];
  return {
    calls,
    async rpc(name){
      calls.push(name);
      if(fail[name] === 'throw') throw new Error(`${name} network down`);
      if(fail[name]) return { data: null, error: { message: fail[name] } };
      return { data: name === 'sweep_achievements' ? 3 : 1, error: null };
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

test('the achievements sweep runs after closing the matchweeks', async () => {
  const sb = fakeClient();
  const out = await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.calls, ['take_portfolio_snapshots', 'close_matchweeks', 'sweep_achievements']);
  assert.ok(out.includes('Achievements earned: 3.'), out.join('\n'));
});

test('the sweep still runs when tonight\'s snapshots failed', async () => {
  const sb = fakeClient({ take_portfolio_snapshots: 'boom' });
  await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.calls, ['take_portfolio_snapshots', 'sweep_achievements']);
});

test('the sweep still runs when closing the matchweeks failed', async () => {
  const sb = fakeClient({ close_matchweeks: 'throw' });
  await captured(() => runNightlyJobs(sb));
  assert.deepEqual(sb.calls, ['take_portfolio_snapshots', 'close_matchweeks', 'sweep_achievements']);
});

test('a failed sweep is a warning, not a failed backup', async () => {
  for(const how of ['Could not find the function sweep_achievements', 'throw']){
    const sb = fakeClient({ sweep_achievements: how });
    const out = await captured(() => runNightlyJobs(sb));
    assert.ok(out.some(l => l.startsWith('::warning::Achievements sweep failed: ')), out.join('\n'));
  }
});
