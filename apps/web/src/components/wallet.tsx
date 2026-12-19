import { useState } from 'react';
import { Link } from 'react-router-dom';
import { rpc } from '../lib/api';
import { fmt } from '../lib/format';
import { useSession } from '../lib/session';
import { usePlayLimits } from '../lib/limits';

/** Marks anything paid in demo tokens (tables, ledger rows). */
export const DemoBadge = ({ small = false }: { small?: boolean }) => (
  <span className={'demo-badge' + (small ? ' small' : '')} title="Token demo: pou pratike, yo pa vo kòb">DEMO</span>
);

/** Tops the demo wallet back up (the database allows it once a calendar month). */
export function DemoRefill({ className = 'btn pill outline small' }: { className?: string }) {
  const { refresh } = useSession();
  const limits = usePlayLimits();
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState('');
  if (limits?.refill_used && !msg) {
    const next = limits.refill_next ? new Date(limits.refill_next).toLocaleDateString('fr-HT', { day: 'numeric', month: 'long' }) : '';
    return <span className="sub demo-msg refill-next" title="Ou ka rechaje token demo yon fwa chak mwa">Rechaj demo pwochen: {next}</span>;
  }
  const go = async () => {
    setBusy(true); setMsg('');
    try { await rpc('demo_refill'); await refresh(); setMsg('Token demo yo rechaje.'); }
    catch (e) { setMsg((e as Error).message); }
    finally { setBusy(false); }
  };
  return (
    <>
      <button className={className} disabled={busy} onClick={go} title="Ou ka rechaje token demo yon fwa chak mwa">{busy ? 'Tann…' : 'Rechaje token demo'}</button>
      {msg && <span className="sub demo-msg" role="status">{msg}</span>}
    </>
  );
}

/** Demo wallet card: balance, refill and a shortcut to demo tables. */
export function DemoCard() {
  const { profile } = useSession();
  return (
    <section className="demo-card">
      <div>
        <div className="row-gap"><span className="b small">Token demo</span><DemoBadge small /></div>
        <div className="demo-number">{profile ? fmt(profile.demo_balance) : '…'}</div>
        <div className="sub">Pou pratike sou tab demo. Yo pa vo kòb, yo pa ka retire.</div>
      </div>
      <div className="demo-actions">
        <Link className="btn pill gold" to="/jwe?demo=1">Jwe demo</Link>
        <DemoRefill />
      </div>
    </section>
  );
}
