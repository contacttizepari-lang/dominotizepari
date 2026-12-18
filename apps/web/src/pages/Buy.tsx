import { useEffect, useState } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import { Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { callFn, rpc } from '../lib/api';
import { fmt } from '../lib/format';
import { useSession } from '../lib/session';
import { ProBadge, isPro } from '../lib/pro';
import { PackDomino, V3Icon } from '../components/v3';

interface Pack { id: number; tokens: number; price_htg: number | null }
interface Pending { id: string; instructions: string[] }
interface Created { id: string; price_htg: number; tokens: number; merchant_number: string; provider: string; phone: string }
export interface ShopInfo { sales_open?: boolean; bazik_payments: boolean; buy_htg_per_token?: number; buy_min_tokens?: number; buy_max_tokens?: number; withdrawals_open: boolean; token_htg_rate: number; withdraw_min_tokens: number; withdraw_max_tokens: number; withdraw_fee_percent: number; badge_pro_price_htg?: number }
interface PaymentRow { id: string; item?: string; tokens: number; price_htg: number; provider: string; status: string; created_at: string; reject_reason: string | null }

const CUSTOM = -1;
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
  const [amount, setAmount] = useState('');   // custom number of tokens (pack = CUSTOM)
  const [shop, setShop] = useState<ShopInfo | null>(null);
  // Back from the MonCash page: ?peman=<id> (and &ere=1 if the player cancelled or it failed).
  const [params, setParams] = useSearchParams();
  const back = params.get('peman');
  const backError = params.get('ere') === '1';

  const load = async () => {
    setError('');
    rpc<ShopInfo>('shop_info').then(setShop).catch(() => setShop(null));
    const [p, r] = await Promise.all([
      supabase.from('token_packs').select('id, tokens, price_htg').order('sort'),
      supabase.from('payments').select('*').order('created_at', { ascending: false }).limit(5),
    ]);
    if (p.error) return setError('Nou pa t ka chaje pakè yo.');
    setPacks(p.data as Pack[]);
    setRecent((r.data ?? []) as PaymentRow[]);
    const firstForSale = (p.data as Pack[]).find(x => x.price_htg);
    setPack(v => v ?? firstForSale?.id ?? null);
  };
  useEffect(() => { void load(); if (profile?.phone) setPhone(profile.phone); }, [profile?.phone]);
  // Admin changes (prices, sales open, MonCash auto) show up without reloading the app.
  useEffect(() => {
    const again = () => { if (document.visibilityState === 'visible') void load(); };
    document.addEventListener('visibilitychange', again);
    const t = setInterval(again, 30_000);
    return () => { document.removeEventListener('visibilitychange', again); clearInterval(t); };
  }, []);
  // Pending payments are never cached: poll the server state while one is open.
  useEffect(() => {
    if (!recent.some(p => p.status === 'pending' || p.status === 'submitted')) return;
    const t = setInterval(() => { void load(); void refresh(); }, 15_000);
    return () => clearInterval(t);
  }, [recent, refresh]);

  useEffect(() => { if (shop?.bazik_payments) setProvider('moncash'); }, [shop?.bazik_payments]);
  const auto = !!shop?.bazik_payments && provider === 'moncash';
  const rate = Number(shop?.buy_htg_per_token ?? 0);
  const customOn = rate > 0;
  const minT = Number(shop?.buy_min_tokens ?? 10), maxT = Number(shop?.buy_max_tokens ?? 30000);
  const n = Math.trunc(Number(amount.replace(/\s/g, '')) || 0);
  const customPrice = Math.round(n * rate * 100) / 100;
  const customErr = pack !== CUSTOM || !amount ? '' : n < minT ? `Minimòm ${fmt(minT)} token.` : n > maxT ? `Maksimòm ${fmt(maxT)} token.` : customPrice > 75000 ? 'Maksimòm 75 000 HTG pou yon peman MonCash.' : '';
  useEffect(() => { if (pack == null && customOn) setPack(CUSTOM); }, [pack, customOn]);
  const ready = pack === CUSTOM ? n >= minT && !customErr : !!pack;
  const pay = async () => {
    if (!ready) return;
    setBusy(true); setError('');
    try {
      if (auto) {
        // MonCash through Bazik: the player pays on the MonCash page, the server credits the tokens itself.
        const r = await callFn<{ url: string }>('bazik-pay', pack === CUSTOM ? { tokens: n } : { pack });
        window.location.href = r.url;   // the MonCash payment page (Bazik)
        return;
      }
      const c = pack === CUSTOM
        ? await rpc<Created>('payment_create_custom', { p_tokens: n, p_provider: provider, p_phone: phone })
        : await rpc<Created>('payment_create', { p_pack: pack, p_provider: provider, p_phone: phone });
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

  const returned = back ? recent.find(p => p.id === back) : undefined;
  const banner = back ? (
    <div className={'card ' + (returned?.status === 'confirmed' ? 'ok' : '')} role="status">
      {returned?.status === 'confirmed' ? `Peman an pase ✓ ${fmt(returned.tokens)} token antre nan kont ou.`
        : returned?.status === 'failed' || returned?.status === 'rejected' ? 'Peman an pa pase. Pa gen kòb ki soti, eseye ankò.'
        : backError ? 'Peman an pa fini sou MonCash. Si kòb la te soti kanmenm, token yo ap antre otomatikman nan kèk minit.'
        : 'N ap tann konfimasyon MonCash la… Token yo ap antre otomatikman. Ou ka kite paj sa a.'}
      <button className="btn outline" style={{ marginTop: 10 }} onClick={() => setParams({}, { replace: true })}>OK</button>
    </div>
  ) : null;

  if (!packs) return <Page size="narrow"><TitleBar title="Achte token" />{error ? <ErrorBox message={error} retry={load} /> : <Spinner />}</Page>;
  const forSale = packs.filter(p => p.price_htg);

  return (
    <Page size="narrow">
      <TitleBar title="Achte token" />
      {banner}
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
      ) : (!forSale.length && !customOn) || shop?.sales_open === false ? (
        <>
          <Empty>Vant token poko louvri. Tounen pita.</Empty>
          {profile?.role === 'admin' && (
            <div className="card small" role="note">
              <b>Pou admin sèlman: poukisa paj sa a fèmen</b>
              <ul>
                {shop?.sales_open === false && <li>"Vant token louvri" (sales_open) etenn. Limen l nan Admin → Pakè ak pri.</li>}
                {!forSale.length && !customOn && <li>Okenn pakè aktif pa gen pri. Mete yon pri epi klike Anrejistre nan Admin → Pakè ak pri.</li>}
                {shop && shop.sales_open === undefined && <li>patch-04-settings.sql poko kouri nan SQL Editor.</li>}
              </ul>
            </div>
          )}
        </>
      ) : (
        <>
          <div className="section-label">Chwazi yon pakè</div>
          <div className="packs3">
            {packs.map((p, k) => (
              <button key={p.id} className="pack3" aria-pressed={pack === p.id} disabled={!p.price_htg} onClick={() => setPack(p.id)}>
                <span className="pk-ic"><PackDomino k={k} /></span>
                <b>{fmt(p.tokens)}</b>
                <span>{p.price_htg ? `${fmt(p.price_htg)} HTG` : 'Pa disponib'}</span>
              </button>
            ))}
          </div>
          {customOn && (
            <>
              <div className={'custom3' + (pack === CUSTOM ? ' on' : '')} onClick={() => setPack(CUSTOM)}>
                <div className="c-lbl"><b>Lòt kantite</b><small>{fmt(rate)} HTG pou 1 token</small></div>
                <label className="c-field">
                  <input type="number" inputMode="numeric" min={minT} max={maxT} placeholder={`${fmt(minT)} – ${fmt(maxT)}`} value={amount}
                    onFocus={() => setPack(CUSTOM)} onChange={e => { setPack(CUSTOM); setAmount(e.target.value); }} aria-label="Konbyen token ou vle?" />
                  <span>token</span>
                </label>
              </div>
              {customErr && <p className="small" style={{ color: 'var(--danger)', margin: 0 }}>{customErr}</p>}
            </>
          )}
          <div className="section-label">Kijan w ap peye?</div>
          <div className="stack-10" role="radiogroup">
            {(shop?.bazik_payments ? ['moncash'] as const : ['moncash', 'natcash'] as const).map(p => (
              <button key={p} className="pay3" role="radio" aria-checked={provider === p} aria-pressed={provider === p} onClick={() => setProvider(p)}>
                <span className={'pay-logo ' + p}>{p === 'moncash' ? <>Mon<br />Cash</> : <>Nat<br />Cash</>}</span>
                <span className="pay-t"><b>{p === 'moncash' ? 'MonCash' : 'NatCash'}</b>
                  <small>{p === 'moncash' && shop?.bazik_payments ? 'Otomatik · token yo rive touswit' : 'Admin konfime l nan kèk minit'}</small></span>
                <span className="radio3" aria-hidden />
              </button>
            ))}
          </div>
          {!auto && <label className="field">Nimewo telefòn<input type="tel" inputMode="tel" placeholder="+509" value={phone} onChange={e => setPhone(e.target.value)} /></label>}
          {error && <ErrorBox message={error} />}
          {(() => {
            const sel = pack === CUSTOM ? (n > 0 ? { tokens: n, price: customPrice } : null)
              : (() => { const x = packs.find(p => p.id === pack); return x && x.price_htg ? { tokens: x.tokens, price: Number(x.price_htg) } : null; })();
            const label = provider === 'moncash' ? 'MonCash' : 'NatCash';
            return (
              <div className="sum3">
                {sel && <div className="r"><span>Token</span><b>{fmt(sel.tokens)}</b></div>}
                {sel && profile && <div className="r"><span>Balans apre</span><b>{fmt(profile.balance + sel.tokens)} token</b></div>}
                <div className="tot"><span>Total pou peye</span><b>{sel ? `${fmt(sel.price)} HTG` : '—'}</b></div>
                <button className="btn v3 big3" disabled={busy || !ready} onClick={pay}>
                  {busy ? 'Tann…' : sel ? `Peye ${fmt(sel.price)} HTG ak ${label}` : 'Peye kounye a'}
                </button>
                <div className="safe"><V3Icon n="lock" s={14} />{auto ? 'W ap fini peman an sou paj MonCash la. Token yo antre otomatikman.' : 'Ou voye kòb la, epi admin nan konfime l.'}</div>
              </div>
            );
          })()}
        </>
      )}
      {!pending && shop?.bazik_payments && Number(shop.badge_pro_price_htg ?? 0) > 0 && !isPro(profile) && (
        <Link className="pro-offer" to="/badj">
          <ProBadge big />
          <b>{fmt(Number(shop.badge_pro_price_htg))} HTG / mwa →</b>
          <span>Vin Jwè pwofesyonèl: badj lò bò non w ak pati demo ilimite.</span>
        </Link>
      )}
      {recent.length > 0 && (
        <section className="stack-8">
          <h2 className="h2">Dènye acha ou yo</h2>
          {recent.map(p => (
            <div key={p.id} className={'pay-row ' + p.status}>
              <span>{p.item === 'badge_pro' ? 'Badj Jwè pwofesyonèl' : `${fmt(p.tokens)} token`} · {p.provider === 'moncash' ? 'MonCash' : 'NatCash'}</span>
              <span>{STATUS[p.status]}{p.reject_reason ? ` (${p.reject_reason})` : ''}</span>
            </div>
          ))}
          <Link className="small" to="/istwa">Wè tout istwa token mwen →</Link>
        </section>
      )}
    </Page>
  );
}
