import { useEffect, useRef, useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { handPoints, type Side } from '@tize/engine';
import { Board } from '../components/Board';
import { Domino } from '../components/Domino';
import { ErrorBox, Page, Spinner, Tally, TitleBar } from '../components/ui';
import { useGame, useTable } from '../lib/game';
import { useSession } from '../lib/session';
import { rpc } from '../lib/api';
import { FINISH_LABEL, fmt, goal } from '../lib/format';
import { isMuted, setMuted, sounds } from '../lib/sound';
import type { TableView } from '../lib/types';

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
  if (view.seat < 0) return <Invite t={view} reload={reload} />;
  if (view.finished) return <MatchEnd t={view} />;
  if (view.started) return <Game t={view} online={online} reload={reload} />;
  return <Waiting t={view} reload={reload} />;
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
  return (
    <Page size="narrow">
      <TitleBar title="Envitasyon" to="/jwe" label="Tab yo" />
      <div className="card">
        <div className="b">{players.join(', ')}</div>
        <div className="sub">{players.length}/{t.size} jwè · {goal(t.mode, t.target)} · miz {fmt(t.stake)} token</div>
      </div>
      {profile && profile.balance < t.stake && <ErrorBox message="Ou pa gen ase token pou tab sa a." />}
      {error && <ErrorBox message={error} />}
      <button className="btn primary big" onClick={async () => {
        const e = await act('table_join', { p_table: t.id }); setError(e);
        if (!e) { await refreshMyTable(); await reload(); }
      }}>Antre ({fmt(t.stake)} token)</button>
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
    const text = `Vin jwe domino avè m sou Tize Pari (${goal(t.mode, t.target)}, miz ${t.stake} token)`;
    try {
      if (navigator.share) await navigator.share({ title: 'Tize Pari', text, url: link });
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
  return (
    <Page size="narrow">
      <div className="row-between small"><span>{goal(t.mode, t.target)} · miz {fmt(t.stake)} token</span><span>pòt {fmt(t.pot)}</span></div>
      <h1 className="h1">Ap tann jwè ({seated}/{t.size})</h1>
      <div className="seats">
        {t.names.map((n, i) => <div key={i} className={'seat-chip' + (n ? '' : ' empty')}>{n ? n + (i === t.seat ? ' (ou)' : '') : 'Ap tann…'}</div>)}
      </div>
      <p className="muted">Match la ap kòmanse lè tout plas yo plen. Voye lyen an bay zanmi w:</p>
      <div className="invite"><code>{link}</code></div>
      <button className="btn primary big" onClick={share}>Pataje lyen an</button>
      {msg && <div className="center small">{msg}</div>}
      <button className="btn outline" onClick={leave}>Kite tab la (ou jwenn miz ou tounen)</button>
    </Page>
  );
}

// ----------------------------------------------------------------- game
function useCountdown(deadline: number | null) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => { if (!deadline) return; const i = setInterval(() => setNow(Date.now()), 500); return () => clearInterval(i); }, [deadline]);
  return deadline ? Math.max(0, Math.ceil((deadline - now) / 1000)) : null;
}

function Game({ t, online, reload }: { t: TableView; online: boolean; reload: () => Promise<void> }) {
  const [selected, setSelected] = useState<number | null>(null);
  const [error, setError] = useState('');
  const [muted, setMute] = useState(isMuted());
  const left = useCountdown(t.deadline);
  const myTurn = t.turn === t.seat && !t.result;
  const prev = useRef({ chain: 0, passed: 0, myTurn: false, round: 0 });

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
  // Corners: you bottom-left, then turn order bottom-right, top-right, top-left. 2 players: bottom-left & top-right.
  const spots = n === 2 ? ['bl', 'tr'] : ['bl', 'br', 'tr', 'tl'];
  const corner = (k: number) => {
    const i = (t.seat + k) % n;
    const score = t.scores?.[i] ?? 0;
    const active = t.turn === i && !t.result;
    const passed = !t.result && t.passed?.includes(i);
    return (
      <div key={k} className={`corner ${spots[k]}${active ? ' turn' : ''}`}>
        <div className="who">{t.names[i]}{i === t.seat ? ' (ou)' : ''}</div>
        <div className="mark">{t.mode === 'pwen' ? `${score} pwen` : <><Tally value={score} /> {score}/{t.target}</>}</div>
        <small>{t.counts?.[i] ?? 0} domino</small>
        {passed && <b className="pase">Pase!</b>}
      </div>
    );
  };
  const at = (spot: string) => { const k = spots.indexOf(spot); return k >= 0 ? corner(k) : null; };
  const top = [at('tl'), at('tr')];
  const bottom = [at('bl'), at('br')];
  const ends = t.chain?.length ? [t.chain[0]![0], t.chain[t.chain.length - 1]![1]] : null;

  return (
    <div className="shell"><main className="page game size-wide">
      <div className="row-between small">
        <Link className="back" to="/akey" title="Match la ap kontinye; w ap ka tounen">← Akèy</Link>
        <span className="info-pill">{goal(t.mode, t.target)} · miz {fmt(t.stake)} · <b className="green">pòt {fmt(t.prize)}</b></span>
        <button className="link-btn" aria-pressed={muted} aria-label={muted ? 'Mete son' : 'Koupe son'} onClick={() => { setMuted(!muted); setMute(!muted); }}>{muted ? '🔇' : '🔊'}</button>
      </div>
      {!online && <div className="offline">N ap rekonekte… Plas ou kenbe.</div>}
      <section className="felt">
        <div className="corners">{top}</div>
        {t.result ? <RoundReveal t={t} /> : <Board chain={t.chain ?? []} first={t.first ?? 0} highlight={selected !== null} />}
        <div className="corners">{bottom}</div>
      </section>
      <div className={'status' + (myTurn ? ' mine' : '')} aria-live="polite"><span>
        {t.result ? 'Pwochen pati a ap kòmanse…' : myTurn ? `Se tou pa w · ${left ?? ''}s` : `Tou ${t.names[t.turn ?? 0]} · ${left ?? ''}s`}
      </span></div>
      {selected !== null && ends && (
        <div className="choose-end">
          <button className="btn end0" onClick={() => play(selected, 'L')}>Sou pwent {ends[0]}</button>
          <button className="btn end1" onClick={() => play(selected, 'R')}>Sou pwent {ends[1]}</button>
        </div>
      )}
      <div className="hand-tray"><div className="hand">
        {(t.hand ?? []).map((d, i) => {
          const ok = (t.moves ?? []).some(m => m.i === i);
          return (
            <button key={`${d[0]}-${d[1]}-${i}`} className={'hand-tile' + (ok ? ' legal' : '') + (selected === i ? ' sel' : '')}
              disabled={!ok} aria-label={`Domino ${d[0]}-${d[1]}${ok ? '' : ', pa ka jwe'}`} onClick={() => onTile(i)}>
              <Domino tile={d} vertical />
            </button>
          );
        })}
      </div></div>
      {t.canDraw && <button className="btn primary" onClick={async () => { const e = await act('game_draw', { p_table: t.id }); if (e) { setError(e); void reload(); } }}>Pran yon domino ({t.stock})</button>}
      {error && <ErrorBox message={error} />}
    </main></div>
  );
}

function RoundReveal({ t }: { t: TableView }) {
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
  return (
    <Page size="narrow" className="match-end">
      {t.finish && <div className="marker-title">{FINISH_LABEL[t.finish]}</div>}
      <h1 className="h1">{won ? 'Ou genyen match la' : `${t.names[t.winner ?? 0]} genyen match la`}</h1>
      <div className={'token-badge' + (won ? ' won' : '')}>
        <div className="big-number">{won ? `+${fmt(t.prize)}` : `−${fmt(t.stake)}`}</div>
        <div className="small b">{won ? 'token (tout pòt la)' : 'token'}</div>
      </div>
      <div className="scoreboard">
        <div className="title">{t.mode === 'pwen' ? `PWEN (jiska ${t.target})` : `PATI (sou ${t.target})`}</div>
        <table>
          <thead><tr><th scope="col">Jwè</th><th scope="col">{t.mode === 'pwen' ? 'Pwen' : 'Pati'}</th></tr></thead>
          <tbody>
            {order.map(({ n, i, s }) => (
              <tr key={i} className={i === t.winner ? 'lead' : ''}>
                <th scope="row">{n}{i === t.seat ? ' (ou)' : ''}</th>
                <td>{t.mode === 'pwen' ? s : <><Tally value={s} /> {s}</>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {error && <ErrorBox message={error} />}
      <button className="btn primary big mt-auto" disabled={voted} onClick={async () => { setError(await act('game_rematch', { p_table: t.id })); void refreshMyTable(); }}>
        {voted ? `Revanj: ${t.rematch.votes.length}/${t.size} dakò…` : `Revanj${t.rematch.votes.length ? ` (${t.rematch.votes.length}/${t.size})` : ''}`}
      </button>
      <button className="btn outline big" onClick={() => nav('/akey')}>Tounen lakay</button>
    </Page>
  );
}
