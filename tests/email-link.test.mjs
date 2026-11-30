import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleEmailLink } from '../supabase/functions/email-link/handler.js';
import { signToken } from '../supabase/functions/email-link/email-token.js';

const secret = 'test-secret';
const user = '11111111-2222-3333-4444-555555555555';
const URL_BASE = 'https://example.test/functions/v1/email-link';
const SITE = 'https://pitchmarketgame.com';

function recorder(fail = false) {
  const calls = [];
  return { calls, unsubscribe: async (u, k) => { calls.push([u, k]); if (fail) throw new Error(`db down for ${u}`); } };
}
async function run(method, token, deps, { init = {}, secret: s = secret } = {}) {
  const url = token === undefined ? URL_BASE : `${URL_BASE}?t=${encodeURIComponent(token)}`;
  const res = await handleEmailLink(new Request(url, { method, ...init }), { secret: s, unsubscribe: deps.unsubscribe });
  const text = await res.text();
  return { res, text, json: text ? JSON.parse(text) : null };
}
function assertJsonForSite(res) {
  assert.equal(res.headers.get('content-type'), 'application/json; charset=utf-8');
  assert.equal(res.headers.get('access-control-allow-origin'), SITE);
  assert.equal(res.headers.get('cache-control'), 'no-store');
}

test('valid GET only confirms the link: no unsubscribe', async () => {
  const d = recorder();
  for (const k of ['recap', 'preview', 'all']) {
    const { res, json } = await run('GET', await signToken({ u: user, k }, secret), d);
    assert.equal(res.status, 200);
    assertJsonForSite(res);
    assert.deepEqual(json, { ok: true, kind: k, confirm: true });
  }
  assert.equal(d.calls.length, 0);
});

test('valid POST unsubscribes', async () => {
  const d = recorder();
  const { res, json } = await run('POST', await signToken({ u: user, k: 'recap' }, secret), d);
  assert.equal(res.status, 200);
  assertJsonForSite(res);
  assert.deepEqual(json, { ok: true, kind: 'recap' });
  assert.deepEqual(d.calls, [[user, 'recap']]);
});

test('mail-app one-click POST unsubscribes', async () => {
  const d = recorder();
  const init = { headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: 'List-Unsubscribe=One-Click' };
  const { res, json } = await run('POST', await signToken({ u: user, k: 'all' }, secret), d, { init });
  assert.equal(res.status, 200);
  assert.deepEqual(json, { ok: true, kind: 'all' });
  assert.deepEqual(d.calls, [[user, 'all']]);
});

test('OPTIONS preflight from the site is allowed', async () => {
  const d = recorder();
  const init = { headers: { origin: SITE, 'access-control-request-method': 'POST', 'access-control-request-headers': 'apikey, authorization' } };
  const { res, text } = await run('OPTIONS', await signToken({ u: user, k: 'all' }, secret), d, { init });
  assert.ok(res.status === 204 || res.status === 200, String(res.status));
  assert.equal(text, '');
  assert.equal(res.headers.get('access-control-allow-origin'), SITE);
  assert.equal(res.headers.get('access-control-allow-methods'), 'GET, POST, OPTIONS');
  assert.equal(res.headers.get('access-control-allow-headers'), 'content-type, apikey, authorization, x-client-info');
  assert.equal(d.calls.length, 0);
});

test('missing secret is a server fault', async () => {
  const d = recorder();
  const orig = console.error;
  console.error = () => {};
  let out;
  try { out = await run('POST', await signToken({ u: user, k: 'all' }, secret), d, { secret: '' }); } finally { console.error = orig; }
  assert.equal(out.res.status, 500);
  assertJsonForSite(out.res);
  assert.deepEqual(out.json, { ok: false, error: 'server' });
  assert.equal(d.calls.length, 0);
});

test('tampered, missing, empty, wrong-secret and oversized tokens are invalid', async () => {
  const good = await signToken({ u: user, k: 'recap' }, secret);
  const [body, sig] = good.split('.');
  const other = await signToken({ u: user, k: 'recap' }, 'other-secret');
  const cases = [`${body}.${sig.slice(0, -2)}AA`, `${body}x.${sig}`, undefined, '', other, 'a'.repeat(513), `${good}${'a'.repeat(600)}`];
  for (const t of cases) {
    const d = recorder();
    for (const m of ['GET', 'POST']) {
      const { res, json } = await run(m, t, d);
      assert.equal(res.status, 400);
      assertJsonForSite(res);
      assert.deepEqual(json, { ok: false, error: 'invalid' });
    }
    assert.equal(d.calls.length, 0);
  }
});

test('unsubscribe throwing gives a 500 and logs neither token nor player', async () => {
  const d = recorder(true);
  const token = await signToken({ u: user, k: 'all' }, secret);
  const orig = console.error;
  const logged = [];
  console.error = (...a) => logged.push(a.map(String).join(' '));
  let out;
  try { out = await run('POST', token, d); } finally { console.error = orig; }
  assert.equal(out.res.status, 500);
  assert.deepEqual(out.json, { ok: false, error: 'server' });
  assert.ok(logged.length > 0);
  for (const line of logged) {
    assert.ok(!line.includes(token) && !line.includes(user), 'log names the token or player: ' + line);
  }
});

test('other methods get 405 with Allow', async () => {
  for (const m of ['PUT', 'DELETE', 'PATCH']) {
    const d = recorder();
    const { res } = await run(m, await signToken({ u: user, k: 'all' }, secret), d);
    assert.equal(res.status, 405);
    assert.equal(res.headers.get('allow'), 'GET, POST, OPTIONS');
    assert.equal(res.headers.get('access-control-allow-origin'), SITE);
    assert.equal(d.calls.length, 0);
  }
});
