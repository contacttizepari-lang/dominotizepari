// Buy the "Jwè pwofesyonèl" badge with MonCash (Bazik). The badge is given by the server
// (bazik-webhook) once the payment is confirmed: this page only opens the MonCash page and shows the result.
import { useEffect, useState } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import { Avatar, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { callFn } from '../lib/api';
import { fmt } from '../lib/format';
import { useSession } from '../lib/session';
import { avatarUrl } from '../lib/avatar';
import { ProBadge, isPro as proActive, proEndText, useShop } from '../lib/pro';
import { usePlayLimits } from '../lib/limits';

interface PayRow { id: string; status: string; item?: string }

export default function Badge() {
  const { profile, refresh } = useSession();
  const shop = useShop();
  const limits = usePlayLimits();
  const [params, setParams] = useSearchParams();
  const back = params.get('peman');
  const backError = params.get('ere') === '1';
  const [pay, setPay] = useState<PayRow | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  // Back from MonCash: follow the payment until the server confirms it (or it fails).
  const done = !!pay && ['confirmed', 'failed', 'rejected'].includes(pay.status);
  useEffect(() => {
    if (!back || done) return;
    let stop = false;
    const check = async () => {
      const { data } = await supabase.from('payments').select('id, status').eq('id', back).maybeSingle();
      if (stop) return;
      setPay(data as PayRow | null);
      if (data?.status === 'confirmed') void refresh();
    };
    void check();
    const t = setInterval(() => { void check(); }, 5000);
    return () => { stop = true; clearInterval(t); };
  }, [back, done, refresh]);

  if (!profile) return <Page size="narrow"><TitleBar title="Badj Jwè pwofesyonèl" /><Spinner /></Page>;
  const price = Number(shop?.badge_pro_price_htg ?? 0);
  const isPro = proActive(profile);
  const canBuy = !!shop?.bazik_payments && price > 0;
  const days = limits?.badge_days ?? 30;
  // Renewal opens 7 days before the end (the database checks it too).
  const daysLeft = profile.pro_until ? Math.ceil((Date.parse(profile.pro_until) - Date.now()) / 86_400_000) : 0;
  const canRenew = isPro && daysLeft <= 7;
  const expired = !isPro && !!profile.pro_until;

  const buy = async () => {
    setBusy(true); setError('');
    try {
      const r = await callFn<{ url: string }>('bazik-pay', { badge: 'pro' });
      window.location.href = r.url;   // the MonCash payment page (Bazik)
    } catch (e) { setError((e as Error).message); setBusy(false); }
  };

  const banner = back && pay?.status !== 'confirmed' ? (
    <div className={'card ' + (pay?.status === 'confirmed' ? 'ok' : '')} role="status">
      {pay?.status === 'failed' || pay?.status === 'rejected' ? 'Peman an pa pase. Pa gen kòb ki soti, eseye ankò.'
        : backError ? 'Peman an pa fini sou MonCash. Si kòb la te soti kanmenm, badj la ap parèt otomatikman nan kèk minit.'
        : 'N ap tann konfimasyon MonCash la… Badj la ap parèt otomatikman. Ou ka kite paj sa a.'}
      <button className="btn outline" style={{ marginTop: 10 }} onClick={() => setParams({}, { replace: true })}>OK</button>
    </div>
  ) : null;

  return (
    <Page size="narrow">
      <TitleBar title="Badj Jwè pwofesyonèl" to="/pwofil" label="Pwofil" />
      {banner}
      <section className={'pro-hero' + (isPro ? ' owned' : '')}>
        <div className="pro-hero-who">
          <Avatar name={profile.name} tone="gold" src={avatarUrl(profile.avatar_path)} />
          <div>
            <div className="pro-hero-name">{profile.name}</div>
            <ProBadge big />
          </div>
        </div>
        {isPro ? (
          <>
            <h2 className="h2">{back ? 'Felisitasyon! 🎉' : 'Ou se Jwè pwofesyonèl'}</h2>
            <p>Badj ou a aktif jiska <b>{proEndText(profile)}</b>{daysLeft <= 7 ? ` (${daysLeft} jou ki rete)` : ''}. Tout jwè wè l bò non w, epi ou jwe pati demo ak pati kont bot san limit.</p>
            {canRenew && (canBuy ? (
              <>
                {error && <p className="error" role="alert">{error}</p>}
                <button className="btn primary" disabled={busy} onClick={buy}>{busy ? 'N ap louvri MonCash…' : `Renouvle pou ${days} jou · ${fmt(price)} HTG`}</button>
                <p className="small center">Nouvo {days} jou yo ajoute apre dat badj ou fini an. Ou pa pèdi okenn jou.</p>
              </>
            ) : <p className="small center">Peman MonCash otomatik la poko louvri pou renouvle.</p>)}
            <Link className={'btn ' + (canRenew ? 'outline' : 'primary')} to="/jwe">Al jwe</Link>
          </>
        ) : (
          <>
            <h2 className="h2">{expired ? 'Badj ou a fini' : 'Vin yon Jwè pwofesyonèl'}</h2>
            {expired && <p>Badj ou a te fini {proEndText(profile)}. Renouvle l pou w jwenn li ankò.</p>}
            <ul className="pro-perks">
              <li>Badj lò a parèt bò non w: nan pwofil ou, sou tab yo, nan lis zanmi ak jwè online yo, ak nan Top 10.</li>
              <li>Lè w chita sou yon tab, tout jwè yo wè yon felisitasyon pou ou anvan match la kòmanse.</li>
              <li>Pati demo ak pati kont bot <b>san limit</b>. San badj la, ou gen {limits?.demo_limit_base ?? 5} pati demo ak {limits?.bot_limit_base ?? 5} pati kont bot pa jou.</li>
              <li>Ou peye chak mwa: yon peman bay {days} jou. Pa gen anyen ki renouvle otomatikman.</li>
            </ul>
            <div className="summary"><span>Badj Jwè pwofesyonèl · {days} jou</span><b>{price > 0 ? `${fmt(price)} HTG` : '—'}</b></div>
            {error && <p className="error" role="alert">{error}</p>}
            {canBuy ? (
              <>
                <button className="btn primary" disabled={busy} onClick={buy}>{busy ? 'N ap louvri MonCash…' : `${expired ? 'Renouvle' : 'Achte'} badj la · ${fmt(price)} HTG`}</button>
                <p className="small center">W ap ale sou paj MonCash la pou peye. Badj la parèt otomatikman lè peman an pase.</p>
              </>
            ) : (
              <p className="small center">{!shop ? 'N ap chaje…' : price <= 0 ? 'Badj la pa an vant pou kounye a.' : 'Peman MonCash otomatik la poko louvri. Tounen pita.'}</p>
            )}
          </>
        )}
      </section>
    </Page>
  );
}
