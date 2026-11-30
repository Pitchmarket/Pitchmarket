// Supabase Edge Function: email-link
// Unsubscribing from the weekly emails: POSTed to by the site's unsubscribe
// box (pitchmarketgame.com/#unsubscribe=<token>, the link in each email) and
// by mail apps' one-click unsubscribe. Answers in JSON. Deploy with JWT
// verification off: --no-verify-jwt. Logic lives in ./handler.js.
import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.118.0';
import { handleEmailLink } from './handler.js';

// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase.
const secret = Deno.env.get('EMAIL_LINK_SECRET') ?? '';
const supabaseUrl = Deno.env.get('SUPABASE_URL') ?? '';
const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
if (!secret) console.error('email-link configuration error: missing secret EMAIL_LINK_SECRET');

// Built on first use: createClient throws on an empty URL/key, which would crash the module at load.
let supabaseClient: SupabaseClient | null = null;
function getSupabase(): SupabaseClient {
  supabaseClient ??= createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
  return supabaseClient;
}

async function unsubscribe(userId: string, kind: string): Promise<void> {
  const { error } = await getSupabase().rpc('email_unsubscribe', { p_user: userId, p_kind: kind });
  if (error) throw error;
}

Deno.serve((req: Request) => handleEmailLink(req, { secret, unsubscribe }));
