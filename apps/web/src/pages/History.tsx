import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { useSession } from '../lib/session';
import { fmt, LEDGER_LABEL, shortDate, signed } from '../lib/format';

interface Row { id: number; delta: number; kind: string; note: string | null; created_at: string }
const PAGE = 20;

export default function History() {
  const { profile } = useSession();
  const [rows, setRows] = useState<Row[] | null>(null);
  const [more, setMore] = useState(false);
  const [error, setError] = useState('');
  const load = async (before?: number) => {
    setError('');
    let q = supabase.from('ledger').select('id, delta, kind, note, created_at').order('id', { ascending: false }).limit(PAGE + 1);
    if (before) q = q.lt('id', before);
    const { data, error } = await q;
    if (error) return setError('Nou pa t ka chaje istwa a.');
    const list = (data as Row[]).map(r => ({ ...r, delta: Number(r.delta) }));
    setMore(list.length > PAGE);
    setRows(prev => [...(before ? prev ?? [] : []), ...list.slice(0, PAGE)]);
  };
  useEffect(() => { void load(); }, []);
  const label = (r: Row) => r.kind === 'purchase' && r.note ? `Acha ${r.note === 'moncash' ? 'MonCash' : 'NatCash'}` : LEDGER_LABEL[r.kind] ?? r.kind;
  return (
    <Page>
      <TitleBar title="Istwa token" />
      <section className="balance-card">
        <div><div className="b small">Balans</div><div className="big-number">{profile ? fmt(profile.balance) : '…'}</div></div>
      </section>
      {error ? <ErrorBox message={error} retry={() => load()} /> : !rows ? <Spinner /> : !rows.length ? <Empty>Ou poko gen okenn tranzaksyon.</Empty> : (
        <table className="t">
          <thead><tr><th scope="col" style={{ width: '45%' }}>Aksyon</th><th scope="col" style={{ width: '30%' }}>Dat</th><th scope="col" style={{ width: '25%' }}>Token</th></tr></thead>
          <tbody>
            {rows.map(r => <tr key={r.id}><td>{label(r)}</td><td>{shortDate(r.created_at)}</td><td className={'b ' + (r.delta > 0 ? 'green' : 'minus')}>{signed(r.delta)}</td></tr>)}
          </tbody>
        </table>
      )}
      {more && rows && <button className="btn outline" onClick={() => load(rows[rows.length - 1]!.id)}>Montre plis</button>}
      <Link className="btn primary big mt-auto sticky-bottom" to="/achte">+ Achte token</Link>
    </Page>
  );
}
