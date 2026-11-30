import { test } from 'node:test';
import assert from 'node:assert/strict';
import { signToken, verifyToken } from '../supabase/functions/email-link/email-token.js';

const SECRET = 'test-secret-not-real';
const USER = '6f1c2a3b-0000-4000-8000-000000000001';

test('sign then verify round-trips the user and kind', async () => {
  for (const k of ['recap', 'preview', 'all']) {
    const token = await signToken({ u: USER, k }, SECRET);
    assert.match(token, /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/);
    assert.deepEqual(await verifyToken(token, SECRET), { u: USER, k });
  }
});

test('a token with one payload character changed is rejected', async () => {
  const token = await signToken({ u: USER, k: 'recap' }, SECRET);
  const i = 5;
  const swapped = token[i] === 'A' ? 'B' : 'A';
  const tampered = token.slice(0, i) + swapped + token.slice(i + 1);
  assert.notEqual(tampered, token);
  assert.equal(await verifyToken(tampered, SECRET), null);
});

test('a token checked with the wrong secret is rejected', async () => {
  const token = await signToken({ u: USER, k: 'recap' }, SECRET);
  assert.equal(await verifyToken(token, 'another-secret'), null);
});

test('an unknown kind is rejected even with the right secret', async () => {
  const token = await signToken({ u: USER, k: 'other' }, SECRET);
  assert.equal(await verifyToken(token, SECRET), null);
});

test('an empty secret never verifies', async () => {
  const token = await signToken({ u: USER, k: 'recap' }, SECRET);
  assert.equal(await verifyToken(token, ''), null);
  assert.equal(await verifyToken(token, undefined), null);
});

test('garbage and missing tokens are rejected', async () => {
  assert.equal(await verifyToken('garbage', SECRET), null);
  assert.equal(await verifyToken('a.b.c', SECRET), null);
  assert.equal(await verifyToken('!!!.???', SECRET), null);
  assert.equal(await verifyToken('', SECRET), null);
  assert.equal(await verifyToken(null, SECRET), null);
});
