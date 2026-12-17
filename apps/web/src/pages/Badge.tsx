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
import { ProBadge, useShop } from '../lib/pro';

interface PayRow { id: string; status: string; item?: string }

export default function Badge() {
  const { profile, refresh } = useSession();
  const shop = useShop();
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
  const isPro = !!profile.pro_since;
  const canBuy = !!shop?.bazik_payments && price > 0;

  const buy = async () => {
    setBusy(true); setError('');
    try {
      const r = await callFn<{ url: string }>('bazik-pay', { badge: 'pro' });
      window.location.href = r.url;   // the MonCash payment page (Bazik)
    } catch (e) { setError((e as Error).message); setBusy(false); }
  };

  const banner = back && !isPro ? (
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
            <p>Badj ou a aktif depi {new Date(profile.pro_since!).toLocaleDateString('fr-HT', { day: 'numeric', month: 'long', year: 'numeric' })}. Tout jwè wè l bò non w.</p>
            <Link className="btn primary" to="/jwe">Al jwe</Link>
          </>
        ) : (
          <>
            <h2 className="h2">Vin yon Jwè pwofesyonèl</h2>
            <ul className="pro-perks">
              <li>Badj lò a parèt bò non w: nan pwofil ou, sou tab yo, nan lis zanmi ak jwè online yo, ak nan Top 10.</li>
              <li>Lè w chita sou yon tab, tout jwè yo wè yon felisitasyon pou ou anvan match la kòmanse.</li>
              <li>Ou peye yon sèl fwa. Badj la rete pou ou.</li>
            </ul>
            <div className="summary"><span>Badj Jwè pwofesyonèl</span><b>{price > 0 ? `${fmt(price)} HTG` : '—'}</b></div>
            {error && <p className="error" role="alert">{error}</p>}
            {canBuy ? (
              <>
                <button className="btn primary" disabled={busy} onClick={buy}>{busy ? 'N ap louvri MonCash…' : `Achte badj la · ${fmt(price)} HTG`}</button>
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
