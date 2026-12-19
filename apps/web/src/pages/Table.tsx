import { useEffect, useRef, useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { handPoints, type Side } from '@tize/engine';
import { Board } from '../components/Board';
import { Domino } from '../components/Domino';
import { Avatar, ErrorBox, Page, Spinner, Tally, TitleBar } from '../components/ui';
import { useIsDesktop } from '../components/frame';
import { toneOf } from './Home';
import { useGame, useTable } from '../lib/game';
import { useSession } from '../lib/session';
import { rpc } from '../lib/api';
import { FINISH_LABEL, fmt, goal } from '../lib/format';
import { isMuted, setMuted, sounds } from '../lib/sound';
import type { TableView } from '../lib/types';
import { DemoBadge } from '../components/wallet';
import { FriendsPanel } from '../components/friends-panel';
import { EMOJIS, EmojiBubble, EmojiPicker, useTableEmotes } from '../lib/emotes';
import { V3Icon } from '../components/v3';
import { HtgValue, ProBadge, ProCheer, ProWelcome, usePros, PlayerBadges } from '../lib/pro';
import { ChampCheckIn, ChampMatchEnd, ChampPill, Spectate } from './ChampTable';

/** Token unit for a table: demo tables pay in demo tokens. */
const unitOf = (t: TableView) => (t.isDemo ? 'token demo' : 'token');

/** Runs an RPC and returns an error message in Creole, or '' on success. */
async function act(fn: string, args: Record<string, unknown>) {
  try { await rpc(fn, args); return ''; } catch (e) { return (e as Error).message; }
}

export default function TablePage() {
  const { id } = useParams();
  const { view, online, reload } = useTable(id);
  const { myTableId } = useGame();
  const nav = useNavigate();
  // One seat per account: if you now sit at another live table (e.g. after "Revanj"), go there.
  useEffect(() => { if (myTableId && myTableId !== id && view?.finished) nav(`/tab/${myTableId}`, { replace: true }); }, [myTableId, id, view?.finished, nav]);

  if (view === undefined) return <Page size="narrow"><Spinner /></Page>;
  if (view === null || view.status === 'cancelled') {
    return <Page size="narrow"><h1 className="h1">Tab sa a pa disponib</h1><p className="muted">Tab la fèmen oswa li pa egziste.</p><Link className="btn primary big" to="/jwe">Gade lòt tab yo</Link></Page>;
  }
  if (view.championshipId) {
    if (view.seat < 0) return <Spectate t={view} online={online} />;
    if (view.finished) return <ChampMatchEnd t={view} />;
    if (!view.started) return <ChampCheckIn t={view} reload={reload} />;
  }
  if (view.seat < 0) return <Invite t={view} reload={reload} />;
  if (view.finished) return <MatchEnd t={view} />;
  if (view.started) return <><Game t={view} online={online} reload={reload} /><ProWelcome tableId={view.id} round={view.round} names={view.names} seat={view.seat} /></>;
  return <Waiting t={view} reload={reload} />;
}

// ----------------------------------------------------------------- table seen before the match (v3)
/** The wooden table with every seat on the rim: you at the bottom, the others around. */
export function SeatsTable({ t, pro, center }: { t: TableView; pro: { name: (n?: string | null) => boolean; champName?: (n?: string | null) => boolean }; center: React.ReactNode }) {
  const n = t.size;
  const me = t.seat >= 0 ? t.seat : 0;
  const spot = (k: number) => (n === 2 ? (k === 0 ? 'bottom' : 'top') : (['bottom', 'right', 'top', 'left'][k] ?? 'top'));
  return (
    <section className={'g3-table wait n' + n}>
      <div className="g3-felt wait-felt">{center}</div>
      {Array.from({ length: n }, (_, k) => {
        const i = (me + k) % n;
        const name = t.names[i];
        return (
          <div key={i} className={`rim-seat ${spot(k)}${name ? '' : ' empty'}${name && pro.name(name) ? ' pro' : ''}`}>
            <div className="rs-av">{name ? <Avatar name={name} tone={i === t.seat ? 'gold' : toneOf(name)} /> : <span className="seat-empty" aria-hidden>+</span>}</div>
            <div className="rs-name">{name ? <>{name}{i === t.seat ? ' (ou)' : ''}<PlayerBadges pro={pro.name(name)} champ={pro.champName?.(name)} /></> : 'Ap tann…'}</div>
          </div>
        );
      })}
    </section>
  );
}

// ----------------------------------------------------------------- invite link
function Invite({ t, reload }: { t: TableView; reload: () => Promise<void> }) {
  const { profile } = useSession();
  const { refreshMyTable } = useGame();
  const [error, setError] = useState('');
  if (t.status !== 'waiting') {
    return <Page size="narrow"><h1 className="h1">Tab sa a pa disponib</h1><p className="muted">Match la deja kòmanse.</p><Link className="btn primary big" to="/jwe">Gade lòt tab yo</Link></Page>;
  }
  const players = t.names.filter(Boolean);
  const pro = usePros([], t.names);
  const short = !!profile && (t.isDemo ? profile.demo_balance : profile.balance) < t.stake;
  return (
    <Page size="narrow" className="wait3">
      <TitleBar title="Envitasyon" to="/jwe" label="Tab yo" />
      <span className="info-pill3 solo">{t.isDemo && <><DemoBadge small /> </>}{t.size} jwè · {goal(t.mode, t.target)} · miz {fmt(t.stake)} {unitOf(t)}</span>
      <SeatsTable t={t} pro={pro} center={<div className="wf-center"><small>{players.length}/{t.size} jwè chita</small><b>Vin jwe!</b><span>Pòt la: {fmt(t.stake * t.size)} {unitOf(t)}</span></div>} />
      {t.isDemo && <p className="wallet-note">Tab demo: miz la se token demo. Pa gen kòb reyèl sou tab sa a.</p>}
      {short && <ErrorBox message={`Ou pa gen ase ${unitOf(t)} pou tab sa a.`} />}
      {error && <ErrorBox message={error} />}
      <button className="btn v3 big3" onClick={async () => {
        const e = await act('table_join', { p_table: t.id }); setError(e);
        if (!e) { await refreshMyTable(); await reload(); }
      }}>Antre ({fmt(t.stake)} {unitOf(t)})</button>
    </Page>
  );
}

// ----------------------------------------------------------------- waiting room
function Waiting({ t, reload }: { t: TableView; reload: () => Promise<void> }) {
  const nav = useNavigate();
  const { refreshMyTable } = useGame();
  const [msg, setMsg] = useState('');
  const link = `${location.origin}/tab/${t.id}`;
  const share = async () => {
    const text = `Vin jwe domino avè m sou Tize Domino (${goal(t.mode, t.target)}, miz ${t.stake} ${unitOf(t)})`;
    try {
      if (navigator.share) await navigator.share({ title: 'Tize Domino', text, url: link });
      else { await navigator.clipboard.writeText(link); setMsg('Lyen an kopye!'); }
    } catch { /* cancelled */ }
  };
  const leave = async () => {
    const e = await act('table_leave', { p_table: t.id });
    if (e) { setMsg(e); return void reload(); }
    await refreshMyTable();
    nav('/jwe');
  };
  const seated = t.names.filter(Boolean).length;
  const pro = usePros([], t.names);
  const pros = t.names.filter((n): n is string => !!n && pro.name(n));
  return (
    <Page size="narrow" className="wait3">
      {t.isDemo && <div className="demo-banner">TAB DEMO · token demo sèlman</div>}
      <div className="g3-bar">
        <Link className="round-btn" to="/akey" aria-label="Akèy" title="Ou rete chita sou tab la"><V3Icon n="back" s={20} /></Link>
        <span className="info-pill3">{goal(t.mode, t.target)} · miz {fmt(t.stake)} · <b className="gold">pòt {fmt(t.pot)}</b></span>
      </div>
      <ProCheer names={pros} me={t.names[t.seat]} />
      <SeatsTable t={t} pro={pro} center={
        <div className="wf-center"><small>Ap tann jwè</small><b>{seated}/{t.size}</b><span>Match la kòmanse lè tout plas yo plen</span></div>
      } />
      <div className="card3 share3">
        <div className="sec-head"><h3>Envite moun</h3></div>
        <div className="invite"><code>{link}</code></div>
        <button className="btn v3 big3" onClick={share}>Pataje lyen an</button>
        {msg && <div className="center small">{msg}</div>}
      </div>
      <FriendsPanel tableId={t.id} />
      <button className="btn v3 ghost big3" onClick={leave}>Kite tab la (ou jwenn miz ou tounen)</button>
    </Page>
  );
}

// ----------------------------------------------------------------- game
export function useCountdown(deadline: number | null) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => { if (!deadline) return; const i = setInterval(() => setNow(Date.now()), 500); return () => clearInterval(i); }, [deadline]);
  return deadline ? Math.max(0, Math.ceil((deadline - now) / 1000)) : null;
}

function Game({ t, online, reload }: { t: TableView; online: boolean; reload: () => Promise<void> }) {
  const [selected, setSelected] = useState<number | null>(null);
  const [error, setError] = useState('');
  const [muted, setMute] = useState(isMuted());
  const left = useCountdown(t.deadline);
  const desktop = useIsDesktop();
  const myTurn = t.turn === t.seat && !t.result;
  const prev = useRef({ chain: 0, passed: 0, myTurn: false, round: 0 });
  const emo = useTableEmotes(t.id, t.seat);
  const pro = usePros([], t.names);
  const proTag = (i: number) => <PlayerBadges pro={pro.name(t.names[i])} champ={pro.champName(t.names[i])} />;

  // Sounds and vibration
  useEffect(() => {
    const p = prev.current;
    const chain = t.chain?.length ?? 0, passed = t.passed?.length ?? 0;
    if (t.round === p.round && chain > p.chain) sounds.slam();
    if (t.round === p.round && passed > p.passed) sounds.pass();
    if (myTurn && !p.myTurn) sounds.turn();
    prev.current = { chain, passed, myTurn, round: t.round ?? 0 };
    setSelected(null);
  }, [t, myTurn]);

  const play = async (i: number, side: Side) => {
    setError(''); setSelected(null);
    const e = await act('game_play', { p_table: t.id, p_i: i, p_side: side });
    if (e) { setError(e); void reload(); }
  };
  const onTile = (i: number) => {
    const sides = (t.moves ?? []).filter(m => m.i === i).map(m => m.side);
    if (!sides.length) return;
    if (sides.length === 1 || !t.chain?.length) return void play(i, sides[0]!);
    setSelected(i);
  };

  const n = t.size;
  const ends = t.chain?.length ? [t.chain[0]![0], t.chain[t.chain.length - 1]![1]] : null;
  // Around the table: the next player sits on your right, then across, then on your left (2 players: across).
  const others = Array.from({ length: n - 1 }, (_, k) => (t.seat + 1 + k) % n);
  const spotOf = (k: number) => (n === 2 ? 'top' : (['right', 'top', 'left'][k] ?? 'top'));
  const scoreOf = (i: number) => { const sc = t.scores?.[i] ?? 0; return t.mode === 'pwen' ? `${sc} pwen` : <><Tally value={sc} /> {sc}/{t.target}</>; };
  const rimSeat = (i: number, k: number) => {
    const name = t.names[i] ?? '…';
    const count = t.counts?.[i] ?? 0;
    return (
      <div key={i} className={`rim-seat ${spotOf(k)}${t.turn === i && !t.result ? ' turn' : ''}${pro.name(t.names[i]) ? ' pro' : ''}`}>
        <div className="rs-av">
          <Avatar name={name} tone={toneOf(name)} />
          {!t.result && t.passed?.includes(i) && <b className="pase">Pase!</b>}
          <EmojiBubble b={emo.bubbles[i]} />
        </div>
        <div className="rs-name">{name}{proTag(i)}</div>
        <div className="rs-score">{scoreOf(i)}</div>
        <div className="backs" aria-label={`${count} domino`}>{Array.from({ length: Math.min(count, 9) }, (_, j) => <i key={j} />)}</div>
      </div>
    );
  };
  const frac = left === null ? 0 : Math.min(1, left / 45);
  const title = t.result ? 'Pwochen pati a ap kòmanse…' : myTurn ? 'Se tou pa w' : `Tou ${t.names[t.turn ?? 0] ?? '…'}`;
  const meRow = (paper: boolean) => (
    <div className={'me-row' + (myTurn ? ' mine' : '')} aria-live="polite">
      <div className="turn-ring" style={{ ['--f' as string]: myTurn ? frac : 0 }}>
        <Avatar name={t.names[t.seat] ?? '?'} tone="gold" />
        <EmojiBubble b={emo.bubbles[t.seat]} />
      </div>
      <div className="turn-txt">
        <b>{title}</b>
        <span>{t.result ? '' : `${left ?? '–'} segonn rete`}{t.isDemo ? ' · tab demo' : ''}</span>
      </div>
      {paper && (
        <div className="score-paper">
          {t.mode === 'pwen' ? `Pwen (jiska ${t.target})` : `Pati ${t.round ?? 1}`}
          <small>Ou: {t.scores?.[t.seat] ?? 0}{t.mode === 'pati' ? `/${t.target}` : ''}</small>
        </div>
      )}
    </div>
  );
  const handEl = (
    <div className="hand3-wrap">
      {selected !== null && ends && (
        <div className="choose-end">
          <button className="btn end0 small" onClick={() => play(selected, 'L')}>← Sou {ends[0]}</button>
          <button className="btn end1 small" onClick={() => play(selected, 'R')}>Sou {ends[1]} →</button>
        </div>
      )}
      <div className="hand hand3">
        {(t.hand ?? []).map((d, i) => {
          const ok = (t.moves ?? []).some(m => m.i === i);
          return (
            <button key={`${d[0]}-${d[1]}-${i}`} className={'hand-tile' + (ok ? ' legal' : '') + (selected === i ? ' sel' : '')}
              disabled={!ok} aria-label={`Domino ${d[0]}-${d[1]}${ok ? '' : ', pa ka jwe'}`} onClick={() => onTile(i)}>
              <Domino tile={d} vertical />
            </button>
          );
        })}
      </div>
      {t.canDraw && <button className="btn v3" onClick={async () => { const e = await act('game_draw', { p_table: t.id }); if (e) { setError(e); void reload(); } }}>Pran yon domino ({t.stock})</button>}
      <p className="hint3">{t.result ? '' : myTurn ? (t.canDraw ? 'Ou pa ka jwe: pran nan pil la.' : 'Peze yon domino vèt pou jwe l') : 'Tann tou pa w.'}</p>
      {error && <ErrorBox message={error} />}
    </div>
  );
  const soundBtn = (
    <button className="round-btn" aria-pressed={muted} aria-label={muted ? 'Mete son' : 'Koupe son'} onClick={() => { setMuted(!muted); setMute(!muted); }}>
      <V3Icon n={muted ? 'mute' : 'sound'} s={20} w={1.8} />
    </button>
  );
  const felt = (
    <section className={'g3-table n' + n}>
      <div className="g3-felt">
        {t.result ? <RoundReveal t={t} /> : <Board chain={t.chain ?? []} first={t.first ?? 0} highlight={selected !== null} />}
      </div>
      {others.map((i, k) => rimSeat(i, k))}
    </section>
  );
  const host = t.names.find(Boolean) ?? '…';

  if (desktop) {
    const passedNames = (t.passed ?? []).map(i => t.names[i]).filter(Boolean).join(', ');
    const order = t.names.map((nm, i) => ({ nm, i, s: t.scores?.[i] ?? 0 })).sort((a, b) => b.s - a.s);
    const playable = (t.moves ?? []).reduce((acc, m) => acc.add(m.i), new Set<number>()).size;
    return (
      <div className="game3 desk">
        <div className="g3-main">
          <header className="g3-bar">
            <Link className="round-btn" to="/akey" title="Match la ap kontinye; w ap ka tounen" aria-label="Akèy"><V3Icon n="back" s={20} /></Link>
            {t.championshipId ? <ChampPill t={t} /> : <span className="info-pill3">Tab {host} · {n} jwè · {goal(t.mode, t.target)} · miz {fmt(t.stake)}{t.isDemo && <> <DemoBadge small /></>}</span>}
            <div className="grow" />
            {soundBtn}
          </header>
          {!online && <div className="offline">N ap rekonekte… Plas ou kenbe.</div>}
          {emo.error && <div className="emo-err" role="status">{emo.error}</div>}
          {felt}
          <div className="g3-bottom">
            {meRow(false)}
            {handEl}
            <div className="g3-spacer" />
          </div>
        </div>
        <aside className="g3-side">
          {!t.championshipId && <div className="pot3">
            <div className="cap">Pòt la</div>
            <div className="pot-v">{fmt(t.prize)} {t.isDemo ? 'token demo' : 'token'}</div>
            <div className="pot-sub">{!t.isDemo && <HtgValue tokens={t.prize} className="pot-htg" />}moun ki genyen {goal(t.mode, t.target)} pran l</div>
          </div>}
          <div className="sheet3">
            <div className="title">{t.mode === 'pwen' ? `Pwen (jiska ${t.target})` : `Pati (sou ${t.target})`}</div>
            {order.map(({ nm, i, s: sc }) => (
              <div key={i} className={'line' + (i === t.seat ? ' me' : '')}>
                <span>{nm}{i === t.seat ? ' (ou)' : ''}</span>
                <b>{t.mode === 'pwen' ? sc : <><Tally value={sc} /> {sc}</>}</b>
              </div>
            ))}
          </div>
          <div className="emo3">
            <div className="cap">Voye yon emoji</div>
            <div className="emo3-grid">{EMOJIS.map(e => <button key={e} onClick={() => emo.send(e)} aria-label={`Voye ${e}`}>{e}</button>)}</div>
          </div>
          <div className="info3">
            {ends ? <b>Bout yo: {ends[0]} ak {ends[1]}</b> : <b>Tab la vid</b>}
            <p>{myTurn && !t.result ? (playable ? `Ou gen ${playable} domino ki ka jwe. Peze youn nan domino vèt yo pou jwe l.` : 'Ou pa gen domino ki ka jwe.') : 'Tann tou pa w.'}</p>
            <p className="sub">Pil la: {t.stock ?? 0}{passedNames ? ` · Pase: ${passedNames}` : ''}</p>
          </div>
          <Link className="btn v3 ghost" to="/akey">Ale nan Akèy (match la kontinye)</Link>
        </aside>
      </div>
    );
  }

  return (
    <div className="shell"><main className="page game3 phone size-wide">
      <div className="g3-bar">
        <Link className="round-btn" to="/akey" title="Match la ap kontinye; w ap ka tounen" aria-label="Akèy"><V3Icon n="back" s={20} /></Link>
        {t.championshipId ? <ChampPill t={t} /> : <span className="info-pill3">{t.isDemo && <><DemoBadge small /> </>}{goal(t.mode, t.target)} · miz {fmt(t.stake)} · <b className="gold">pòt {fmt(t.prize)}</b></span>}
        <EmojiPicker onPick={emo.send} className="mobile" />
        {soundBtn}
      </div>
      {!online && <div className="offline">N ap rekonekte… Plas ou kenbe.</div>}
      {emo.error && <div className="emo-err" role="status">{emo.error}</div>}
      {felt}
      {meRow(true)}
      {handEl}
    </main></div>
  );
}

export function RoundReveal({ t }: { t: TableView }) {
  const r = t.result!;
  const who = r.winner === null ? null : t.names[r.winner];
  return (
    <div className="reveal">
      <div className="reveal-title">
        {r.winner === null ? 'Jwèt la bloke ak egalite. N ap bat ankò.'
          : `${r.reason === 'kabes' ? '2 KABÈS! ' : ''}${who} genyen pati a (${FINISH_LABEL[r.reason]?.replace('2 KABÈS!', '2 kabès')})${t.mode === 'pwen' ? ` +${r.gained} pwen` : ''}`}
      </div>
      {r.hands.map((h, i) => (
        <div key={i} className="reveal-row">
          <span className="who">{t.names[i]}: {handPoints(h)}</span>
          <span className="mini">{h.map((d, k) => <Domino key={k} tile={d} vertical={false} />)}</span>
        </div>
      ))}
    </div>
  );
}

// ----------------------------------------------------------------- match end
function MatchEnd({ t }: { t: TableView }) {
  const { refreshMyTable } = useGame();
  const nav = useNavigate();
  const [error, setError] = useState('');
  const won = t.winner === t.seat;
  const played = useRef(false);
  useEffect(() => { if (won && !played.current) { played.current = true; sounds.win(); } }, [won]);
  useEffect(() => { if (t.rematch.tableId) nav(`/tab/${t.rematch.tableId}`); }, [t.rematch.tableId, nav]);
  const voted = t.rematch.votes.includes(t.seat);
  const order = t.names.map((n, i) => ({ n, i, s: t.scores?.[i] ?? 0 })).sort((a, b) => b.s - a.s);
  const myScore = t.scores?.[t.seat] ?? 0;
  return (
    <Page size="narrow" className="match-end end3">
      {t.finish && <div className="marker-title">{FINISH_LABEL[t.finish]}</div>}
      <h1 className="end3-title">{won ? 'Ou genyen match la!' : `${t.names[t.winner ?? 0]} genyen match la`}</h1>
      <div className={'end3-tile' + (won ? ' won' : ' lost')}>
        <div className="wt-half">
          <div className="wt-lbl">{won ? 'Ou pran tout pòt la' : 'Ou pèdi miz ou'}</div>
          <div className="wt-big">{won ? `+${fmt(t.prize)}` : `−${fmt(t.stake)}`}</div>
          <div className="wt-sub">{unitOf(t)}{won && !t.isDemo && <HtgValue tokens={t.prize} className="end-htg" />}</div>
        </div>
        <div className="wt-half">
          <div className="wt-lbl">{t.mode === 'pwen' ? 'Pwen ou' : 'Pati ou genyen'}</div>
          <div className="wt-big">{myScore}</div>
          <div className="wt-sub">{t.mode === 'pwen' ? `jiska ${t.target}` : `sou ${t.target}`}</div>
        </div>
      </div>
      <div className="sheet3">
        <div className="title">{t.mode === 'pwen' ? `Pwen (jiska ${t.target})` : `Pati (sou ${t.target})`}</div>
        {order.map(({ n, i, s: sc }) => (
          <div key={i} className={'line' + (i === t.seat ? ' me' : '')}>
            <span>{i === t.winner ? '🏆 ' : ''}{n}{i === t.seat ? ' (ou)' : ''}</span>
            <b>{t.mode === 'pwen' ? sc : <><Tally value={sc} /> {sc}</>}</b>
          </div>
        ))}
      </div>
      {error && <ErrorBox message={error} />}
      <button className="btn v3 big3 mt-auto" disabled={voted} onClick={async () => { setError(await act('game_rematch', { p_table: t.id })); void refreshMyTable(); }}>
        {voted ? `Revanj: ${t.rematch.votes.length}/${t.size} dakò…` : `Revanj${t.rematch.votes.length ? ` (${t.rematch.votes.length}/${t.size})` : ''}`}
      </button>
      <button className="btn v3 ghost big3" onClick={() => nav('/akey')}>Tounen lakay</button>
    </Page>
  );
}
