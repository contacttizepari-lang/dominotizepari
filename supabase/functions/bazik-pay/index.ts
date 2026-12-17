// ---- shared helpers (copied in each function so each one can be pasted alone in the Supabase dashboard) ----
import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2';

const BAZIK = 'https://api.bazik.io';
const env = (k: string) => {
  const v = Deno.env.get(k);
  if (!v) throw new Error(`Missing secret ${k}`);
  return v;
};
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-region, x-supabase-api-version, accept',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

/** Reads a field that Bazik may name in different ways (the docs do not show every response). */
// deno-lint-ignore no-explicit-any
function pick(o: any, paths: string[]): any {
  for (const p of paths) {
    const v = p.split('.').reduce((x, k) => (x == null ? undefined : x[k]), o);
    if (v !== undefined && v !== null && v !== '') return v;
  }
  return undefined;
}

let cached: { token: string; until: number } | null = null;
async function bazikToken(force = false): Promise<string> {
  if (!force && cached && cached.until > Date.now()) return cached.token;
  const r = await fetch(`${BAZIK}/token`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ userID: env('BAZIK_USER_ID'), secretKey: env('BAZIK_SECRET_KEY') }),
  });
  const body = await r.json().catch(() => ({}));
  const token = pick(body, ['token', 'access_token', 'accessToken', 'data.token', 'data.access_token', 'data.accessToken']);
  if (!r.ok || typeof token !== 'string') {
    console.error('bazik /token failed', r.status, JSON.stringify(body).slice(0, 300));
    throw new Error('bazik_auth');
  }
  const ttl = Number(pick(body, ['expires_in', 'expiresIn', 'data.expires_in', 'data.expiresIn'])) || 1800;
  cached = { token, until: Date.now() + Math.max(60, ttl - 60) * 1000 };
  return token;
}

/** Calls Bazik with the access token; asks for a new token once if Bazik answers 401. */
// deno-lint-ignore no-explicit-any
async function bazik(path: string, method: 'GET' | 'POST', body?: unknown): Promise<{ status: number; data: any }> {
  for (let attempt = 0; attempt < 2; attempt++) {
    const token = await bazikToken(attempt > 0);
    const r = await fetch(`${BAZIK}${path}`, {
      method,
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const data = await r.json().catch(() => ({}));
    if (r.status === 401 && attempt === 0) continue;
    return { status: r.status, data };
  }
  return { status: 401, data: {} };
}

const service = (): SupabaseClient => createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'), { auth: { persistSession: false } });
const asUser = (req: Request): SupabaseClient => createClient(env('SUPABASE_URL'), env('SUPABASE_ANON_KEY'), {
  auth: { persistSession: false }, global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
});
const OK_STATUS = ['successful', 'success', 'succeeded', 'completed', 'complete', 'paid'];
const FAIL_STATUS = ['failed', 'failure', 'cancelled', 'canceled', 'rejected', 'error', 'expired'];
// ---- end of shared helpers ----

/**
 * bazik-pay: the player asks to pay a token pack with MonCash.
 * Creates the payment row (as the player, with all the usual checks), opens a Bazik MonCash order,
 * and returns the MonCash page to send the player to. Tokens are NOT credited here: only the
 * signed webhook (bazik-webhook) credits them.
 * Body: { pack: number } or { tokens: number } (phone optional), or { badge: 'pro' } for the Pro badge.
 */
// The MonCash page link, whatever Bazik calls the field: any https link that is not one of the links we sent.
// deno-lint-ignore no-explicit-any
function findPayUrl(o: any, seen = 0): string | undefined {
  if (!o || typeof o !== 'object' || seen > 4) return undefined;
  const skip = /successurl|errorurl|webhook|callback/i;
  for (const [k, v] of Object.entries(o)) {
    if (typeof v === 'string' && v.startsWith('https://') && !skip.test(k) && !v.includes('/functions/v1/')) return v;
  }
  for (const [k, v] of Object.entries(o)) {
    if (v && typeof v === 'object' && !/metadata/i.test(k)) { const f = findPayUrl(v, seen + 1); if (f) return f; }
  }
  return undefined;
}
// /moncash/token may answer with a MonCash payment token only: open the official MonCash page with it.
// deno-lint-ignore no-explicit-any
function moncashLink(o: any): string | undefined {
  const t = pick(o, ['payment.payment_token.token', 'token', 'paymentToken', 'payment_token', 'moncashToken', 'moncash_token', 'data.token', 'data.paymentToken', 'payment.token']);
  if (typeof t !== 'string' || t.length < 10) return undefined;
  const live = !/^(sandbox|test|dev)$/i.test(Deno.env.get('BAZIK_ENV') ?? 'live');
  const host = live ? 'https://moncashbutton.digicelgroup.com' : 'https://sandbox.moncashbutton.digicelgroup.com';
  return `${host}/Moncash-middleware/Payment/Redirect?token=${encodeURIComponent(t)}`;
}
// deno-lint-ignore no-explicit-any
function keysOf(o: any, pre = ''): string[] {
  if (!o || typeof o !== 'object') return [];
  return Object.entries(o).flatMap(([k, v]) => [pre + k, ...(v && typeof v === 'object' ? keysOf(v, pre + k + '.') : [])]);
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'method' }, 405);
  try {
    const body = await req.json().catch(() => ({}));
    // Admin check: is this function deployed, are the secrets set, do the Bazik keys work?
    if (body?.ping) {
      const need = ['BAZIK_USER_ID', 'BAZIK_SECRET_KEY', 'BAZIK_WEBHOOK_SECRET', 'APP_URL'];
      const missing = need.filter(k => !Deno.env.get(k));
      const auth = missing.length ? false : await bazikToken(true).then(() => true).catch(() => false);
      return json({ ok: !missing.length && auth, missing, bazik_auth: auth, env: Deno.env.get('BAZIK_ENV') ?? 'sandbox' });
    }
    const svc = service();
    const { data: cfg } = await svc.rpc('bz_config');
    if (!cfg?.bazik_payments) return json({ error: 'bazik_off' }, 403);

    const user = asUser(req);
    const { data: u, error: ue } = await user.auth.getUser();
    if (ue || !u?.user) return json({ error: 'not_authenticated' }, 401);

    // { pack } buys a pack, { tokens } buys any amount. The MonCash page asks for the phone, so it is optional here.
    // { badge: 'pro' } buys the "Jwe pwofesyonel" badge (price set by the admin, checked in the database).
    const { pack, tokens, phone, badge } = body ?? {};
    const isBadge = badge === 'pro';
    const { data: pay, error: pe } = isBadge
      ? await user.rpc('payment_create_badge')
      : tokens != null
      ? await user.rpc('payment_create_custom', { p_tokens: Math.trunc(Number(tokens)), p_provider: 'moncash', p_phone: phone ? String(phone) : null })
      : await user.rpc('payment_create', { p_pack: Number(pack), p_provider: 'moncash', p_phone: phone ? String(phone) : null });
    if (pe) return json({ error: pe.message }, 400);

    // APP_URL is the app's root (e.g. https://tize-pari.vercel.app). A path such as /admin is dropped.
    const app = new URL(env('APP_URL')).origin;
    const { data: prof } = await user.from('profiles').select('name').eq('id', u.user.id).maybeSingle();
    const [first, ...rest] = String(prof?.name ?? '').trim().split(/\s+/);
    const last = rest.join(' ');
    const webhookUrl = `${env('SUPABASE_URL')}/functions/v1/bazik-webhook`;
    const res = await bazik('/moncash/token', 'POST', {
      gdes: Number(pay.price_htg),
      userID: env('BAZIK_USER_ID'),
      referenceId: `TZP-${pay.id}`,
      description: isBadge ? 'Tize Domino: badj Jwe pwofesyonel' : `Tize Domino: ${pay.tokens} token`,
      successUrl: `${app}/${isBadge ? 'badj' : 'achte'}?peman=${pay.id}`,
      errorUrl: `${app}/${isBadge ? 'badj' : 'achte'}?peman=${pay.id}&ere=1`,
      webhookUrl,
      customerFirstName: first || 'Tize',
      customerLastName: last || 'Domino',
      ...(u.user.email ? { customerEmail: u.user.email } : {}),
      metadata: { payment_id: pay.id, webhookUrl },
    });
    // Bazik answers { orderId, redirectUrl: "http://moncashbutton.digicelgroup.com/...?token=...", ... }.
    // The MonCash page is served over https too: always send the player to the https address.
    const toHttps = (v: unknown) => (typeof v === 'string' && /^http:\/\/[^/]*digicelgroup\.com\//i.test(v) ? v.replace(/^http:/i, 'https:') : v);
    const url = toHttps(pick(res.data, ['redirectUrl', 'redirect_url', 'data.redirectUrl'])) ?? pick(res.data, ['paymentUrl', 'payment_url', 'redirectUrl', 'redirect_url', 'checkoutUrl', 'checkout_url', 'url',
      'data.paymentUrl', 'data.payment_url', 'data.redirectUrl', 'data.redirect_url', 'data.url']) ?? findPayUrl(res.data) ?? moncashLink(res.data);
    const order = pick(res.data, ['orderId', 'order_id', 'data.orderId', 'data.order_id']);
    if (res.status >= 300 || typeof url !== 'string' || !url.startsWith('https://')) {
      console.error('bazik /moncash/token no payment link', res.status, 'keys:', JSON.stringify(keysOf(res.data)));
      console.error('bazik /moncash/token body', JSON.stringify(res.data).slice(0, 3000));
      return json({ error: 'bazik_unavailable', keys: keysOf(res.data) }, 502);
    }
    const { error: ae } = await svc.rpc('bz_payment_attach', {
      p_payment: pay.id, p_user: u.user.id, p_order: order ? String(order) : null, p_url: url, p_raw: res.data,
    });
    if (ae) { console.error('attach', ae.message); return json({ error: 'server_error' }, 500); }
    return json({ url, payment_id: pay.id });
  } catch (e) {
    console.error('bazik-pay', (e as Error).message);
    return json({ error: (e as Error).message === 'bazik_auth' ? 'bazik_unavailable' : 'server_error' }, 500);
  }
});
