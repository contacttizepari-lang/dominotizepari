// Championships (patch-17): list, registration, bracket, and links to watch the tables.
import { useEffect, useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import { Avatar, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { toneOf } from './Home';
import { rpc } from '../lib/api';
import { fmt, goal } from '../lib/format';
import { useSession } from '../lib/session';
import { useGame } from '../lib/game';
import { ChampionBadge, HtgValue } from '../lib/pro';
import { CHAMP_STATUS, roundName, useChamp, useChampList, useChampTick, type ChampDetail, type ChampMatch, type ChampRow } from '../lib/champ';

const dateTime = (iso: string) => new Date(iso).toLocaleString('fr-HT', { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });

function Prizes({ c }: { c: ChampRow }) {
  return (
    <div className="champ-prizes">
      <div className="cp first"><span>🏆 Ganyan</span><b>{fmt(c.prize_first)}</b><small>token<HtgValue tokens={c.prize_first} className="cp-htg" /></small></div>
      <div className="cp"><span>🥈 2èm</span><b>{fmt(c.prize_second)}</b><small>li jwenn antre l tounen</small></div>
      <div className="cp"><span>Pòt total</span><b>{fmt(c.size * c.entry)}</b><small>{c.rake_percent}% pou platfòm lan</small></div>
    </div>
  );
}

// ----------------------------------------------------------------- list
export function ChampionshipList() {
  const { list, error } = useChampList();
  const live = (list ?? []).filter(c => c.status === 'open' || c.status === 'running');
  const past = (list ?? []).filter(c => c.status === 'finished' || c.status === 'cancelled');
  return (
    <Page nav size="wide" className="champ-page">
      <TitleBar title="Chanpyona" />
      <p className="muted">Enskri, jwe 2 moun pa tab, ganyan an pase nan tou pwochen an jiska final la. Ganyan final la pran pòt la epi li jwenn badj <ChampionBadge /> pou 1 mwa.</p>
      {error ? <ErrorBox message={error} /> : !list ? <Spinner /> : !live.length && !past.length ? (
        <div className="state empty">Pa gen chanpyona pou kounye a. Tounen pita: admin nan ap anonse pwochen an.</div>
      ) : (
        <>
          {live.length > 0 && <div className="champ-grid">{live.map(c => <ChampCard key={c.id} c={c} />)}</div>}
          {past.length > 0 && (
            <section className="stack-12">
              <div className="sec-head"><h3>Chanpyona ki fini</h3></div>
              <div className="champ-grid small">{past.map(c => <ChampCard key={c.id} c={c} />)}</div>
            </section>
          )}
        </>
      )}
    </Page>
  );
}

function ChampCard({ c }: { c: ChampRow }) {
  return (
    <Link className={'champ-card ' + c.status} to={`/chanpyona/${c.id}`}>
      <div className="cc-top"><span className={'cc-st ' + c.status}>{CHAMP_STATUS[c.status]}</span>{c.entered && <span className="cc-me">Ou enskri</span>}</div>
      <h3>{c.name}</h3>
      <div className="cc-meta">{c.size} jwè · {goal(c.mode, c.target)} · antre {fmt(c.entry)} token</div>
      {c.status === 'open' && (
        <div className="cc-fill"><span className="seat-bars">{Array.from({ length: c.size }, (_, i) => <i key={i} className={i < c.players ? 'on' : ''} />)}</span><b>{c.players}/{c.size}</b></div>
      )}
      {c.status === 'running' && <div className="cc-meta">{roundName(c.current_round, c.rounds)} ap jwe</div>}
      {c.status === 'finished' && c.winner_name && <div className="cc-meta">🏆 {c.winner_name}</div>}
      {c.status !== 'cancelled' && <div className="cc-prize"><span>{c.status === 'finished' ? 'Ganyan an pran' : 'Ganyan an ap pran'}</span><b>{fmt(c.prize_first)} token</b></div>}
    </Link>
  );
}

// ----------------------------------------------------------------- one championship
export function ChampionshipPage() {
  const { id } = useParams();
  const { c, error, reload } = useChamp(id);
  if (c === undefined) return <Page size="medium">{error ? <ErrorBox message={error} retry={reload} /> : <Spinner />}</Page>;
  if (c === null) return <Page size="medium"><TitleBar title="Chanpyona" to="/chanpyona" label="Chanpyona" /><p className="muted">Chanpyona sa a pa egziste.</p></Page>;
  return <ChampView c={c} reload={reload} />;
}

function ChampView({ c, reload }: { c: ChampDetail; reload: () => Promise<void> }) {
  const { profile } = useSession();
  const { refreshMyTable } = useGame();
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState('');
  const myMatch = c.matches.find(m => (m.status === 'waiting' || m.status === 'playing') && (m.p1 === c.me || m.p2 === c.me));
  const meIn = c.entries.find(e => e.user_id === c.me);
  const nextDeadline = c.matches.filter(m => m.status === 'waiting' && m.deadline).map(m => Date.parse(m.deadline!)).sort()[0] ?? null;
  const regClose = c.status === 'open' && c.reg_closes_at ? Date.parse(c.reg_closes_at) : null;
  useChampTick(c.id, nextDeadline ?? regClose, reload);
  useEffect(() => { if (myMatch) void refreshMyTable(); }, [myMatch?.id, refreshMyTable]); // eslint-disable-line react-hooks/exhaustive-deps

  const act = async (fn: 'champ_join' | 'champ_leave') => {
    if (fn === 'champ_join' && !confirm(`Enskri nan "${c.name}"? ${fmt(c.entry)} token reyèl ap soti nan kont ou kounye a. Ou ka kite epi jwenn yo tounen toutotan chanpyona a pa kòmanse.`)) return;
    setBusy(true); setMsg('');
    try { await rpc(fn, { p_champ: c.id }); await reload(); }
    catch (e) { setMsg((e as Error).message); }
    finally { setBusy(false); }
  };
  const short = !!profile && profile.balance < c.entry;
  const rounds = Array.from({ length: c.rounds }, (_, i) => i + 1);

  return (
    <Page nav size="wide" className="champ-page">
      <TitleBar title={c.name} to="/chanpyona" label="Chanpyona" />
      <div className="champ-head">
        <h1 className="champ-title">{c.name}</h1>
        <span className={'cc-st ' + c.status}>{CHAMP_STATUS[c.status]}</span>
        <span className="info-pill3">{c.size} jwè · {goal(c.mode, c.target)} pa match · antre {fmt(c.entry)} token</span>
      </div>
      <Prizes c={c} />

      {myMatch && myMatch.table_id && (
        <Link className="banner champ-go" to={`/tab/${myMatch.table_id}`}>
          {myMatch.status === 'waiting' ? `Match ou pare (${roundName(myMatch.round, c.rounds)}). Antre sou tab la epi peze "Mwen la" →` : 'Match ou ap jwe. Tounen sou tab la →'}
        </Link>
      )}

      {c.status === 'open' && (
        <section className="card3 champ-reg">
          <div className="sec-head"><h3>Enskripsyon: {c.players}/{c.size}</h3></div>
          <span className="seat-bars big">{Array.from({ length: c.size }, (_, i) => <i key={i} className={i < c.players ? 'on' : ''} />)}</span>
          <p className="muted small">
            Lè tout {c.size} plas yo plen, admin nan lanse chanpyona a epi app la tire pè yo osaza.
            Lè match ou rive, ou gen {c.noshow_minutes} minit pou parèt sou tab la, sinon ou diskalifye.
            {c.reg_closes_at && <> Si l pa plen anvan {dateTime(c.reg_closes_at)}, tout moun jwenn token yo tounen.</>}
          </p>
          {msg && <ErrorBox message={msg} />}
          {meIn ? (
            <button className="btn v3 ghost big3" disabled={busy} onClick={() => act('champ_leave')}>Kite chanpyona a (ou jwenn {fmt(c.entry)} token tounen)</button>
          ) : (
            <>
              {short && <ErrorBox message="Ou pa gen ase token reyèl pou antre." />}
              <button className="btn v3 big3" disabled={busy || c.players >= c.size || short} onClick={() => act('champ_join')}>
                {c.players >= c.size ? 'Chanpyona a plen' : `Enskri (${fmt(c.entry)} token)`}
              </button>
              {short && <Link className="btn v3 ghost" to="/achte">Achte token</Link>}
            </>
          )}
        </section>
      )}

      {c.status === 'cancelled' && <div className="state empty">Chanpyona sa a anile{c.cancel_reason ? ` (${c.cancel_reason})` : ''}. Tout jwè yo jwenn {fmt(c.entry)} token yo tounen.</div>}
      {c.status === 'finished' && (
        <section className="card3 champ-podium">
          <div className="pod first"><span>🏆</span><b>{c.entries.find(e => e.place === 1)?.name ?? c.winner_name}</b><ChampionBadge /><small>+{fmt(c.prize_first)} token · badj Chanpyon 1 mwa</small></div>
          <div className="pod"><span>🥈</span><b>{c.entries.find(e => e.place === 2)?.name ?? '…'}</b><small>+{fmt(c.prize_second)} token</small></div>
        </section>
      )}

      {c.matches.length > 0 && (
        <section className="stack-12">
          <div className="sec-head"><h3>Tablo match yo</h3></div>
          <div className="bracket" style={{ ['--rounds' as string]: c.rounds }}>
            {rounds.map(r => {
              const ms = c.matches.filter(m => m.round === r);
              const slots = c.size / 2 ** r;
              return (
                <div key={r} className="b-round">
                  <div className="b-title">{roundName(r, c.rounds)}</div>
                  <div className="b-col">
                    {Array.from({ length: slots }, (_, k) => {
                      const m = ms.find(x => x.slot === k);
                      return m ? <MatchBox key={k} m={m} c={c} /> : <div key={k} className="b-match tbd"><span>Ap tann ganyan yo…</span></div>;
                    })}
                  </div>
                </div>
              );
            })}
          </div>
        </section>
      )}

      {c.status === 'open' && c.entries.length > 0 && (
        <section className="stack-12">
          <div className="sec-head"><h3>Jwè ki enskri</h3></div>
          <div className="champ-players">
            {c.entries.map(e => <span key={e.user_id} className="cp-chip"><Avatar name={e.name} tone={e.user_id === c.me ? 'gold' : toneOf(e.name)} />{e.name}{e.user_id === c.me ? ' (ou)' : ''}</span>)}
          </div>
        </section>
      )}
    </Page>
  );
}

function Countdown({ at }: { at: number }) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => { const i = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(i); }, []);
  const s = Math.max(0, Math.floor((at - now) / 1000));
  return <>{Math.floor(s / 60)}:{String(s % 60).padStart(2, '0')}</>;
}

function MatchBox({ m, c }: { m: ChampMatch; c: ChampDetail }) {
  const mine = m.p1 === c.me || m.p2 === c.me;
  const row = (id: string, name: string | null, ready: boolean, score: number | undefined) => (
    <div className={'b-p' + (m.winner_id === id ? ' win' : m.winner_id ? ' lose' : '') + (id === c.me ? ' me' : '')}>
      <span className="grow">{name ?? '…'}{id === c.me ? ' (ou)' : ''}</span>
      {m.status === 'waiting' && <i className={'b-ready' + (ready ? ' on' : '')} title={ready ? 'La' : 'Poko parèt'}>{ready ? 'la' : '…'}</i>}
      {(m.status === 'playing' || (m.status === 'done' && !m.forfeit)) && <b>{score ?? 0}</b>}
    </div>
  );
  return (
    <div className={'b-match ' + m.status + (mine ? ' mine' : '')}>
      {row(m.p1, m.p1_name, m.p1_ready, m.scores?.[0])}
      {row(m.p2, m.p2_name, m.p2_ready, m.scores?.[1])}
      <div className="b-foot">
        {m.status === 'waiting' && m.deadline && <span>Pou parèt: <Countdown at={Date.parse(m.deadline)} /></span>}
        {m.status === 'playing' && <span className="live">● An dirèk</span>}
        {m.status === 'done' && m.forfeit === 'noshow' && <span>Lòt la pa t parèt</span>}
        {m.status === 'done' && m.forfeit === 'both_noshow' && <span>Okenn pa t parèt: tiraj osaza</span>}
        {m.status === 'cancelled' && <span>Anile</span>}
        <span className="grow" />
        {m.table_id && (m.status === 'waiting' || m.status === 'playing') && (
          <Link className="b-watch" to={`/tab/${m.table_id}`}>{mine ? 'Ale sou tab ou' : 'Gade'}</Link>
        )}
      </div>
    </div>
  );
}
