import { useEffect, useState } from 'react';
import { Avatar, Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { supabase } from '../lib/supabase';
import { fmt } from '../lib/format';
import { ChampionBadge, ProBadge, usePros, PlayerBadges } from '../lib/pro';
import { toneOf } from './Home';

interface Row { rank: number; name: string; matches_won: number }

export default function Top10() {
  const [rows, setRows] = useState<Row[] | null>(null);
  const pro = usePros([], (rows ?? []).map(r => r.name));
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
    <Page nav className="v3-top">
      <TitleBar title="Top 10 jwè" />
      <div className="small muted">Klase selon match genyen</div>
      {error ? <ErrorBox message={error} retry={load} /> : !rows ? <Spinner /> : !rows.length ? <Empty>Pèsonn poko genyen yon match. Se ou ki ka premye a!</Empty> : (<>
        <div className="podium3">
          {[1, 0, 2].map(k => rows[k] ? (
            <div key={k} className={'pd3 p' + (k + 1)}>
              {k === 0 && <span className="crown3" aria-hidden>♛</span>}
              <span className={'av-ring' + (pro.name(rows[k]!.name) ? ' pro' : '')}><Avatar name={rows[k]!.name} tone={k === 0 ? 'gold' : toneOf(rows[k]!.name)} /></span>
              <div className="pd3-name">{rows[k]!.name}</div>
              {pro.champName(rows[k]!.name) && <ChampionBadge />}{pro.name(rows[k]!.name) && <ProBadge />}
              <div className="pd3-step"><b>{rows[k]!.rank}</b><span>{fmt(rows[k]!.matches_won)} genyen</span></div>
            </div>
          ) : <div key={k} className="pd3 empty" />)}
        </div>
        {rows.length > 3 && (
          <section className="card3 rank-list3">
            {rows.slice(3).map(r => (
              <div key={r.rank} className="rank3"><span className="rk">{r.rank}</span><Avatar name={r.name} tone={toneOf(r.name)} /><span className="grow">{r.name}<PlayerBadges pro={pro.name(r.name)} champ={pro.champName(r.name)} /></span><b>{fmt(r.matches_won)}</b></div>
            ))}
          </section>
        )}
      </>)}
      {me && <div className="rank3 me sticky-bottom me3"><span className="rk">{me.rank}</span><Avatar name={me.name} tone="gold" /><span className="grow">Ou menm ({me.name})</span><b>{fmt(me.matches_won)}</b></div>}
    </Page>
  );
}
