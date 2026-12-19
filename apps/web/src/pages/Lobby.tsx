import { useEffect, useState } from 'react';
import { usePros } from '../lib/pro';
import { useFriends } from '../lib/friends';
import { TableCard, V3Icon } from '../components/v3';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { PATI_TARGETS, PWEN_TARGETS, TARGET_LIMITS, validTarget } from '@tize/engine';
import { Empty, ErrorBox, Icon, Page, Spinner } from '../components/ui';
import { useIsDesktop } from '../components/frame';
import { useGame } from '../lib/game';
import { supabase } from '../lib/supabase';
import { rpc } from '../lib/api';
import { useSession } from '../lib/session';
import { fmt, goal } from '../lib/format';
import { DemoRefill } from '../components/wallet';
import type { LobbyTable } from '../lib/types';
import { left, usePlayLimits } from '../lib/limits';

export default function Lobby() {
  const { myTableId, refreshMyTable } = useGame();
  const { profile } = useSession();
  const nav = useNavigate();
  const [list, setList] = useState<LobbyTable[] | null>(null);
  const [size, setSize] = useState<2 | 4>(2);
  const [mode, setMode] = useState<'pati' | 'pwen'>('pati');
  const [target, setTarget] = useState(3);
  const [custom, setCustom] = useState(false);
  const [stake, setStake] = useState(50);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const desktop = useIsDesktop();
  const [filter, setFilter] = useState<'all' | '2' | '4' | 'cheap' | 'real' | 'demo'>('all');
  const pro = usePros([], (list ?? []).flatMap(t => t.names));
  const { friends } = useFriends();
  const friendNames = new Set((friends ?? []).filter(f => f.status === 'friend').map(f => f.name.toLowerCase()));
  const [params] = useSearchParams();
  // Phone: the create form opens from "Kreye pwòp tab ou" (or /jwe?kreye=1).
  const [creating, setCreating] = useState(params.get('kreye') === '1');
  // Which wallet pays the stake: real tokens or demo (practice) tokens. /jwe?demo=1 opens on demo.
  const [demo, setDemo] = useState(params.get('demo') === '1' || params.get('bot') === '1');
  // Demo only: play against people, or against bots (/jwe?bot=1 opens on bots).
  const [bot, setBot] = useState(params.get('bot') === '1');
  const vsBot = demo && bot;
  // Demo matches left today (no limit for Pro players). The database checks it again.
  const limits = usePlayLimits();
  const leftDemo = limits ? left(limits.demo_used, limits.demo_limit) : null;
  const leftBot = limits ? left(limits.bot_used, limits.bot_limit) : null;
  const capped = demo && (vsBot ? leftBot === 0 : leftDemo === 0);
  // /jwe?envite=<id>&non=<name>: from the Friends page, invite that friend once the table exists.
  const inviteId = params.get('envite');
  const inviteName = params.get('non') ?? '';

  const [loadError, setLoadError] = useState('');
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const load = async () => {
      const { data, error } = await supabase.from('game_tables').select('id, size, mode, target, stake, names, is_demo')
        .eq('status', 'waiting').is('championship_id', null).order('created_at', { ascending: false }).limit(50);
      if (error) return setLoadError('Nou pa t ka chaje tab yo.');
      setLoadError(''); setList(data as LobbyTable[]);
    };
    void load();
    // Live list: refresh (at most twice a second) when any table changes.
    const ch = supabase.channel('lobby')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'game_tables' }, () => { clearTimeout(timer); timer = setTimeout(load, 500); })
      .subscribe();
    const poll = setInterval(load, 20_000);
    return () => { clearTimeout(timer); clearInterval(poll); void supabase.removeChannel(ch); };
  }, []);

  useEffect(() => { setTarget(mode === 'pati' ? 3 : 30); setCustom(false); }, [mode]);
  const [lo, hi] = TARGET_LIMITS[mode];
  const targetOk = validTarget(mode, target);
  const targetHint = `${lo} a ${hi} ${mode === 'pati' ? 'pati' : 'pwen'}`;
  const customInput = (cls: string) => (
    <input className={cls} type="number" inputMode="numeric" min={lo} max={hi} step={1} aria-label={`Lòt objektif (${targetHint})`}
      placeholder={`${lo}–${hi}`} value={target || ''} onChange={e => setTarget(Math.floor(Number(e.target.value) || 0))} />
  );

  const wallet = profile ? (demo ? profile.demo_balance : profile.balance) : 0;
  const unit = demo ? 'token demo' : 'token';
  const insufficient = profile ? stake > wallet : false;
  const short = insufficient && (
    <>
      <ErrorBox message={`Ou pa gen ase ${unit}. Ou genyen ${fmt(wallet)}.`} />
      {demo ? <DemoRefill className="btn navy-outline" /> : <Link className="btn navy-outline" to="/achte">+ Achte token</Link>}
    </>
  );
  const walletPick = (cls: string) => (
    <>
      <div className={cls + ' wallet-seg'} role="group" aria-label="Ak ki token">
        <button className="choice" aria-pressed={!demo} onClick={() => setDemo(false)}>Token reyèl · {profile ? fmt(profile.balance) : '…'}</button>
        <button className="choice demo" aria-pressed={demo} onClick={() => setDemo(true)}>Token demo · {profile ? fmt(profile.demo_balance) : '…'}</button>
      </div>
      {demo && <p className="wallet-note">Tab demo: ou jwe ak token demo pou pratike. Pa gen komisyon, epi match yo pa konte nan estatistik ak Top 10.</p>}
    </>
  );
  const quota = demo && limits ? (
    limits.pro ? <p className="ok-box">Jwè pwofesyonèl: pati demo ak pati kont bot san limit.</p>
    : (leftDemo !== null || leftBot !== null) ? (
      <div className={'wallet-note' + (capped ? ' red' : '')}>
        Jodi a: {leftDemo === null ? 'pati demo san limit' : `${limits.demo_used}/${limits.demo_limit} pati demo`} · {leftBot === null ? 'bot san limit' : `${limits.bot_used}/${limits.bot_limit} pati kont bot`}.
        {capped && <> Ou rive nan limit la. <Link to="/badj">Pran badj Jwè pwofesyonèl la</Link> pou jwe san limit, oswa tounen demen.</>}
      </div>
    ) : null
  ) : null;
  const opponentPick = (cls: string) => (
    <div className={cls} role="group" aria-label="Jwe kont kiyès">
      <button className="choice" aria-pressed={!bot} onClick={() => setBot(false)}>Ak moun</button>
      <button className="choice" aria-pressed={bot} onClick={() => setBot(true)}>Ak bot 🤖</button>
    </div>
  );
  // Joining needs enough tokens of the table's kind; the database checks it again.
  const canAfford = (t: LobbyTable) => !profile || (t.is_demo ? profile.demo_balance : profile.balance) >= t.stake;
  const create = async () => {
    setError(''); setBusy(true);
    try {
      const id = vsBot
        ? await rpc<string>('table_create_bot', { p_size: size, p_mode: mode, p_target: target, p_stake: stake })
        : await rpc<string>('table_create', { p_size: size, p_mode: mode, p_target: target, p_stake: stake, p_demo: demo });
      if (inviteId && !vsBot) await rpc('table_invite', { p_table: id, p_friend: inviteId }).catch(() => undefined);
      await refreshMyTable();
      nav(`/tab/${id}`);
    } catch (e) { setError((e as Error).message); } finally { setBusy(false); }
  };
  const join = async (id: string) => {
    setError('');
    try { await rpc('table_join', { p_table: id }); await refreshMyTable(); nav(`/tab/${id}`); }
    catch (e) { setError((e as Error).message); }
  };

  if (desktop) {
    const STAKES = [10, 25, 50, 100, 200, 500];
    const shown = (list ?? []).filter(t => filter === 'all' || (filter === 'cheap' ? t.stake <= 50 : filter === 'real' ? !t.is_demo : filter === 'demo' ? !!t.is_demo : String(t.size) === filter));
    return (
      <div className="lobby-desk">
        <section className="panel create-panel">
          <div>
            <h2 className="h2 big">Kreye yon tab</h2>
            <p className="sub">Chwazi fason w vle jwe, epi envite zanmi w.</p>
          </div>
          {myTableId && <Link className="banner" to={`/tab/${myTableId}`}>Ou deja chita sou yon tab. Tounen ladan l →</Link>}
          {inviteId && !myTableId && <p className="ok-box">Kreye tab la, n ap envite <b>{inviteName}</b> otomatikman.</p>}
          <div className="cap">Ak ki token</div>
          {walletPick('seg square')}
          {demo && !inviteId && <><div className="cap">Jwe kont kiyès</div>{opponentPick('seg square')}</>}
          {quota}
          <div className="cap">Kantite jwè</div>
          <div className="seg square" role="group" aria-label="Kantite jwè">
            {([2, 4] as const).map(n => <button key={n} className="choice" aria-pressed={size === n} onClick={() => setSize(n)}>{n} jwè</button>)}
          </div>
          <div className="cap">Fason pou genyen</div>
          <div className="seg square" role="group" aria-label="Fason pou genyen">
            <button className="choice" aria-pressed={mode === 'pati'} onClick={() => setMode('pati')}>Pa pati</button>
            <button className="choice" aria-pressed={mode === 'pwen'} onClick={() => setMode('pwen')}>Pa pwen</button>
          </div>
          <div className="cap">Objektif</div>
          <div className="opts" role="group" aria-label="Objektif">
            {(mode === 'pati' ? PATI_TARGETS : PWEN_TARGETS).map(v => <button key={v} className="opt" aria-pressed={!custom && target === v} onClick={() => { setCustom(false); setTarget(v); }}>{goal(mode, v)}</button>)}
            <button className="opt" aria-pressed={custom} onClick={() => setCustom(true)}>Lòt…</button>
            {custom && customInput('opt-input')}
          </div>
          {custom && <p className={'sub' + (targetOk ? '' : ' red')}>Chwazi ant {targetHint}.</p>}
          <div className="cap">Miz chak jwè</div>
          <div className="opts" role="group" aria-label="Miz">
            {STAKES.map(v => <button key={v} className="opt" aria-pressed={stake === v} onClick={() => setStake(v)}>{v}</button>)}
            <input className="opt-input" type="number" inputMode="numeric" min={1} aria-label="Lòt miz" placeholder="Lòt" value={STAKES.includes(stake) ? '' : stake || ''} onChange={e => setStake(Math.max(0, Math.floor(Number(e.target.value) || 0)))} />
          </div>
          <div className="recap">
            <div><span>Miz ou</span><b>{fmt(stake)} {unit}</b></div>
            <div><span>Balans apre</span><b>{profile ? fmt(Math.max(0, wallet - stake)) : '…'} {unit}</b></div>
            <div className="total"><span>Pòt total</span><b className={demo ? 'demo-text' : 'green'}>{fmt(stake * size)} {unit}</b></div>
          </div>
          {short}
          {error && <ErrorBox message={error} />}
          <button className="btn primary big" disabled={busy || stake < 1 || !targetOk || insufficient || !!myTableId || capped} onClick={create}>
            {busy ? 'Tann…' : <>{vsBot ? 'Jwe kont bot yo' : demo ? 'Kreye tab demo a' : 'Kreye tab la'} <Icon name="arrow" size={20} /></>}
          </button>
          <p className="sub center">{vsBot ? 'Match la kòmanse touswit. Bot yo jwe ak token demo tou.' : 'Si pèsonn pa antre, ou ka kite tab la epi jwenn miz ou tounen.'}</p>
        </section>
        <section className="open-tables">
          <div className="panel-head">
            <h2 className="h2 big">Tab ki louvri</h2>
            <span className="live-chip"><i />{list ? `${list.length} tab` : '…'}</span>
            <div className="grow" />
            {([['all', 'Tout'], ['real', 'Reyèl'], ['demo', 'Demo'], ['2', '2 jwè'], ['4', '4 jwè'], ['cheap', 'Miz ≤ 50']] as const).map(([k, l]) => (
              <button key={k} className="filter" aria-pressed={filter === k} onClick={() => setFilter(k)}>{l}</button>
            ))}
          </div>
          {loadError ? <ErrorBox message={loadError} /> : !list ? <Spinner /> : !shown.length ? (
            <Empty>Pa gen tab k ap tann pou kounye a. Kreye youn!</Empty>
          ) : (
            <div className="table-grid3">
              {shown.map(t => (
                <TableCard key={t.id} t={t} pro={pro.name} friendNames={friendNames} onJoin={() => join(t.id)}
                  disabled={!!myTableId || !canAfford(t)} blockedLabel={canAfford(t) ? undefined : 'Pa ase'} />
              ))}
            </div>
          )}
        </section>
      </div>
    );
  }

  // Phone (v3): the list comes first; "Kreye pwòp tab ou" opens the form.
  const mine = (list ?? []).filter(t => !!t.is_demo === demo);
  const shownM = mine.filter(t => filter === 'all' || filter === 'real' || filter === 'demo' || (filter === 'cheap' ? t.stake <= 50 : String(t.size) === filter));
  const showForm = creating || !!inviteId;
  return (
    <Page size="wide" nav className="v3-lobby">
      <div className="lobby-head3">
        <h1>Tab yo</h1>
        <span className="bal-pill"><b>{profile ? fmt(demo ? profile.demo_balance : profile.balance) : '…'}</b> {unit}</span>
      </div>
      {myTableId && <Link className="banner" to={`/tab/${myTableId}`}>Ou deja chita sou yon tab. Tounen ladan l →</Link>}
      <div className="seg3" role="group" aria-label="Ak ki token">
        <button aria-pressed={!demo} onClick={() => setDemo(false)}>Token reyèl</button>
        <button className="demo" aria-pressed={demo} onClick={() => setDemo(true)}>Demo</button>
      </div>
      {demo && <p className="wallet-note">Tab demo: ou jwe ak token demo pou pratike. Pa gen komisyon, epi match yo pa konte nan estatistik ak Top 10.</p>}
      {quota}
      {showForm ? (
        <section className="card3 stack-12 lobby-create">
          <div className="row-between"><h2 className="h2">Kreye pwòp tab ou</h2>{!inviteId && <button className="link-btn" onClick={() => setCreating(false)}>Fèmen</button>}</div>
          {inviteId && !myTableId && <p className="ok-box">Kreye tab la, n ap envite <b>{inviteName}</b> otomatikman.</p>}
          {demo && !inviteId && opponentPick('seg')}
          <div className="seg" role="group" aria-label="Kantite jwè">
            {([2, 4] as const).map(n => <button key={n} className="choice" aria-pressed={size === n} onClick={() => setSize(n)}>{n} jwè</button>)}
          </div>
          <div className="seg" role="group" aria-label="Fason pou genyen">
            <button className="choice" aria-pressed={mode === 'pati'} onClick={() => setMode('pati')}>Pa pati</button>
            <button className="choice" aria-pressed={mode === 'pwen'} onClick={() => setMode('pwen')}>Pa pwen</button>
          </div>
          <label className="field inline">Objektif
            <select value={custom ? 'custom' : target} onChange={e => { if (e.target.value === 'custom') setCustom(true); else { setCustom(false); setTarget(Number(e.target.value)); } }}>
              {(mode === 'pati' ? PATI_TARGETS : PWEN_TARGETS).map(v => <option key={v} value={v}>{goal(mode, v)}</option>)}
              <option value="custom">Lòt kantite…</option>
            </select>
          </label>
          {custom && <label className="field inline">Kantite {mode === 'pati' ? 'pati' : 'pwen'}{customInput('')}</label>}
          {custom && <p className={'sub' + (targetOk ? '' : ' red')}>Chwazi ant {targetHint}.</p>}
          <label className="field inline">Miz ({unit})
            <input type="number" inputMode="numeric" min={1} value={stake} onChange={e => setStake(Math.max(0, Math.floor(Number(e.target.value) || 0)))} />
          </label>
          {short}
          {error && <ErrorBox message={error} />}
          <button className="btn v3 big3" disabled={busy || stake < 1 || !targetOk || insufficient || !!myTableId || capped} onClick={create}>
            {busy ? 'Tann…' : vsBot ? 'Jwe kont bot yo' : demo ? 'Kreye tab demo a' : 'Kreye tab la'}
          </button>
        </section>
      ) : (
        <>
          <button className="btn v3 big3" disabled={!!myTableId} onClick={() => { setBot(false); setCreating(true); }}><V3Icon n="plus" s={20} w={2.4} />Kreye pwòp tab ou</button>
          {demo && <button className="btn navy-outline" disabled={!!myTableId} onClick={() => { setBot(true); setCreating(true); }}>🤖 Jwe kont bot</button>}
        </>
      )}
      <div className="chips3" role="group" aria-label="Filtre">
        {([['all', 'Tout'], ['2', '2 jwè'], ['4', '4 jwè'], ['cheap', 'Miz ≤ 50']] as const).map(([k, l]) => (
          <button key={k} aria-pressed={filter === k} onClick={() => setFilter(k)}>{l}</button>
        ))}
      </div>
      {!showForm && error && <ErrorBox message={error} />}
      <section className="stack-10">
        {loadError ? <ErrorBox message={loadError} /> : !list ? <Spinner /> : !shownM.length ? (
          <Empty>Pa gen tab {demo ? 'demo ' : ''}k ap tann pou kounye a. Kreye youn!</Empty>
        ) : shownM.map(t => (
          <TableCard key={t.id} t={t} pro={pro.name} friendNames={friendNames} onJoin={() => join(t.id)}
            disabled={!!myTableId || !canAfford(t)} blockedLabel={canAfford(t) ? undefined : 'Pa ase'} />
        ))}
      </section>
    </Page>
  );
}
