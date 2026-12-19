import { useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { Avatar, ErrorBox, Page, Spinner } from '../components/ui';
import { today, useIsDesktop } from '../components/frame';
import { useFriends } from '../lib/friends';
import { useSession } from '../lib/session';
import { useGame } from '../lib/game';
import { useRanking, useWaitingTables } from '../lib/lobby';
import { FriendsPanel } from '../components/friends-panel';
import { InviteButton } from '../components/share-invite';
import { fmt } from '../lib/format';
import { rpc } from '../lib/api';
import { avatarUrl } from '../lib/avatar';
import { ChampionBadge, ProBadge, isChampion, isPro, usePros, PlayerBadges } from '../lib/pro';
import { FriendsStrip, PlayHero, StatsStrip, TableCard, V3Icon, WalletActions, WalletTile } from '../components/v3';

export default function Home() {
  return useIsDesktop() ? <HomeDesktop /> : <HomeMobile />;
}

function HomeMobile() {
  const { profile } = useSession();
  const { myTableId } = useGame();
  const { list } = useWaitingTables();
  const name = profile?.name ?? '';
  return (
    <Page nav size="wide" className="v3-home">
      <div className="home-head3">
        <Link to="/pwofil" aria-label="Pwofil mwen" className={'av-ring' + (isPro(profile) ? ' pro' : '')}>
          <Avatar name={name || '…'} tone="gold" src={avatarUrl(profile?.avatar_path)} />
        </Link>
        <div className="grow"><div className="hello">Bonjou,</div><div className="name">{name || '…'} {isChampion(profile) && <ChampionBadge />} {isPro(profile) && <ProBadge />}</div></div>
        <Link className="round-btn" to="/pwofil" aria-label="Estatistik mwen"><V3Icon n="chart" s={18} /></Link>
      </div>
      {myTableId && (
        <Link className="banner" to={`/tab/${myTableId}`}>Ou gen yon match k ap jwe. Tounen sou tab la →</Link>
      )}
      <div className="stack-14">
        <WalletTile />
        <WalletActions />
        <PlayHero waiting={list ? list.length : null} />
        <Link className="champ-promo" to="/chanpyona"><span aria-hidden>🏆</span><span className="grow"><b>Chanpyona</b><small>Enskri epi genyen pòt la</small></span><span aria-hidden>→</span></Link>
        <FriendsStrip />
        <InviteButton />
        <StatsStrip />
        <nav className="home-links">
          <Link to="/top10">Top 10</Link><Link to="/istwa">Istwa token</Link><Link to="/reg">Règ jwèt la</Link>
          {profile?.role === 'admin' && <Link to="/admin">Panèl admin</Link>}
        </nav>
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


function HomeDesktop() {
  const { profile: p } = useSession();
  const { myTableId, refreshMyTable } = useGame();
  const { friends } = useFriends();
  const nav = useNavigate();
  const { list, error } = useWaitingTables();
  const { rows, me } = useRanking(10);
  const [joinError, setJoinError] = useState('');
  const pro = usePros([], (list ?? []).slice(0, 6).flatMap(t => t.names).concat((rows ?? []).map(r => r.name)));
  const friendNames = new Set((friends ?? []).filter(f => f.status === 'friend').map(f => f.name.toLowerCase()));
  const join = async (id: string) => {
    setJoinError('');
    try { await rpc('table_join', { p_table: id }); await refreshMyTable(); nav(`/tab/${id}`); }
    catch (e) { setJoinError((e as Error).message); }
  };
  const canAfford = (t: { is_demo?: boolean; stake: number }) => !p || (t.is_demo ? p.demo_balance : p.balance) >= t.stake;

  return (
    <div className="dash3">
      <div className="d3-main">
        <header className="d3-head">
          <div className="grow">
            <h1>Bonjou, {p?.name ?? ''}</h1>
            <p>{today()}{list ? ` · ${list.length} tab ap tann jwè kounye a` : ''}</p>
          </div>
          {isChampion(p) && <Link className="pro-pill" to="/chanpyona"><ChampionBadge />Chanpyon</Link>}
          {isPro(p) && <Link className="pro-pill" to="/badj"><ProBadge />Jwè pwofesyonèl</Link>}
          <Link to="/pwofil" aria-label="Pwofil mwen" className={'av-ring big' + (isPro(p) ? ' pro' : '')}><Avatar name={p?.name ?? '?'} tone="gold" src={avatarUrl(p?.avatar_path)} /></Link>
        </header>
        {myTableId && <Link className="banner" to={`/tab/${myTableId}`}>Ou gen yon match k ap jwe. Tounen sou tab la →</Link>}
        <div className="d3-top">
          <WalletTile actions />
          <PlayHero waiting={list ? list.length : null} desktop />
        </div>
        <Link className="champ-promo" to="/chanpyona"><span aria-hidden>🏆</span><span className="grow"><b>Chanpyona</b><small>Enskri nan yon chanpyona 8 oswa 16 jwè, oswa gade tab yo an dirèk</small></span><span aria-hidden>→</span></Link>
        <section className="stack-12">
          <div className="sec-head"><h3>Tab k ap tann jwè</h3><Link to="/jwe">Wè tout tab yo</Link></div>
          {joinError && <ErrorBox message={joinError} />}
          {error ? <ErrorBox message={error} /> : !list ? <Spinner /> : !list.length ? (
            <div className="state empty">Pa gen tab k ap tann pou kounye a. <Link className="btn v3 small" to="/jwe?kreye=1">Kreye youn</Link></div>
          ) : (
            <div className="table-grid3">
              {list.slice(0, 6).map(t => (
                <TableCard key={t.id} t={t} pro={pro.name} friendNames={friendNames} onJoin={() => join(t.id)}
                  disabled={!!myTableId || !canAfford(t)} blockedLabel={canAfford(t) ? undefined : 'Pa ase'} />
              ))}
            </div>
          )}
        </section>
        <StatsStrip net />
      </div>

      <aside className="d3-side">
        <FriendsPanel />
        <InviteButton />
        <section className="panel">
          <div className="panel-head"><h2 className="h2">Top 10</h2><div className="grow" /><Link className="small" to="/top10">Wè tout</Link></div>
          {!rows ? <Spinner /> : !rows.length ? <p className="muted small">Pèsonn poko genyen yon match.</p> : (
            <div className="rank-list3">
              {rows.slice(0, 5).map(r => (
                <div key={r.rank} className="rank3"><span className={'rk' + (r.rank === 1 ? ' gold' : '')}>{r.rank}</span><Avatar name={r.name} tone={toneOf(r.name)} /><span className="grow">{r.name}<PlayerBadges pro={pro.name(r.name)} champ={pro.champName(r.name)} /></span><b>{fmt(r.matches_won)}</b></div>
              ))}
              {me && <div className="rank3 me"><span className="rk">{me.rank}</span><Avatar name={me.name} tone="gold" /><span className="grow">Ou menm</span><b>{fmt(me.matches_won)}</b></div>}
            </div>
          )}
        </section>
      </aside>
    </div>
  );
}
