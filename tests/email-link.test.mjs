import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleEmailLink } from '../supabase/functions/email-link/handler.js';
import { signToken } from '../supabase/functions/email-link/email-token.js';

const secret = 'test-secret';
const user = '11111111-2222-3333-4444-555555555555';
const URL_BASE = 'https://example.test/functions/v1/email-link';

function recorder(fail = false) {
  const calls = [];
  return { calls, unsubscribe: async (u, k) => { calls.push([u, k]); if (fail) throw new Error('db down'); } };
}
async function run(method, token, deps, { init = {}, secret: s = secret } = {}) {
  const url = token === undefined ? URL_BASE : `${URL_BASE}?t=${encodeURIComponent(token)}`;
  const res = await handleEmailLink(new Request(url, { method, ...init }), { secret: s, unsubscribe: deps.unsubscribe });
  return { res, text: await res.text() };
}

test('valid GET only asks for confirmation', async () => {
  const d = recorder();
  const token = await signToken({ u: user, k: 'recap' }, secret);
  const { res, text } = await run('GET', token, d);
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('content-type'), 'text/html; charset=utf-8');
  assert.equal(d.calls.length, 0);
  assert.match(text, /Unsubscribe from the Monday recap\?/);
  assert.match(text, new RegExp(`<form method="post" action="\\?t=${encodeURIComponent(token).replace(/\./g, '\\.')}">`));
  assert.match(text, />Unsubscribe<\/button>/);
  assert.match(text, /name="viewport" content="width=device-width, initial-scale=1"/);
  assert.match(text, /<title>[^<]+<\/title>/);
});

test('valid POST unsubscribes and confirms', async () => {
  const d = recorder();
  const { res, text } = await run('POST', await signToken({ u: user, k: 'recap' }, secret), d);
  assert.equal(res.status, 200);
  assert.deepEqual(d.calls, [[user, 'recap']]);
  assert.match(text, /You're unsubscribed from the Monday recap\./);
  assert.match(text, /Change your email settings/);
  assert.match(text, /https:\/\/pitchmarketgame\.com\/#email-settings/);
});

test('mail-app one-click POST unsubscribes', async () => {
  const d = recorder();
  const init = { headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: 'List-Unsubscribe=One-Click' };
  const { res } = await run('POST', await signToken({ u: user, k: 'all' }, secret), d, { init });
  assert.equal(res.status, 200);
  assert.deepEqual(d.calls, [[user, 'all']]);
});

test('missing secret is a server fault', async () => {
  const d = recorder();
  const { res, text } = await run('POST', await signToken({ u: user, k: 'all' }, secret), d, { secret: '' });
  assert.equal(res.status, 500);
  assert.match(text, /Something went wrong\./);
  assert.equal(d.calls.length, 0);
});

test('kind all names PitchMarket emails', async () => {
  const d = recorder();
  const { text } = await run('POST', await signToken({ u: user, k: 'all' }, secret), d);
  assert.match(text, /You're unsubscribed from PitchMarket emails\./);
  assert.deepEqual(d.calls, [[user, 'all']]);
});

test('tampered, missing, empty, wrong-secret and oversized tokens are invalid', async () => {
  const good = await signToken({ u: user, k: 'recap' }, secret);
  const [body, sig] = good.split('.');
  const other = await signToken({ u: user, k: 'recap' }, 'other-secret');
  const cases = [`${body}.${sig.slice(0, -2)}AA`, `${body}x.${sig}`, undefined, '', other, 'a'.repeat(513), `${good}${'a'.repeat(600)}`];
  for (const t of cases) {
    const d = recorder();
    for (const m of ['GET', 'POST']) {
      const { res, text } = await run(m, t, d);
      assert.equal(res.status, 400);
      assert.match(text, /This link isn't valid\./);
    }
    assert.equal(d.calls.length, 0);
  }
});

test('unsubscribe throwing gives a 500 page', async () => {
  const d = recorder(true);
  const orig = console.error;
  console.error = () => {};
  let out;
  try { out = await run('POST', await signToken({ u: user, k: 'all' }, secret), d); } finally { console.error = orig; }
  assert.equal(out.res.status, 500);
  assert.match(out.text, /Something went wrong\. Try again, or email support@pitchmarketgame\.com\./);
});

test('other methods get 405 with Allow', async () => {
  for (const m of ['PUT', 'DELETE', 'PATCH']) {
    const d = recorder();
    const { res } = await run(m, await signToken({ u: user, k: 'all' }, secret), d);
    assert.equal(res.status, 405);
    assert.equal(res.headers.get('allow'), 'GET, POST');
    assert.equal(d.calls.length, 0);
  }
});

test('GET confirmation names the Thursday preview and all emails', async () => {
  const d = recorder();
  assert.match((await run('GET', await signToken({ u: user, k: 'preview' }, secret), d)).text, /Unsubscribe from the Thursday preview\?/);
  assert.match((await run('GET', await signToken({ u: user, k: 'all' }, secret), d)).text, /Unsubscribe from PitchMarket emails\?/);
  assert.equal(d.calls.length, 0);
});
