// Request handling for the email-link Edge Function: one-click unsubscribe
// from the links in the weekly emails. Pure logic, so it runs under Node's
// test runner; index.ts is the thin Deno wrapper.
import { verifyToken } from './email-token.js';

const SETTINGS_URL = 'https://pitchmarketgame.com/#email-settings';
const MAX_TOKEN_LENGTH = 512;
const WHAT = { recap: 'the Monday recap', preview: 'the Thursday preview', all: 'PitchMarket emails' };

function page(status, title, message, extraHtml = '', extraHeaders = {}) {
  const link = extraHtml;
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title}</title>
</head>
<body style="margin:0;padding:24px 16px;background:#f4f5f7;font-family:system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;color:#1a1a1a;">
<div style="max-width:420px;margin:40px auto;background:#fff;border-radius:12px;padding:28px 24px;box-shadow:0 1px 4px rgba(0,0,0,.12);">
<h1 style="margin:0 0 12px;font-size:20px;">PitchMarket</h1>
<p style="margin:0 0 16px;font-size:16px;line-height:1.5;">${message}</p>
${link}
</div>
</body>
</html>`;
  return new Response(html, {
    status,
    headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store', ...extraHeaders },
  });
}

// unsubscribe(userId, kind) -> Promise<void>; throws on failure.
export async function handleEmailLink(request, { secret, unsubscribe }) {
  if (request.method !== 'GET' && request.method !== 'POST') {
    return page(405, 'Not allowed', 'This link can only be opened or submitted.', '', { allow: 'GET, POST' });
  }

  const failure = () => page(500, 'Something went wrong', 'Something went wrong. Try again, or email support@pitchmarketgame.com.');
  // A missing secret is a server fault, not a bad link.
  if (typeof secret !== 'string' || secret === '') {
    console.error('email-link: missing signing secret');
    return failure();
  }

  const token = new URL(request.url).searchParams.get('t');
  const claims = token && token.length <= MAX_TOKEN_LENGTH ? await verifyToken(token, secret) : null;
  if (!claims) return page(400, 'Invalid link', "This link isn't valid.");

  // Security scanners and link previews open GET links on their own, so a GET
  // only asks for confirmation. The POST (button, or a mail app's one-click) acts.
  if (request.method === 'GET') {
    const form = `<form method="post" action="?t=${encodeURIComponent(token)}"><button type="submit" style="font-size:16px;padding:10px 20px;border:0;border-radius:8px;background:#1a1a1a;color:#fff;cursor:pointer;">Unsubscribe</button></form>`;
    return page(200, 'Unsubscribe?', `Unsubscribe from ${WHAT[claims.k]}?`, form);
  }

  try {
    await unsubscribe(claims.u, claims.k);
  } catch (err) {
    // Never log the token or the player id.
    console.error('email-link: unsubscribe failed', err instanceof Error ? err.message : 'unknown error');
    return failure();
  }
  return page(200, 'Unsubscribed', `You're unsubscribed from ${WHAT[claims.k]}.`, `<p><a href="${SETTINGS_URL}">Change your email settings</a></p>`);
}
