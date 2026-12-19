// Championship match tables (patch-17): "Mwen la" check-in, spectators, and the end of a match.
import { useEffect, useRef, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { Board } from '../components/Board';
import { Avatar, ErrorBox, Page, Spinner, Tally } from '../components/ui';
import { V3Icon } from '../components/v3';
import { toneOf } from './Home';
import { RoundReveal, SeatsTable, useCountdown } from './Table';
import { rpc } from '../lib/api';
import { fmt, goal } from '../lib/format';
import { useGame } from '../lib/game';
import { ChampionBadge, usePros } from '../lib/pro';
import { sounds } from '../lib/sound';
import { roundName, useChamp, useChampTick } from '../lib/champ';
import type { TableView } from '../lib/types';

function useMatch(t: TableView) {
  const { c, reload } = useChamp(t.championshipId ?? undefined);
  const m = c?.matches.find(x => x.table_id === t.id) ?? null;
  return { c, m, reload };
}

/** Top bar label on a championship table. */
export function ChampPill({ t }: { t: TableView }) {
  const { c, m } = useMatch(t);
  return (
    <span className="info-pill3">🏆 {c ? c.name : 'Chanpyona'}{c && m ? ` · ${roundName(m.round, c.rounds)}` : ''} · {goal(t.mode, t.target)}</span>
  );
}

// ----------------------------------------------------------------- check-in
export function ChampCheckIn({ t, reload }: { t: TableView; reload: () => Promise<void> }) {
  const { c, m, reload: reloadChamp } = useMatch(t);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const deadline = m?.deadline ? Date.parse(m.deadline) : null;
  const left = useCountdown(m?.status === 'waiting' ? deadline : null);
  useChampTick(t.championshipId, m?.status === 'waiting' ? deadline : null, () => { void reloadChamp(); void reload(); });
  const pro = usePros([], t.names);
  if (!c || !m) return <Page size="narrow"><Spinner /></Page>;
  const meReady = t.seat === 0 ? m.p1_ready : m.p2_ready;
  const otherReady = t.seat === 0 ? m.p2_ready : m.p1_ready;
  const other = t.names[1 - t.seat] ?? '…';
  const here = async () => {
    setBusy(true); setError('');
    try {
      const r = await rpc<{ status: string }>('champ_ready', { p_table: t.id });
      if (r?.status === 'late') setError('Tan an fini: match sa a deja deside.');
      await Promise.all([reloadChamp(), reload()]);
    } catch (e) { setError((e as Error).message); }
    finally { setBusy(false); }
  };
  const mm = left === null ? '–' : `${Math.floor(left / 60)}:${String(left % 60).padStart(2, '0')}`;
  return (
    <Page size="narrow" className="wait3 champ-wait">
      <div className="g3-bar">
        <Link className="round-btn" to={`/chanpyona/${c.id}`} aria-label="Chanpyona a"><V3Icon n="back" s={20} /></Link>
        <span className="info-pill3">🏆 {c.name} · {roundName(m.round, c.rounds)} · {goal(t.mode, t.target)}</span>
      </div>
      <SeatsTable t={t} pro={pro} center={
        <div className="wf-center"><small>Tan pou parèt</small><b>{mm}</b><span>Match la kòmanse lè nou tou de la</span></div>
      } />
      <div className="card3 champ-checkin">
        <div className={'ci-row' + (meReady ? ' on' : '')}><Avatar name={t.names[t.seat] ?? '?'} tone="gold" /><span className="grow">Ou menm</span><b>{meReady ? 'La ✓' : 'Poko'}</b></div>
        <div className={'ci-row' + (otherReady ? ' on' : '')}><Avatar name={other} tone={toneOf(other)} /><span className="grow">{other}</span><b>{otherReady ? 'La ✓' : 'Ap tann…'}</b></div>
        <p className="muted small">Si yon jwè pa peze "Mwen la" anvan tan an fini, li diskalifye epi lòt la pase. Si okenn pa parèt, app la tire youn osaza.</p>
      </div>
      {error && <ErrorBox message={error} />}
      <button className="btn v3 big3" disabled={meReady || busy} onClick={here}>{meReady ? `Ou la. N ap tann ${other}…` : 'Mwen la, ann jwe!'}</button>
      <Link className="btn v3 ghost big3" to={`/chanpyona/${c.id}`}>Wè tablo chanpyona a</Link>
    </Page>
  );
}

// ----------------------------------------------------------------- spectator
export function Spectate({ t, online }: { t: TableView; online: boolean }) {
  const { c, m } = useMatch(t);
  const pro = usePros([], t.names);
  const left = useCountdown(t.status === 'playing' && !t.result ? t.deadline : null);
  const seatRow = (i: number) => {
    const name = t.names[i] ?? '…';
    const sc = t.scores?.[i] ?? 0;
    return (
      <div className={'spec-p' + (t.status === 'playing' && t.turn === i && !t.result ? ' turn' : '') + (t.winner === i ? ' win' : '')}>
        <Avatar name={name} tone={toneOf(name)} />
        <span className="grow"><b>{name}</b>{pro.champName(name) && <> <ChampionBadge /></>}{pro.name(name) ? ' ★' : ''}<small>{t.counts?.[i] ?? 0} domino nan men l{!t.result && t.passed?.includes(i) ? ' · Pase!' : ''}</small></span>
        <b className="spec-sc">{t.mode === 'pwen' ? `${sc} pwen` : <><Tally value={sc} /> {sc}/{t.target}</>}</b>
      </div>
    );
  };
  const back = c ? `/chanpyona/${c.id}` : '/chanpyona';
  return (
    <div className="shell"><main className="page game3 phone size-wide spec">
      <div className="g3-bar">
        <Link className="round-btn" to={back} aria-label="Chanpyona a"><V3Icon n="back" s={20} /></Link>
        <span className="info-pill3">👁 Spektatè · 🏆 {c?.name ?? 'Chanpyona'}{c && m ? ` · ${roundName(m.round, c.rounds)}` : ''}</span>
      </div>
      {!online && <div className="offline">N ap rekonekte…</div>}
      {seatRow(1)}
      {t.status === 'waiting' ? (
        <div className="state empty">Match la poko kòmanse: n ap tann 2 jwè yo peze "Mwen la".</div>
      ) : t.finished ? (
        <div className="state empty">🏆 {t.names[t.winner ?? 0]} genyen match la{m?.forfeit === 'noshow' ? ' (lòt la pa t parèt)' : m?.forfeit === 'both_noshow' ? ' (tiraj osaza)' : ''}.</div>
      ) : (
        <section className="g3-table n2 spec-table">
          <div className="g3-felt">{t.result ? <RoundReveal t={t} /> : <Board chain={t.chain ?? []} first={t.first ?? 0} highlight={false} />}</div>
        </section>
      )}
      {seatRow(0)}
      {t.status === 'playing' && (
        <p className="hint3">{t.result ? 'Pwochen pati a ap kòmanse…' : `Tou ${t.names[t.turn ?? 0] ?? '…'} · ${left ?? '–'} s · pil la: ${t.stock ?? 0}`}</p>
      )}
      <Link className="btn v3 ghost big3" to={back}>Wè tablo chanpyona a</Link>
    </main></div>
  );
}

// ----------------------------------------------------------------- end of a championship match
export function ChampMatchEnd({ t }: { t: TableView }) {
  const { c, m } = useMatch(t);
  const { refreshMyTable } = useGame();
  const nav = useNavigate();
  const won = t.winner === t.seat;
  const played = useRef(false);
  useEffect(() => { if (won && !played.current) { played.current = true; sounds.win(); } }, [won]);
  useEffect(() => { void refreshMyTable(); }, [refreshMyTable, c?.matches.length]);
  if (!c || !m) return <Page size="narrow"><Spinner /></Page>;
  const final = m.round >= c.rounds;
  const other = t.names[1 - t.seat] ?? '…';
  const title = won ? (final ? 'Ou se chanpyon an! 🏆' : `Ou pase nan ${roundName(m.round + 1, c.rounds)}!`) : final ? 'Ou fini 2èm' : 'Ou elimine';
  const sub = m.forfeit === 'noshow' ? (won ? `${other} pa t parèt nan tan an.` : 'Ou pa t parèt nan tan an.')
    : m.forfeit === 'both_noshow' ? 'Okenn nan nou pa t parèt: app la tire youn osaza.' : `${goal(t.mode, t.target)} · ${t.scores?.[t.seat] ?? 0} kont ${t.scores?.[1 - t.seat] ?? 0}`;
  return (
    <Page size="narrow" className="match-end end3">
      <div className="marker-title">🏆 {c.name} · {roundName(m.round, c.rounds)}</div>
      <h1 className="end3-title">{title}</h1>
      <p className="muted center">{sub}</p>
      {final && (
        <div className={'end3-tile' + (won ? ' won' : ' lost')}>
          <div className="wt-half"><div className="wt-lbl">{won ? 'Ou pran pòt la' : 'Ou jwenn antre w tounen'}</div>
            <div className="wt-big">+{fmt(won ? c.prize_first : c.prize_second)}</div><div className="wt-sub">token</div></div>
        </div>
      )}
      {won && final && <p className="muted center">Ou jwenn badj <ChampionBadge /> la pou 1 mwa. Tout moun ap wè l bò non w.</p>}
      {won && !final && <p className="muted center">Pwochen match ou ap louvri lè lòt match la fini. W ap wè l nan tablo a, epi app la ap mennen w sou tab la.</p>}
      <button className="btn v3 big3 mt-auto" onClick={() => nav(`/chanpyona/${c.id}`)}>Wè tablo chanpyona a</button>
      <button className="btn v3 ghost big3" onClick={() => nav('/akey')}>Tounen lakay</button>
    </Page>
  );
}
