// Request handling for the email-link Edge Function: unsubscribing from the
// weekly emails. Pure logic, so it runs under Node's test runner; index.ts is
// the thin Deno wrapper.
//
// Answers are JSON (Supabase serves function HTML as plain text): the
// Unsubscribe link in an email opens pitchmarketgame.com/#unsubscribe=<token>,
// whose box POSTs here; mail apps' one-click unsubscribe (the List-Unsubscribe
// header) POSTs here directly.
//   GET  ?t=<token>  { ok: true, kind, confirm: true } for a genuine link; never unsubscribes
//   POST ?t=<token>  unsubscribes; { ok: true, kind }
//   bad token        400 { ok: false, error: 'invalid' }
//   server fault     500 { ok: false, error: 'server' }
import { verifyToken } from './email-token.js';

const SITE_ORIGIN = 'https://pitchmarketgame.com';
const MAX_TOKEN_LENGTH = 512;
const CORS = {
  'access-control-allow-origin': SITE_ORIGIN,
  'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'content-type, apikey, authorization, x-client-info',
  'access-control-max-age': '86400',
  vary: 'Origin',
};

function reply(status, body, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...CORS, ...extraHeaders },
  });
}

// unsubscribe(userId, kind) -> Promise<void>; throws on failure.
export async function handleEmailLink(request, { secret, unsubscribe }) {
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (request.method !== 'GET' && request.method !== 'POST') {
    return reply(405, { ok: false, error: 'method' }, { allow: 'GET, POST, OPTIONS' });
  }

  // A missing secret is a server fault, not a bad link.
  if (typeof secret !== 'string' || secret === '') {
    console.error('email-link: missing signing secret');
    return reply(500, { ok: false, error: 'server' });
  }

  const token = new URL(request.url).searchParams.get('t');
  const claims = token && token.length <= MAX_TOKEN_LENGTH ? await verifyToken(token, secret) : null;
  if (!claims) return reply(400, { ok: false, error: 'invalid' });

  // Security scanners and link previews open GET links on their own, so a
  // GET only checks the link. The POST (the site's button, or a mail app's
  // one-click) acts.
  if (request.method === 'GET') return reply(200, { ok: true, kind: claims.k, confirm: true });

  try {
    await unsubscribe(claims.u, claims.k);
  } catch (err) {
    // Never log the token or the player id.
    const reason = err instanceof Error ? err.message.replace(/[0-9a-f]{8}-[0-9a-f-]{27}/gi, '[id]') : 'unknown error';
    console.error('email-link: unsubscribe failed', reason);
    return reply(500, { ok: false, error: 'server' });
  }
  return reply(200, { ok: true, kind: claims.k });
}
