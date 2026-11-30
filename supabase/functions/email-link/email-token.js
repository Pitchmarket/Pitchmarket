// Signed tokens for links in the weekly emails (one-click unsubscribe).
// A token is base64url(JSON payload) + '.' + base64url(HMAC-SHA256 of that
// first part), so links never carry a plain user id that could be forged.
// No imports: WebCrypto only, so it runs in Node (the sender) and Deno (the
// email-link Edge Function).

const KINDS = ['recap', 'preview', 'all'];
const encoder = new TextEncoder();

function toBase64url(bytes) {
  let binary = '';
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function fromBase64url(text) {
  if (!/^[A-Za-z0-9_-]+$/.test(text)) throw new Error('Not base64url');
  const b64 = text.replace(/-/g, '+').replace(/_/g, '/');
  const binary = atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4));
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

function hmacKey(secret) {
  return crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign', 'verify']);
}

// payload: { u: user id, k: 'recap' | 'preview' | 'all' }.
export async function signToken(payload, secret) {
  if (typeof secret !== 'string' || secret === '') throw new Error('A signing secret is required');
  const body = toBase64url(encoder.encode(JSON.stringify({ u: payload.u, k: payload.k })));
  const sig = await crypto.subtle.sign('HMAC', await hmacKey(secret), encoder.encode(body));
  return `${body}.${toBase64url(new Uint8Array(sig))}`;
}

// { u, k } for a genuine token, otherwise null (bad format, bad signature,
// unknown kind, or no secret).
export async function verifyToken(token, secret) {
  if (typeof secret !== 'string' || secret === '') return null;
  if (typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 2 || !parts[0] || !parts[1]) return null;
  try {
    const ok = await crypto.subtle.verify('HMAC', await hmacKey(secret), fromBase64url(parts[1]), encoder.encode(parts[0]));
    if (!ok) return null;
    const payload = JSON.parse(new TextDecoder().decode(fromBase64url(parts[0])));
    if (!payload || typeof payload.u !== 'string' || payload.u === '' || !KINDS.includes(payload.k)) return null;
    return { u: payload.u, k: payload.k };
  } catch {
    return null;
  }
}
