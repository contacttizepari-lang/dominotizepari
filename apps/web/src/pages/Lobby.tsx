import { useEffect, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { PATI_TARGETS, PWEN_TARGETS } from '@tize/engine';
import { Avatar, Empty, ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { useGame } from '../lib/game';
import { supabase } from '../lib/supabase';
import { rpc } from '../lib/api';
import { useSession } from '../lib/session';
import { fmt, goal } from '../lib/format';
import type { LobbyTable } from '../lib/types';

export default function Lobby() {
  const { myTableId, refreshMyTable } = useGame();
  const { profile } = useSession();
  const nav = useNavigate();
  const [list, setList] = useState<LobbyTable[] | null>(null);
  const [size, setSize] = useState<2 | 4>(2);
  const [mode, setMode] = useState<'pati' | 'pwen'>('pati');
  const [target, setTarget] = useState(3);
  const [stake, setStake] = useState(50);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const [loadError, setLoadError] = useState('');
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const load = async () => {
      const { data, error } = await supabase.from('game_tables').select('id, size, mode, target, stake, names')
        .eq('status', 'waiting').order('created_at', { ascending: false }).limit(50);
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

  useEffect(() => { setTarget(mode === 'pati' ? 3 : 30); }, [mode]);

  const insufficient = profile ? stake > profile.balance : false;
  const create = async () => {
    setError(''); setBusy(true);
    try {
      const id = await rpc<string>('table_create', { p_size: size, p_mode: mode, p_target: target, p_stake: stake });
      await refreshMyTable();
      nav(`/tab/${id}`);
    } catch (e) { setError((e as Error).message); } finally { setBusy(false); }
  };
  const join = async (id: string) => {
    setError('');
    try { await rpc('table_join', { p_table: id }); await refreshMyTable(); nav(`/tab/${id}`); }
    catch (e) { setError((e as Error).message); }
  };

  return (
    <Page size="wide">
      <TitleBar title="Kreye yon tab" />
      {myTableId && <Link className="banner" to={`/tab/${myTableId}`}>Ou deja chita sou yon tab. Tounen ladan l →</Link>}
      <div className="lobby-grid">
      <section className="stack-12 lobby-create">
      <div className="seg" role="group" aria-label="Kantite jwè">
        {([2, 4] as const).map(n => <button key={n} className="choice" aria-pressed={size === n} onClick={() => setSize(n)}>{n} jwè</button>)}
      </div>
      <div className="seg" role="group" aria-label="Fason pou genyen">
        <button className="choice" aria-pressed={mode === 'pati'} onClick={() => setMode('pati')}>Pa pati</button>
        <button className="choice" aria-pressed={mode === 'pwen'} onClick={() => setMode('pwen')}>Pa pwen</button>
      </div>
      <label className="field inline">Objektif
        <select value={target} onChange={e => setTarget(Number(e.target.value))}>
          {(mode === 'pati' ? PATI_TARGETS : PWEN_TARGETS).map(v => <option key={v} value={v}>{goal(mode, v)}</option>)}
        </select>
      </label>
      <label className="field inline">Miz (token)
        <input type="number" inputMode="numeric" min={1} value={stake} onChange={e => setStake(Math.max(0, Math.floor(Number(e.target.value) || 0)))} />
      </label>
      {insufficient && <ErrorBox message={`Ou pa gen ase token. Ou genyen ${fmt(profile!.balance)}.`} />}
      {insufficient && <Link className="btn navy-outline" to="/achte">+ Achte token</Link>}
      {error && <ErrorBox message={error} />}
      <button className="btn primary big" disabled={busy || stake < 1 || insufficient || !!myTableId} onClick={create}>
        {busy ? 'Tann…' : 'Kreye tab la'}
      </button>
      </section>
      <section className="stack-10">
      <h2 className="h2">Tab k ap tann jwè</h2>
      {loadError ? <ErrorBox message={loadError} /> : !list ? <Spinner /> : !list.length ? (
        <Empty>Pa gen tab k ap tann pou kounye a. Kreye youn!</Empty>
      ) : list.map(t => (
        <div key={t.id} className="lobby-row">
          <Avatar name={t.names.filter(Boolean)[0] ?? '?'} />
          <div className="grow">
            <b>{t.names.filter(Boolean)[0] ?? '…'}</b>
            <div className="sub">{t.names.filter(Boolean).length}/{t.size} jwè · {goal(t.mode, t.target)} · {fmt(t.stake)} token</div>
          </div>
          <button className="btn primary small" disabled={!!myTableId} onClick={() => join(t.id)}>Antre</button>
        </div>
      ))}
      </section>
      </div>
    </Page>
  );
}
