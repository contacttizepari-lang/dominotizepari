import { useEffect, useState } from 'react';
import { Avatar, Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { fmt } from '../lib/format';

interface Row { rank: number; name: string; matches_won: number }

export default function Top10() {
  const [rows, setRows] = useState<Row[] | null>(null);
  const [me, setMe] = useState<Row | null>(null);
  const [error, setError] = useState('');
  const load = async () => {
    setError('');
    const [top, mine] = await Promise.all([supabase.rpc('leaderboard_top', { p_limit: 10 }), supabase.rpc('my_rank')]);
    if (top.error) return setError('Nou pa t ka chaje klasman an.');
    setRows(top.data as Row[]);
    setMe(((mine.data as Row[] | null) ?? [])[0] ?? null);
  };
  useEffect(() => { void load(); }, []);
  return (
    <Page nav>
      <TitleBar title="Top 10 jwè" />
      <div className="small muted">Klase selon match genyen</div>
      {error ? <ErrorBox message={error} retry={load} /> : !rows ? <Spinner /> : !rows.length ? <Empty>Pèsonn poko genyen yon match. Se ou ki ka premye a!</Empty> : (<>
        <div className="podium">
          {[1, 0, 2].map(k => rows[k] ? (
            <div key={k} className={'podium-col p' + (k + 1)}>
              {k === 0 && <span className="crown" aria-hidden>♛</span>}
              <Avatar name={rows[k]!.name} tone={k === 0 ? 'green' : 'blue'} />
              <div className="podium-name">{rows[k]!.name}</div>
              <div className="podium-step"><b>{rows[k]!.rank}</b><span>{fmt(rows[k]!.matches_won)}</span></div>
            </div>
          ) : <div key={k} className="podium-col empty" />)}
        </div>
        {rows.length > 3 && <table className="t">
          <thead><tr><th scope="col" style={{ width: '14%' }}>#</th><th scope="col" style={{ width: '56%' }}>Jwè</th><th scope="col" style={{ width: '30%' }}>Genyen</th></tr></thead>
          <tbody>
            {rows.slice(3).map(r => (
              <tr key={r.rank}><th scope="row" className={r.rank <= 3 ? 'green' : ''}>{r.rank}</th><td>{r.name}</td><td>{fmt(r.matches_won)}</td></tr>
            ))}
          </tbody>
        </table>}
      </>)}
      {me && <div className="me-rank sticky-bottom"><span>#{me.rank} · Ou ({me.name})</span><span>{fmt(me.matches_won)}</span></div>}
    </Page>
  );
}
