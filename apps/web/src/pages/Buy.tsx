import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { Chip, Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { rpc } from '../lib/api';
import { fmt } from '../lib/format';
import { useSession } from '../lib/session';

interface Pack { id: number; tokens: number; price_htg: number | null }
interface Pending { id: string; instructions: string[] }
interface Created { id: string; price_htg: number; tokens: number; merchant_number: string; provider: string; phone: string }
interface PaymentRow { id: string; tokens: number; price_htg: number; provider: string; status: string; created_at: string; reject_reason: string | null }

const STATUS: Record<string, string> = {
  pending: 'Ap tann peman', submitted: 'Referans voye, admin ap verifye', confirmed: 'Konfime ✓', rejected: 'Refize', failed: 'Echwe',
};

export default function Buy() {
  const { profile, refresh } = useSession();
  const [packs, setPacks] = useState<Pack[] | null>(null);
  const [recent, setRecent] = useState<PaymentRow[]>([]);
  const [pack, setPack] = useState<number | null>(null);
  const [provider, setProvider] = useState<'moncash' | 'natcash'>('moncash');
  const [phone, setPhone] = useState('');
  const [pending, setPending] = useState<Pending | null>(null);
  const [ref, setRef] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [sent, setSent] = useState(false);

  const load = async () => {
    setError('');
    const [p, r] = await Promise.all([
      supabase.from('token_packs').select('id, tokens, price_htg').order('sort'),
      supabase.from('payments').select('id, tokens, price_htg, provider, status, created_at, reject_reason').order('created_at', { ascending: false }).limit(5),
    ]);
    if (p.error) return setError('Nou pa t ka chaje pakè yo.');
    setPacks(p.data as Pack[]);
    setRecent((r.data ?? []) as PaymentRow[]);
    const firstForSale = (p.data as Pack[]).find(x => x.price_htg);
    setPack(v => v ?? firstForSale?.id ?? null);
  };
  useEffect(() => { void load(); if (profile?.phone) setPhone(profile.phone); }, [profile?.phone]);
  // Pending payments are never cached: poll the server state while one is open.
  useEffect(() => {
    if (!recent.some(p => p.status === 'pending' || p.status === 'submitted')) return;
    const t = setInterval(() => { void load(); void refresh(); }, 15_000);
    return () => clearInterval(t);
  }, [recent, refresh]);

  const pay = async () => {
    if (!pack) return;
    setBusy(true); setError('');
    try {
      const c = await rpc<Created>('payment_create', { p_pack: pack, p_provider: provider, p_phone: phone });
      const label = provider === 'moncash' ? 'MonCash' : 'NatCash';
      setPending({ id: c.id, instructions: [
        `Voye ${fmt(c.price_htg)} HTG sou ${label} nan nimewo ${c.merchant_number || '(admin poko mete nimewo a)'}.`,
        `Sèvi ak menm telefòn nan: ${c.phone}.`,
        `Lè ${label} voye mesaj konfimasyon an, kopye nimewo tranzaksyon an epi mete l anba a.`,
        'Yon admin ap verifye l epi token yo ap antre nan kont ou.',
      ] });
      setSent(false); void load();
    } catch (e) { setError((e as Error).message); } finally { setBusy(false); }
  };
  const submitRef = async () => {
    if (!pending) return;
    setBusy(true); setError('');
    try { await rpc('payment_submit_ref', { p_payment: pending.id, p_ref: ref }); setSent(true); void load(); }
    catch (e) { setError((e as Error).message); } finally { setBusy(false); }
  };

  if (!packs) return <Page size="narrow"><TitleBar title="Achte token" />{error ? <ErrorBox message={error} retry={load} /> : <Spinner />}</Page>;
  const forSale = packs.filter(p => p.price_htg);

  return (
    <Page size="narrow">
      <TitleBar title="Achte token" />
      {pending ? (
        <section className="stack-12">
          <div className="card">
            <div className="b">Peman an kreye. Kounye a:</div>
            <ol className="steps">{pending.instructions.map((s, i) => <li key={i}>{s}</li>)}</ol>
          </div>
          {sent ? (
            <div className="card ok">Referans lan rive. Token yo ap antre lè admin nan fin verifye l. Ou ka fèmen paj sa a.</div>
          ) : (
            <>
              <label className="field">Nimewo tranzaksyon an<input value={ref} onChange={e => setRef(e.target.value)} placeholder="Egz: 1234567890" /></label>
              {error && <ErrorBox message={error} />}
              <button className="btn primary big" disabled={busy || ref.trim().length < 4} onClick={submitRef}>Voye referans lan</button>
            </>
          )}
          <button className="btn outline" onClick={() => { setPending(null); setRef(''); }}>Fè yon lòt acha</button>
        </section>
      ) : !forSale.length ? (
        <Empty>Vant token poko louvri. Tounen pita.</Empty>
      ) : (
        <>
          <div className="section-label">Chwazi yon pakè</div>
          <div className="packs">
            {packs.map((p, k) => (
              <button key={p.id} className="pack" aria-pressed={pack === p.id} disabled={!p.price_htg} onClick={() => setPack(p.id)}>
                <span className="pack-chips">{Array.from({ length: Math.min(3, k + 1) }, (_, j) => <Chip key={j} size={30} />)}</span>
                <span className="pack-tokens">{fmt(p.tokens)}</span>
                <span className="pack-price">{p.price_htg ? `${fmt(p.price_htg)} HTG` : 'Pa disponib'}</span>
              </button>
            ))}
          </div>
          <div className="section-label">Kijan w ap peye?</div>
          <div className="stack-10" role="radiogroup">
            {(['moncash', 'natcash'] as const).map(p => (
              <button key={p} className="radio-row" role="radio" aria-checked={provider === p} aria-pressed={provider === p} onClick={() => setProvider(p)}>
                <span>{p === 'moncash' ? 'MonCash' : 'NatCash'}</span><span className="radio-dot" aria-hidden />
              </button>
            ))}
          </div>
          <label className="field">Nimewo telefòn<input type="tel" inputMode="tel" placeholder="+509" value={phone} onChange={e => setPhone(e.target.value)} /></label>
          {error && <ErrorBox message={error} />}
          {(() => { const sel = packs.find(p => p.id === pack); return sel ? (
            <div className="summary mt-auto"><span>{fmt(sel.tokens)} token</span><b>{sel.price_htg ? `${fmt(sel.price_htg)} HTG` : ''}</b></div>
          ) : null; })()}
          <button className="btn primary big" disabled={busy || !pack} onClick={pay}>{busy ? 'Tann…' : 'Peye kounye a'}</button>
        </>
      )}
      {recent.length > 0 && (
        <section className="stack-8">
          <h2 className="h2">Dènye acha ou yo</h2>
          {recent.map(p => (
            <div key={p.id} className={'pay-row ' + p.status}>
              <span>{fmt(p.tokens)} token · {p.provider === 'moncash' ? 'MonCash' : 'NatCash'}</span>
              <span>{STATUS[p.status]}{p.reject_reason ? ` (${p.reject_reason})` : ''}</span>
            </div>
          ))}
          <Link className="small" to="/istwa">Wè tout istwa token mwen →</Link>
        </section>
      )}
    </Page>
  );
}
