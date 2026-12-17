import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { useSession } from '../lib/session';
import { DemoBadge } from '../components/wallet';
import { HtgValue } from '../lib/pro';
import { fmt, LEDGER_LABEL, shortDate, signed } from '../lib/format';

interface Row { id: number; delta: number; kind: string; note: string | null; created_at: string; wallet?: string }
const PAGE = 20;

export default function History() {
  const { profile } = useSession();
  const [rows, setRows] = useState<Row[] | null>(null);
  const [more, setMore] = useState(false);
  const [error, setError] = useState('');
  const [wallet, setWallet] = useState<'all' | 'real' | 'demo'>('all');
  const load = async (before?: number) => {
    setError('');
    let q = supabase.from('ledger').select('id, delta, kind, note, created_at, wallet').order('id', { ascending: false }).limit(PAGE + 1);
    if (wallet !== 'all') q = q.eq('wallet', wallet);
    if (before) q = q.lt('id', before);
    const { data, error } = await q;
    if (error) return setError('Nou pa t ka chaje istwa a.');
    const list = (data as Row[]).map(r => ({ ...r, delta: Number(r.delta) }));
    setMore(list.length > PAGE);
    setRows(prev => [...(before ? prev ?? [] : []), ...list.slice(0, PAGE)]);
  };
  useEffect(() => { setRows(null); void load(); }, [wallet]);
  const label = (r: Row) => r.kind === 'refund' && r.note === 'withdrawal_refund' ? 'Retrè ranbouse' : r.kind === 'purchase' && r.note ? `Acha ${r.note === 'moncash' ? 'MonCash' : 'NatCash'}` : LEDGER_LABEL[r.kind] ?? r.kind;
  return (
    <Page>
      <TitleBar title="Istwa token" />
      <section className="balance-card">
        <div><div className="b small">Token reyèl</div><div className="big-number">{profile ? fmt(profile.balance) : '…'}</div><HtgValue tokens={profile?.balance} /></div>
        <div className="right"><div className="b small">Token demo</div><div className="demo-number">{profile ? fmt(profile.demo_balance) : '…'}</div></div>
      </section>
      <div className="seg three" role="group" aria-label="Ki token">
        {([['all', 'Tout'], ['real', 'Reyèl'], ['demo', 'Demo']] as const).map(([k, l]) => (
          <button key={k} className="choice" aria-pressed={wallet === k} onClick={() => setWallet(k)}>{l}</button>
        ))}
      </div>
      {error ? <ErrorBox message={error} retry={() => load()} /> : !rows ? <Spinner /> : !rows.length ? <Empty>Ou poko gen okenn tranzaksyon.</Empty> : (
        <table className="t">
          <thead><tr><th scope="col" style={{ width: '45%' }}>Aksyon</th><th scope="col" style={{ width: '30%' }}>Dat</th><th scope="col" style={{ width: '25%' }}>Token</th></tr></thead>
          <tbody>
            {rows.map(r => <tr key={r.id}><td>{label(r)} {r.wallet === 'demo' && <DemoBadge small />}</td><td>{shortDate(r.created_at)}</td><td className={'b ' + (r.delta > 0 ? 'green' : 'minus')}>{signed(r.delta)}</td></tr>)}
          </tbody>
        </table>
      )}
      {more && rows && <button className="btn outline" onClick={() => load(rows[rows.length - 1]!.id)}>Montre plis</button>}
      <Link className="btn outline" to="/retre">Retire kòb</Link>
      <Link className="btn primary big mt-auto sticky-bottom" to="/achte">+ Achte token</Link>
    </Page>
  );
}
