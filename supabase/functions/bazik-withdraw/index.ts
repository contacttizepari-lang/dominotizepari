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
 * bazik-withdraw: sends an approved withdrawal to the player's MonCash / NatCash, or checks its status.
 * Called by the app right after a withdrawal request (owner) or by an admin after approval.
 * Body: { id: string, action?: 'send' | 'check' }
 * A withdrawal is claimed in the database before calling Bazik, so it can never be sent twice.
 */
Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'method' }, 405);
  try {
    const user = asUser(req);
    const { data: u, error: ue } = await user.auth.getUser();
    if (ue || !u?.user) return json({ error: 'not_authenticated' }, 401);
    const body = await req.json().catch(() => ({}));
    // Admin check: is this function deployed, are the secrets set, do the Bazik keys work?
    if (body?.ping) {
      const need = ['BAZIK_USER_ID', 'BAZIK_SECRET_KEY', 'BAZIK_WEBHOOK_SECRET', 'APP_URL'];
      const missing = need.filter(k => !Deno.env.get(k));
      const auth = missing.length ? false : await bazikToken(true).then(() => true).catch(() => false);
      return json({ ok: !missing.length && auth, missing, bazik_auth: auth, env: Deno.env.get('BAZIK_ENV') ?? 'sandbox' });
    }
    const { id, action = 'send' } = body ?? {};
    if (typeof id !== 'string') return json({ error: 'bad_request' }, 400);

    const svc = service();
    const { data: w } = await svc.from('withdrawals').select('*').eq('id', id).maybeSingle();
    if (!w) return json({ error: 'withdrawal_not_found' }, 404);
    if (w.user_id !== u.user.id) {
      const { data: admin } = await user.rpc('is_admin');
      if (!admin) return json({ error: 'not_allowed' }, 403);
    }

    if (action === 'check') {
      if (w.status !== 'sending' || !w.provider_txn) return json({ status: w.status });
      const res = await bazik(`/transfers/${encodeURIComponent(w.provider_txn)}`, 'GET');
      const st = String(pick(res.data, ['status', 'data.status', 'transfer.status']) ?? '').toLowerCase();
      if (OK_STATUS.includes(st) || FAIL_STATUS.includes(st)) {
        const { data } = await svc.rpc('bz_withdrawal_result', {
          p_reference: w.reference, p_txn: w.provider_txn, p_success: OK_STATUS.includes(st),
          p_reason: pick(res.data, ['failureReason', 'data.failureReason', 'message']) ?? null, p_raw: res.data,
        });
        return json({ status: data === 'sent' ? 'sent' : data === 'failed' ? 'failed' : w.status });
      }
      return json({ status: 'sending', bazik: st || res.status });
    }

    const { data: claimed } = await svc.rpc('bz_withdrawal_claim', { p_id: id });
    if (!claimed) return json({ status: w.status });   // not approved yet, or already sent / sending

    let res: { status: number; data: Record<string, unknown> };
    try {
      res = await bazik('/transfers', 'POST', {
        amount: Number(claimed.amount_htg),
        currency: 'HTG',
        wallet: claimed.provider,                         // 'moncash' | 'natcash'
        recipient: { firstName: claimed.first_name, lastName: claimed.last_name, phoneNumber: `509${claimed.phone}` },
        referenceId: claimed.reference,
        webhook_url: `${env('SUPABASE_URL')}/functions/v1/bazik-webhook`,
      });
    } catch (e) {
      // No answer: we cannot know if Bazik sent it. It stays "sending"; the webhook or an admin finishes it.
      console.error('transfer call', (e as Error).message);
      return json({ status: 'sending' });
    }
    if (res.status === 400 || res.status === 401 || res.status === 403 || res.status === 422) {
      // Clear refusal: nothing was sent. Give the tokens back.
      const reason = String(pick(res.data, ['message', 'error', 'data.message']) ?? `Bazik ${res.status}`);
      await svc.rpc('bz_withdrawal_result', { p_reference: claimed.reference, p_txn: null, p_success: false, p_reason: reason, p_raw: res.data });
      return json({ status: 'failed', reason });
    }
    if (res.status >= 300) { console.error('transfer', res.status, JSON.stringify(res.data).slice(0, 300)); return json({ status: 'sending' }); }
    const txn = pick(res.data, ['transactionId', 'transaction_id', 'id', 'data.transactionId', 'data.id']);
    if (txn) await svc.rpc('bz_withdrawal_txn', { p_id: id, p_txn: String(txn), p_raw: res.data });
    const st = String(pick(res.data, ['status', 'data.status']) ?? '').toLowerCase();
    if (OK_STATUS.includes(st) || FAIL_STATUS.includes(st)) {
      const { data } = await svc.rpc('bz_withdrawal_result', {
        p_reference: claimed.reference, p_txn: txn ? String(txn) : null, p_success: OK_STATUS.includes(st),
        p_reason: pick(res.data, ['failureReason', 'message']) ?? null, p_raw: res.data,
      });
      return json({ status: data === 'sent' ? 'sent' : data === 'failed' ? 'failed' : 'sending' });
    }
    return json({ status: 'sending' });
  } catch (e) {
    console.error('bazik-withdraw', (e as Error).message);
    return json({ error: 'server_error' }, 500);
  }
});
