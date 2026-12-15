import { useEffect, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { Avatar, ErrorBox, Icon, Logo, Page, Spinner } from '../components/ui';
import { useIsDesktop } from '../components/frame';
import { useSession } from '../lib/session';
import { useGame } from '../lib/game';
import { useRanking, useWaitingTables } from '../lib/lobby';
import { supabase } from '../lib/supabase';
import { rpc } from '../lib/api';
import { DemoBadge, DemoCard } from '../components/wallet';
import { FriendsPanel } from '../components/friends-panel';
import { avatarUrl } from '../lib/avatar';
import { fmt, goal, LEDGER_LABEL, shortDate, signed } from '../lib/format';

export default function Home() {
  return useIsDesktop() ? <HomeDesktop /> : <HomeMobile />;
}

function HomeMobile() {
  const { profile } = useSession();
  const { myTableId } = useGame();
  const name = profile?.name ?? '';
  return (
    <Page nav size="wide">
      <div className="home-head">
        <div className="who-am-i">
          <Link to="/pwofil" aria-label="Pwofil mwen"><Avatar name={name || '…'} tone="green" src={avatarUrl(profile?.avatar_path)} /></Link>
          <div><div className="sub">Bonjou</div><div className="b">{name || '…'}</div></div>
        </div>
        <Logo size={18} />
      </div>
      {myTableId && (
        <Link className="banner" to={`/tab/${myTableId}`}>Ou gen yon match k ap jwe. Tounen sou tab la →</Link>
      )}
      <div className="home-grid">
        <div className="stack-12">
          <section className="balance-card">
            <div>
              <div className="b small">Token reyèl ou genyen</div>
              <div className="big-number">{profile ? fmt(profile.balance) : '…'}</div>
            </div>
            <div className="stack-8" style={{ alignItems: 'flex-end' }}>
              <Link className="btn pill navy" to="/achte">+ Achte</Link>
              <Link className="small" to="/retre">Retire kòb →</Link>
              {profile?.role === 'admin' && <Link className="small" to="/admin">Panèl admin →</Link>}
            </div>
          </section>
          <DemoCard />
          <Link className="play-card" to="/jwe">
            <span className="btn primary play">Jwe kounye a <Icon name="arrow" size={26} /></span>
          </Link>
        </div>
        <div className="grid-2 home-tiles">
          <Link className="tile-link" to="/pwofil"><Icon name="stats" />Pwofil ak estatistik</Link>
          <Link className="tile-link" to="/top10"><Icon name="trophy" />Top 10 jwè</Link>
          <Link className="tile-link" to="/istwa"><Icon name="clock" />Istwa token</Link>
          <Link className="tile-link" to="/reg"><Icon name="rules" />Règ jwèt la</Link>
        </div>
        <FriendsPanel />
      </div>
    </Page>
  );
}

/** Seat bars: green = taken, grey = free. */
export const SeatBars = ({ taken, size }: { taken: number; size: number }) => (
  <span className="seat-bars" aria-label={`${taken}/${size} plas pran`}>
    {Array.from({ length: size }, (_, i) => <i key={i} className={i < taken ? 'on' : ''} />)}
  </span>
);

const TONES = ['blue', 'green', 'gold', 'pink'] as const;
export const toneOf = (name: string) => TONES[[...name].reduce((a, c) => a + c.charCodeAt(0), 0) % TONES.length]!;

interface LedgerRow { id: number; delta: number; kind: string; note: string | null; created_at: string; wallet?: string }

function HomeDesktop() {
  const { profile } = useSession();
  const { myTableId, refreshMyTable } = useGame();
  const nav = useNavigate();
  const { list, error } = useWaitingTables();
  const { rows, me } = useRanking(10);
  const [recent, setRecent] = useState<LedgerRow[] | null>(null);
  const [joinError, setJoinError] = useState('');
  useEffect(() => {
    void supabase.from('ledger').select('id, delta, kind, note, created_at, wallet').order('id', { ascending: false }).limit(4)
      .then(({ data }) => setRecent(((data ?? []) as LedgerRow[]).map(r => ({ ...r, delta: Number(r.delta) }))));
  }, [profile?.balance, profile?.demo_balance]);

  const join = async (id: string) => {
    setJoinError('');
    try { await rpc('table_join', { p_table: id }); await refreshMyTable(); nav(`/tab/${id}`); }
    catch (e) { setJoinError((e as Error).message); }
  };
  const p = profile;
  const rate = p?.matches_played ? Math.round((100 * p.matches_won) / p.matches_played) : 0;
  const net = p ? Number(p.tokens_won) - Number(p.tokens_staked) : 0;
  const label = (r: LedgerRow) => r.kind === 'purchase' && r.note ? `Acha ${r.note === 'moncash' ? 'MonCash' : 'NatCash'}` : LEDGER_LABEL[r.kind] ?? r.kind;

  return (
    <div className="dash">
      <div className="dash-main">
        {myTableId && <Link className="banner" to={`/tab/${myTableId}`}>Ou gen yon match k ap jwe. Tounen sou tab la →</Link>}
        <section className="hero-card">
          <div className="hero-text">
            <h1 className="hero-title">Bonjou {p?.name ?? ''}!<br /><span className="green">Ann tize yon domino.</span></h1>
            <p className="muted">Domino Ayisyen an dirèk, 2 oswa 4 jwè. Ganyan an pran pòt la.</p>
            <div className="hero-actions">
              <Link className="btn primary" to="/jwe">Jwe kounye a <Icon name="arrow" size={20} /></Link>
              <Link className="btn outline" to="/jwe">Kreye yon tab</Link>
            </div>
          </div>
        </section>

        <div className="kpis">
          <div className="kpi"><b>{fmt(p?.matches_played ?? 0)}</b><span>Match jwe</span></div>
          <div className="kpi"><b>{rate}%</b><span>Match genyen</span></div>
          <div className="kpi blue"><b>{fmt(p?.kabes_count ?? 0)}</b><span>Fwa 2 kabès</span></div>
          <div className={'kpi ' + (net >= 0 ? 'green-fill' : '')}><b>{signed(net)}</b><span>Token net</span></div>
        </div>

        <section className="panel">
          <div className="panel-head">
            <h2 className="h2">Tab k ap tann jwè</h2>
            <span className="live-chip"><i />Andirèk</span>
            <div className="grow" />
            <Link className="small" to="/jwe">Wè tout →</Link>
          </div>
          {joinError && <ErrorBox message={joinError} />}
          {error ? <ErrorBox message={error} /> : !list ? <Spinner /> : !list.length ? (
            <div className="state empty">Pa gen tab k ap tann pou kounye a. <Link className="btn primary small" to="/jwe">Kreye youn</Link></div>
          ) : (
            <table className="wait-table">
              <thead><tr><th>Lame</th><th>Objektif</th><th>Plas</th><th>Miz</th><th /></tr></thead>
              <tbody>
                {list.slice(0, 6).map(t => {
                  const seated = t.names.filter(Boolean);
                  const host = seated[0] ?? '…';
                  return (
                    <tr key={t.id}>
                      <td><div className="host"><Avatar name={host} tone={toneOf(host)} /><div><b>{host}</b><div className="sub">{t.size} jwè · {seated.length}/{t.size} chita</div></div></div></td>
                      <td>{goal(t.mode, t.target)}</td>
                      <td><SeatBars taken={seated.length} size={t.size} /></td>
                      <td><b>{fmt(t.stake)}</b> <span className="sub">token</span> {t.is_demo && <DemoBadge small />}</td>
                      <td className="right"><button className="btn primary small" disabled={!!myTableId} onClick={() => join(t.id)}>Antre</button></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          )}
        </section>
      </div>

      <aside className="dash-side">
        <DemoCard />
        <FriendsPanel />
        <section className="panel">
          <div className="panel-head"><h2 className="h2">Top 10</h2><div className="grow" /><Link className="small" to="/top10">Wè tout →</Link></div>
          {!rows ? <Spinner /> : !rows.length ? <p className="muted small">Pèsonn poko genyen yon match.</p> : (
            <>
              <div className="podium mini">
                {[1, 0, 2].map(k => rows[k] ? (
                  <div key={k} className={'podium-col p' + (k + 1)}>
                    {k === 0 && <span className="crown" aria-hidden>♛</span>}
                    <Avatar name={rows[k]!.name} tone={k === 0 ? 'green' : 'blue'} />
                    <div className="podium-name">{rows[k]!.name}</div>
                    <div className="podium-step"><b>{rows[k]!.rank}</b></div>
                  </div>
                ) : <div key={k} className="podium-col empty" />)}
              </div>
              <div className="rank-list">
                {rows.slice(3, 6).map(r => (
                  <div key={r.rank} className="rank-row"><span className="sub">{r.rank}</span><Avatar name={r.name} tone={toneOf(r.name)} /><span className="grow">{r.name}</span><b>{fmt(r.matches_won)}</b></div>
                ))}
                {me && <div className="rank-row me"><span>{me.rank}</span><Avatar name={me.name} tone="green" /><span className="grow b">Ou ({me.name})</span><b>{fmt(me.matches_won)}</b></div>}
              </div>
            </>
          )}
        </section>
        <section className="panel">
          <div className="panel-head"><h2 className="h2">Dènye aktivite</h2><div className="grow" /><Link className="small" to="/istwa">Istwa →</Link></div>
          {!recent ? <Spinner /> : !recent.length ? <p className="muted small">Ou poko gen okenn tranzaksyon.</p> : (
            <div className="rank-list">
              {recent.map(r => (
                <div key={r.id} className="act-row">
                  <span className={'tag ' + (r.delta > 0 ? 'win' : 'loss')}>{r.delta > 0 ? 'Antre' : 'Soti'}</span>
                  <div className="grow"><div>{label(r)} {r.wallet === 'demo' && <DemoBadge small />}</div><div className="sub">{shortDate(r.created_at)}</div></div>
                  <b className={r.delta > 0 ? 'green' : 'red'}>{signed(r.delta)}</b>
                </div>
              ))}
            </div>
          )}
        </section>
      </aside>
    </div>
  );
}
