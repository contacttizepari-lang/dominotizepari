import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { callFn, rpc } from '../lib/api';
import { fmt, shortDate } from '../lib/format';
import { useSession } from '../lib/session';
import type { ShopInfo } from './Buy';

interface Row { id: string; tokens: number; amount_htg: number; fee_htg: number; provider: string; phone: string; status: string; failure_reason: string | null; created_at: string }

const STATUS: Record<string, string> = {
  review: 'Admin ap verifye l', approved: 'Apwouve, ap voye', sending: 'Ap voye sou telefòn ou',
  sent: 'Voye ✓', failed: 'Pa pase, token yo retounen', rejected: 'Refize, token yo retounen',
};
const OPEN = ['review', 'approved', 'sending'];

/** Withdraw tokens to MonCash / NatCash. All amounts and checks are done by the server. */
export default function Withdraw() {
  const { profile, refresh } = useSession();
  const [shop, setShop] = useState<ShopInfo | null>(null);
  const [rows, setRows] = useState<Row[] | null>(null);
  const [tokens, setTokens] = useState('');
  const [provider, setProvider] = useState<'moncash' | 'natcash'>('moncash');
  const [phone, setPhone] = useState('');
  const [first, setFirst] = useState('');
  const [last, setLast] = useState('');
  const [error, setError] = useState('');
  const [msg, setMsg] = useState('');
  const [busy, setBusy] = useState(false);

  const load = async () => {
    setError('');
    try {
      const [s, r] = await Promise.all([
        rpc<ShopInfo>('shop_info'),
        supabase.from('withdrawals').select('id, tokens, amount_htg, fee_htg, provider, phone, status, failure_reason, created_at')
          .order('created_at', { ascending: false }).limit(10),
      ]);
      if (r.error) throw new Error('Nou pa t ka chaje retrè ou yo.');
      setShop(s); setRows((r.data ?? []) as Row[]);
    } catch (e) { setError((e as Error).message); }
  };
  useEffect(() => { void load(); if (profile?.phone) setPhone(profile.phone); }, [profile?.phone]);
  // Follow an open withdrawal until it is final.
  useEffect(() => {
    if (!rows?.some(r => OPEN.includes(r.status))) return;
    const t = setInterval(() => { void load(); void refresh(); }, 10_000);
    return () => clearInterval(t);
  }, [rows, refresh]);

  const n = Math.trunc(Number(tokens) || 0);
  const gross = shop ? n * shop.token_htg_rate : 0;
  const fee = shop ? Math.round(gross * shop.withdraw_fee_percent) / 100 : 0;
  const net = Math.max(0, gross - fee);
  const pending = rows?.find(r => OPEN.includes(r.status));

  const submit = async () => {
    setBusy(true); setError(''); setMsg('');
    try {
      const r = await rpc<{ id: string; status: string }>('withdrawal_request', {
        p_tokens: n, p_provider: provider, p_phone: phone, p_first: first, p_last: last,
      });
      void refresh();
      if (r.status === 'approved') {
        setMsg('Retrè a apwouve. N ap voye kòb la kounye a…');
        try {
          const s = await callFn<{ status: string }>('bazik-withdraw', { id: r.id, action: 'send' });
          setMsg(s.status === 'sent' ? 'Kòb la voye ✓' : s.status === 'failed' ? 'Retrè a pa pase. Token yo retounen nan kont ou.' : 'Kòb la ap voye. W ap resevwa l nan kèk minit.');
        } catch { setMsg('Retrè a anrejistre. N ap voye kòb la nan kèk minit.'); }
      } else {
        setMsg('Demann lan rive. Yon admin ap verifye l epi voye kòb la.');
      }
      setTokens('');
      void load(); void refresh();
    } catch (e) { setError((e as Error).message); } finally { setBusy(false); }
  };

  if (!shop || !rows) return <Page size="narrow"><TitleBar title="Retire kòb" />{error ? <ErrorBox message={error} retry={load} /> : <Spinner />}</Page>;
  const label = (p: string) => (p === 'moncash' ? 'MonCash' : 'NatCash');
  const tooSmall = n > 0 && n < shop.withdraw_min_tokens;
  const tooBig = n > shop.withdraw_max_tokens || (profile ? n > profile.balance : false);

  return (
    <Page size="narrow">
      <TitleBar title="Retire kòb" />
      <section className="balance-card">
        <div><div className="b small">Token ou</div><div className="big-number">{profile ? fmt(profile.balance) : '…'}</div></div>
      </section>
      {!shop.withdrawals_open ? (
        <Empty>Retrè poko louvri. Tounen pita.</Empty>
      ) : pending ? (
        <div className="card">Ou gen yon retrè {fmt(pending.amount_htg)} HTG k ap trete: <b>{STATUS[pending.status]}</b>. Ou ka fè yon lòt lè li fini.</div>
      ) : (
        <>
          <p className="small muted">1 token = {fmt(shop.token_htg_rate)} HTG · minimòm {fmt(shop.withdraw_min_tokens)} · maksimòm {fmt(shop.withdraw_max_tokens)} token{shop.withdraw_fee_percent > 0 ? ` · frè ${shop.withdraw_fee_percent}%` : ''}</p>
          <label className="field">Konbyen token<input type="number" inputMode="numeric" min={shop.withdraw_min_tokens} value={tokens} onChange={e => setTokens(e.target.value)} /></label>
          <div className="section-label">Ki kote pou n voye l?</div>
          <div className="stack-10" role="radiogroup">
            {(['moncash', 'natcash'] as const).map(p => (
              <button key={p} className="radio-row" role="radio" aria-checked={provider === p} aria-pressed={provider === p} onClick={() => setProvider(p)}>
                <span>{label(p)}</span><span className="radio-dot" aria-hidden />
              </button>
            ))}
          </div>
          <label className="field">Nimewo {label(provider)}<input type="tel" inputMode="tel" placeholder="+509" value={phone} onChange={e => setPhone(e.target.value)} /></label>
          <label className="field">Non<input value={first} onChange={e => setFirst(e.target.value)} autoComplete="given-name" /></label>
          <label className="field">Siyati<input value={last} onChange={e => setLast(e.target.value)} autoComplete="family-name" /></label>
          <p className="small muted">Mete non ki sou kont {label(provider)} la. Verifye nimewo a byen: kòb ki voye sou yon move nimewo pa ka retounen.</p>
          {tooSmall && <p className="small" style={{ color: 'var(--danger)' }}>Minimòm se {fmt(shop.withdraw_min_tokens)} token.</p>}
          {tooBig && <p className="small" style={{ color: 'var(--danger)' }}>Kantite sa a depase sa ou ka retire.</p>}
          {error && <ErrorBox message={error} />}
          {msg && <div className="card ok" role="status">{msg}</div>}
          <div className="summary"><span>Ou ap resevwa</span><b>{fmt(net)} HTG</b></div>
          <button className="btn primary big" disabled={busy || n < shop.withdraw_min_tokens || tooBig || !phone || !first.trim() || !last.trim()} onClick={submit}>
            {busy ? 'Tann…' : `Retire ${n > 0 ? fmt(n) + ' token' : ''}`}
          </button>
        </>
      )}
      {msg && pending && <div className="card ok" role="status">{msg}</div>}
      <section className="stack-8">
        <h2 className="h2">Retrè ou yo</h2>
        {!rows.length ? <p className="small muted">Ou poko fè okenn retrè.</p> : rows.map(r => (
          <div key={r.id} className={'pay-row ' + (r.status === 'sent' ? 'confirmed' : r.status === 'failed' || r.status === 'rejected' ? 'rejected' : 'pending')}>
            <span>{fmt(r.amount_htg)} HTG · {label(r.provider)} · {shortDate(r.created_at)}</span>
            <span>{STATUS[r.status] ?? r.status}{r.failure_reason && (r.status === 'failed' || r.status === 'rejected') ? ` (${r.failure_reason})` : ''}</span>
          </div>
        ))}
        <Link className="small" to="/istwa">Wè tout istwa token mwen →</Link>
      </section>
    </Page>
  );
}
