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

/** Constant-time compare. */
function same(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
async function hmacHex(secret: string, msg: string) {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(msg));
  return [...new Uint8Array(sig)].map(b => b.toString(16).padStart(2, '0')).join('');
}
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * bazik-webhook: Bazik calls this when a payment or a transfer ends.
 * Deploy with "Verify JWT" OFF (Bazik has no Supabase login); the HMAC signature protects it.
 * Signature (Bazik docs): v1=HMAC_SHA256(secret, `${timestamp}.${eventId}.${rawBody}`) in X-Bazik-Signature.
 */
Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('method', { status: 405 });
  const raw = await req.text();
  const ts = req.headers.get('x-bazik-timestamp') ?? '';
  const eventId = req.headers.get('x-bazik-event-id') ?? '';
  const sig = req.headers.get('x-bazik-signature') ?? '';
  const envHeader = req.headers.get('x-bazik-env') ?? '';
  try {
    const expected = 'v1=' + await hmacHex(env('BAZIK_WEBHOOK_SECRET'), `${ts}.${eventId}.${raw}`);
    if (!eventId || !same(expected, sig)) return new Response('bad signature', { status: 401 });
    // 'live' / 'production' / 'prod' mean the same; 'sandbox' / 'test' too.
    const norm = (v: string) => (/^(live|prod|production)$/i.test(v.trim()) ? 'live' : /^(sandbox|test|dev)$/i.test(v.trim()) ? 'sandbox' : v.trim().toLowerCase());
    const wanted = Deno.env.get('BAZIK_ENV') ?? '';
    if (wanted && envHeader && norm(envHeader) !== norm(wanted)) return new Response('wrong environment', { status: 400 });
    let t = Number(ts); if (t > 1e12) t = t / 1000;                  // seconds or milliseconds
    if (!t || Math.abs(Date.now() / 1000 - t) > 24 * 3600) return new Response('stale', { status: 400 });

    // deno-lint-ignore no-explicit-any
    const ev: any = JSON.parse(raw);
    const svc = service();
    const { data: fresh } = await svc.rpc('bz_webhook_log', { p_event: eventId, p_env: envHeader, p_type: String(ev.type ?? ''), p_payload: ev });
    if (fresh === false) return new Response('duplicate', { status: 200 });

    let outcome = 'ignored';
    const type = String(ev.type ?? '');
    const ref = String(ev.referenceId ?? '');
    const status = String(ev.status ?? '').toLowerCase();

    if (type.startsWith('payment.') && ref.startsWith('TZP-') && UUID.test(ref.slice(4))) {
      const final = type === 'payment.succeeded' || type === 'payment.failed' || type === 'payment.cancelled';
      if (final) {
        let ok = type === 'payment.succeeded' && OK_STATUS.includes(status);
        let amount = Number(ev.amount);
        // Double check with Bazik before crediting.
        if (ok && ev.orderId) {
          const chk = await bazik(`/order/${encodeURIComponent(String(ev.orderId))}`, 'GET');
          const st = String(pick(chk.data, ['status', 'data.status', 'payment.status', 'transaction.status']) ?? '').toLowerCase();
          const am = Number(pick(chk.data, ['amount', 'data.amount', 'payment.amount', 'transaction.amount', 'gdes']));
          if (chk.status >= 300 || (st && !OK_STATUS.includes(st))) { ok = false; outcome = `order_check_failed:${chk.status}:${st}`; }
          if (am > 0) amount = Math.min(amount || am, am);
        }
        if (outcome === 'ignored') {
          const { data, error } = await svc.rpc('bz_payment_settle', {
            p_payment: ref.slice(4), p_order: ev.orderId ? String(ev.orderId) : null, p_txn: ev.transactionId ? String(ev.transactionId) : null,
            p_amount: Number.isFinite(amount) ? amount : null, p_success: ok, p_raw: ev,
          });
          outcome = error ? `error:${error.message}` : String(data);
        }
      }
    } else if (type.startsWith('transfer.') && ref.startsWith('TZW-')) {
      const ok = type === 'transfer.succeeded' && OK_STATUS.includes(status);
      const failed = type === 'transfer.failed' || FAIL_STATUS.includes(status);
      if (ok || failed) {
        const { data, error } = await svc.rpc('bz_withdrawal_result', {
          p_reference: ref, p_txn: ev.transactionId ? String(ev.transactionId) : null, p_success: ok,
          p_reason: ev.failureReason ? String(ev.failureReason) : null, p_raw: ev,
        });
        outcome = error ? `error:${error.message}` : String(data);
      }
    }
    await svc.rpc('bz_webhook_outcome', { p_event: eventId, p_outcome: outcome });
    if (outcome.startsWith('error:')) { console.error('webhook', eventId, outcome); return new Response('retry', { status: 500 }); }
    return new Response('ok', { status: 200 });
  } catch (e) {
    console.error('bazik-webhook', (e as Error).message);
    return new Response('error', { status: 500 });   // Bazik retries (1, 5, 15 min)
  }
});
