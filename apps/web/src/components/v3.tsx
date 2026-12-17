// Design v3 building blocks (mockups-v3). Display only: every action calls the same
// functions as before (table_join, demo_refill, links), nothing here moves tokens by itself.
import { Link } from 'react-router-dom';
import { Avatar } from './ui';
import { DemoBadge, DemoRefill } from './wallet';
import { Domino } from './Domino';
import { avatarUrl } from '../lib/avatar';
import { fmt, goal } from '../lib/format';
import { useSession } from '../lib/session';
import { useFriends } from '../lib/friends';
import { HtgValue, ProBadge } from '../lib/pro';
import { toneOf } from '../pages/Home';
import type { LobbyTable } from '../lib/types';

/** Small stroke icons used by the v3 screens. */
const PATHS: Record<string, string> = {
  plus: 'M12 5v14M5 12h14',
  out: 'M12 4v11M7.5 10.5 12 15l4.5-4.5M5 20h14',
  back: 'M15 5l-7 7 7 7',
  chart: 'M5 20V10M12 20V4M19 20v-7',
  lock: 'M5 10.5h14v10H5zM8 10.5V8a4 4 0 0 1 8 0v2.5',
  sound: 'M4 9.5h3.5L12 5.5v13l-4.5-4H4zM16 9c1.3 1.6 1.3 4.4 0 6M18.6 6.5c2.8 3 2.8 8 0 11',
  mute: 'M4 9.5h3.5L12 5.5v13l-4.5-4H4zM16 9.5l5 5M21 9.5l-5 5',
};
export const V3Icon = ({ n, s = 20, w = 2 }: { n: keyof typeof PATHS | string; s?: number; w?: number }) => (
  <svg width={s} height={s} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={w} strokeLinecap="round" strokeLinejoin="round" aria-hidden>
    <path d={PATHS[n]} />
  </svg>
);

/** The signature balance card: an ivory domino split in two, real tokens | demo tokens. */
export function WalletTile({ actions = false }: { actions?: boolean }) {
  const { profile } = useSession();
  return (
    <section className="wallet-tile" aria-label="Token ou yo">
      <div className="wt-halves">
        <div className="wt-half">
          <div className="wt-lbl">Token reyèl</div>
          <div className="wt-big">{profile ? fmt(profile.balance) : '…'}</div>
          <HtgValue tokens={profile?.balance} className="wt-sub" />
        </div>
        <div className="wt-half demo">
          <div className="wt-lbl">Token demo</div>
          <div className="wt-big">{profile ? fmt(profile.demo_balance) : '…'}</div>
          <div className="wt-sub"><DemoRefill className="wt-refill" /></div>
        </div>
      </div>
      {actions && (
        <div className="wt-actions">
          <Link className="btn v3" to="/achte"><V3Icon n="plus" s={18} w={2.4} />Achte token</Link>
          <Link className="btn v3 dark" to="/retre"><V3Icon n="out" s={18} />Retire kòb</Link>
        </div>
      )}
    </section>
  );
}

/** "Achte token" / "Retire kòb" under the wallet on phones. */
export const WalletActions = () => (
  <div className="wt-actions phone">
    <Link className="btn v3" to="/achte"><V3Icon n="plus" s={18} w={2.4} />Achte token</Link>
    <Link className="btn v3 dark" to="/retre"><V3Icon n="out" s={18} />Retire kòb</Link>
  </div>
);

/** Big "Ann bwase yon ti domino" card with the number of tables waiting. */
export function PlayHero({ waiting, desktop = false }: { waiting: number | null; desktop?: boolean }) {
  return (
    <section className={'play-hero' + (desktop ? ' desk' : '')}>
      {waiting !== null && <span className="live-dot"><i />{waiting === 0 ? 'Pa gen tab k ap tann' : `${waiting} tab ap tann jwè`}</span>}
      <h2>Ann bwase yon ti domino</h2>
      <p>{desktop ? '2 oswa 4 jwè · pa pati oswa pa pwen' : '2 oswa 4 jwè · 7 domino pou chak'}</p>
      <div className="row-gap wrap">
        <Link className="btn v3" to="/jwe">Jwe kounye a</Link>
        {desktop && <Link className="btn v3 ghost" to="/jwe?kreye=1">Kreye yon tab</Link>}
      </div>
    </section>
  );
}

/** Online friends as a row of round faces (phone home). */
export function FriendsStrip() {
  const { friends } = useFriends();
  const online = (friends ?? []).filter(f => f.status === 'friend' && f.online).slice(0, 4);
  return (
    <section className="stack-10">
      <div className="sec-head"><h3>Zanmi online</h3><Link to="/zanmi">Wè tout</Link></div>
      <div className="friend-strip">
        {online.map(f => (
          <Link key={f.id} to="/zanmi" className="fs-item">
            <span className="av-wrap"><Avatar name={f.name} tone={toneOf(f.name)} src={avatarUrl(f.avatar)} /><i className="dot on" aria-hidden /></span>
            <b>{f.name}</b>
            <small>{f.table?.status === 'playing' ? 'ap jwe' : f.table ? 'sou tab' : 'online'}</small>
          </Link>
        ))}
        <Link to="/zanmi" className="fs-item add"><span className="fs-plus" aria-hidden>+</span><b>Envite</b><small>&nbsp;</small></Link>
      </div>
      {!online.length && <p className="sub">Okenn zanmi pa online kounye a.</p>}
    </section>
  );
}

/** Matches, win rate, 2 kabès (and net tokens on a laptop). */
export function StatsStrip({ net = false }: { net?: boolean }) {
  const { profile: p } = useSession();
  const rate = p?.matches_played ? Math.round((100 * p.matches_won) / p.matches_played) : 0;
  const n = p ? Number(p.tokens_won) - Number(p.tokens_staked) : 0;
  return (
    <section className={'stats-strip' + (net ? ' four' : '')}>
      <div><b>{fmt(p?.matches_played ?? 0)}</b><span>{net ? 'Match jwe' : 'Match'}</span></div>
      <div><b className="green">{rate}%</b><span>{net ? 'Match genyen' : 'Genyen'}</span></div>
      <div><b className="gold">{fmt(p?.kabes_count ?? 0)}</b><span>{net ? 'Fwa 2 kabès' : 'Kabès'}</span></div>
      {net && <div><b>{n > 0 ? '+' : ''}{fmt(n)}</b><span>Token net</span></div>}
    </section>
  );
}

/** A table seen from above: wooden rim, blue felt, a face (or an empty dashed seat) on each side. */
export function MiniTable({ names, size, pro }: { names: (string | null)[]; size: number; pro?: (n?: string | null) => boolean }) {
  const spots = size === 2 ? ['t', 'b'] : ['t', 'r', 'b', 'l'];
  return (
    <div className="mini-table" aria-hidden>
      <div className="mt-felt" />
      {spots.map((s, i) => {
        const n = names[i];
        return n
          ? <span key={i} className={`mt-seat ${s} tone-${toneOf(n)}${pro?.(n) ? ' pro' : ''}`}>{initials(n)}</span>
          : <span key={i} className={`mt-seat ${s} empty`} />;
      })}
    </div>
  );
}
const initials = (n: string) => {
  const p = n.trim().split(/\s+/);
  return (p.length > 1 ? p[0]![0]! + p[1]![0]! : n.trim().slice(0, 2)).toUpperCase();
};

/** One waiting table in the lobby / home lists. */
export function TableCard({ t, pro, friendNames, onJoin, disabled, blockedLabel }: {
  t: LobbyTable; pro: (n?: string | null) => boolean; friendNames?: Set<string>;
  onJoin: () => void; disabled?: boolean; blockedLabel?: string;
}) {
  const seated = t.names.filter((n): n is string => !!n);
  const host = seated[0] ?? '…';
  const left = t.size - seated.length;
  const isFriend = friendNames?.has(host.toLowerCase());
  return (
    <article className={'table-card3' + (t.is_demo ? ' demo' : '')}>
      <MiniTable names={t.names} size={t.size} pro={pro} />
      <div className="tc-meta">
        <b>{host} {pro(host) && <ProBadge />}{isFriend && <span className="tag-friend">Zanmi</span>}{t.is_demo && <DemoBadge small />}</b>
        <p>{t.size} jwè · {goal(t.mode, t.target)}</p>
        <p className={left <= 1 ? 'last' : 'left'}>{left <= 0 ? 'Plen' : left === 1 ? (t.size === 2 ? '1 plas rete' : 'Dènye plas!') : `${left} plas rete`}</p>
        {seated.slice(1).some(n => pro(n)) && <p className="pro-line"><ProBadge /> {seated.slice(1).filter(n => pro(n)).join(', ')}</p>}
      </div>
      <div className="tc-stake">
        <span className="num">{fmt(t.stake)}</span>
        <small>{t.is_demo ? 'token demo' : 'token'}</small>
        <button className="btn v3 small" disabled={disabled} onClick={onJoin}>{blockedLabel ?? 'Antre'}</button>
      </div>
    </article>
  );
}

/** A domino picture for token packs: more pips for bigger packs. */
export const PackDomino = ({ k }: { k: number }) => {
  const tiles: [number, number][] = [[1, 0], [5, 0], [6, 6], [6, 5], [6, 6]];
  return <Domino tile={tiles[Math.min(k, tiles.length - 1)]!} vertical className="pack-dom" />;
};
