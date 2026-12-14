import { useState } from 'react';
import { Link } from 'react-router-dom';
import { ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { useSession } from '../lib/session';
import { rpc } from '../lib/api';
import { fmt, signed } from '../lib/format';

export default function Stats() {
  const { profile, logout, refresh } = useSession();
  if (!profile) return <Page nav><Spinner /></Page>;
  const rate = profile.matches_played ? Math.round((100 * profile.matches_won) / profile.matches_played) : 0;
  const net = Number(profile.tokens_won) - Number(profile.tokens_staked);
  return (
    <Page nav>
      <TitleBar title="Estatistik mwen" />
      <section className="ring-card">
        <div className="ring" role="progressbar" aria-label="Match ou genyen" aria-valuenow={rate} aria-valuemin={0} aria-valuemax={100}
          style={{ ['--p' as string]: rate }}>
          <div className="ring-in"><div className="ring-v">{rate}%</div><div className="sub">genyen</div></div>
        </div>
      </section>
      <div className="grid-2">
        <div className="stat"><div className="v">{fmt(profile.matches_played)}</div>Match jwe</div>
        <div className="stat"><div className="v">{fmt(profile.matches_won)}</div>Match genyen</div>
        <div className="stat blue"><div className="v">{fmt(profile.kabes_count)}</div>Fwa 2 kabès</div>
        <div className={'stat ' + (net >= 0 ? 'green-fill' : 'red-fill')}><div className="v">{signed(net)}</div>Token net</div>
      </div>
      <Link className="btn primary big" to="/top10">Gade ran mwen nan platfòm la</Link>
      <Limits onSaved={refresh} current={profile.daily_stake_limit} until={profile.self_excluded_until} />
      {profile.role === 'admin' && <Link className="btn outline" to="/admin">Panèl admin</Link>}
      <button className="btn outline" onClick={() => void logout()}>Dekonekte</button>
    </Page>
  );
}

function Limits({ current, until, onSaved }: { current: number | null; until: string | null; onSaved: () => Promise<void> }) {
  const [open, setOpen] = useState(false);
  const [limit, setLimit] = useState(current ? String(current) : '');
  const [days, setDays] = useState('');
  const [msg, setMsg] = useState('');
  const [error, setError] = useState('');
  const paused = until && new Date(until) > new Date();
  const save = async (args: Record<string, unknown>) => {
    setError(''); setMsg('');
    try { await rpc('set_limits', args); await onSaved(); setMsg('Anrejistre.'); } catch (e) { setError((e as Error).message); }
  };
  return (
    <section className="card">
      <button className="link-btn b" aria-expanded={open} onClick={() => setOpen(!open)}>Jwe ak responsablite {open ? '▲' : '▼'}</button>
      {paused && <p className="small">Kont ou an poz jiska {new Date(until!).toLocaleDateString('fr-HT')}.</p>}
      {open && (
        <div className="stack-10 mt-6">
          <label className="field">Limit miz pa jou (token)
            <input type="number" inputMode="numeric" min={1} value={limit} onChange={e => setLimit(e.target.value)} placeholder="Pa gen limit" />
          </label>
          <button className="btn navy-outline" onClick={() => save(limit ? { p_daily_limit: Math.floor(Number(limit)) } : { p_clear_limit: true })}>Mete limit lan</button>
          <label className="field">Mete kont mwen an poz pou (jou)
            <input type="number" inputMode="numeric" min={1} max={3650} value={days} onChange={e => setDays(e.target.value)} />
          </label>
          <button className="btn navy-outline" disabled={!days} onClick={() => save({ p_pause_days: Math.floor(Number(days)) })}>Mete an poz</button>
          {msg && <div className="small green">{msg}</div>}
          {error && <ErrorBox message={error} />}
        </div>
      )}
    </section>
  );
}
