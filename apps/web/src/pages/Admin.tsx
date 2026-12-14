// Admin panel (desktop). Requires role = admin and a TOTP second factor.
import { useCallback, useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../lib/supabase';
import { rpc } from '../lib/api';
import { ErrorBox, Spinner } from '../components/ui';
import { fmt } from '../lib/format';

type Tab = 'peman' | 'jwe' | 'ledger' | 'ajiste' | 'pake' | 'parametr' | 'tab' | 'flag' | 'odit';
const TABS: [Tab, string][] = [
  ['peman', 'Peman'], ['jwe', 'Jwè'], ['ledger', 'Ledger'], ['ajiste', 'Ajisteman'], ['pake', 'Pakè ak pri'],
  ['parametr', 'Paramèt'], ['tab', 'Tab an dirèk'], ['flag', 'Sispèk'], ['odit', 'Odit'],
];

export default function Admin() {
  const [mfa, setMfa] = useState<'loading' | 'ok' | 'need'>('loading');
  const [tab, setTab] = useState<Tab>('peman');
  const check = useCallback(async () => {
    const { data } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    setMfa(data?.currentLevel === 'aal2' ? 'ok' : 'need');
  }, []);
  useEffect(() => { void check(); }, [check]);

  return (
    <div className="admin">
      <header><b>Tize Pari · Admin</b><Link to="/akey">← App la</Link></header>
      {mfa === 'loading' ? <Spinner /> : mfa === 'need' ? <Mfa onDone={check} /> : (
        <>
          <nav>{TABS.map(([k, l]) => <button key={k} aria-pressed={tab === k} onClick={() => setTab(k)}>{l}</button>)}</nav>
          <section>
            {tab === 'peman' && <Payments />}
            {tab === 'jwe' && <Users />}
            {tab === 'ledger' && <Ledger />}
            {tab === 'ajiste' && <Adjust />}
            {tab === 'pake' && <Packs />}
            {tab === 'parametr' && <Settings />}
            {tab === 'tab' && <LiveTables />}
            {tab === 'flag' && <Flags />}
            {tab === 'odit' && <JsonList fn="admin_audit_log" args={{ p_page: 0 }} />}
          </section>
        </>
      )}
    </div>
  );
}

function Mfa({ onDone }: { onDone: () => void }) {
  const [factorId, setFactorId] = useState<string | null>(null);
  const [qr, setQr] = useState<string | null>(null);
  const [code, setCode] = useState('');
  const [error, setError] = useState('');
  useEffect(() => {
    void (async () => {
      const { data } = await supabase.auth.mfa.listFactors();
      const totp = data?.totp?.find(f => f.status === 'verified');
      if (totp) return setFactorId(totp.id);
      const { data: en, error } = await supabase.auth.mfa.enroll({ factorType: 'totp', friendlyName: 'Tize Pari admin ' + Date.now() });
      if (error || !en) return setError('Nou pa t ka aktive 2FA. Verifye MFA aktive nan Supabase Auth.');
      setFactorId(en.id); setQr(en.totp.qr_code);
    })();
  }, []);
  const verify = async () => {
    setError('');
    const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: factorId!, code: code.trim() });
    if (error) return setError('Kòd la pa bon.');
    onDone();
  };
  return (
    <div className="mfa">
      <h2>Verifikasyon 2 etap</h2>
      {qr && <><p>Eskane kòd QR sa a ak Google Authenticator oswa yon lòt app TOTP.</p><img src={qr} alt="Kòd QR 2FA" width={180} height={180} /></>}
      <label>Kòd 6 chif<input inputMode="numeric" value={code} onChange={e => setCode(e.target.value)} /></label>
      <button disabled={!factorId || code.length < 6} onClick={verify}>Verifye</button>
      {error && <ErrorBox message={error} />}
    </div>
  );
}

function useLoad<T>(fn: string, args: Record<string, unknown> = {}) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const key = fn + JSON.stringify(args);
  const load = useCallback(async () => {
    setError('');
    try { setData(await rpc<T>(fn, args)); } catch (e) { setError((e as Error).message); }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  useEffect(() => { void load(); }, [load]);
  return { data, error, load };
}

type PaymentRow = { id: string; tokens: number; price_htg: number; provider: string; payer_phone: string; provider_ref: string | null; status: string; created_at: string; name: string };
function Payments() {
  const [status, setStatus] = useState('submitted');
  const { data, error, load } = useLoad<PaymentRow[]>('admin_payments', { p_status: status });
  const [msg, setMsg] = useState('');
  const act = async (id: string, action: 'confirm' | 'reject') => {
    setMsg('');
    const reason = action === 'reject' ? prompt('Rezon refi a:') : null;
    if (action === 'reject' && !reason) return;
    try {
      if (action === 'confirm') await rpc('admin_payment_confirm', { p_payment: id });
      else await rpc('admin_payment_reject', { p_payment: id, p_reason: reason });
      setMsg(action === 'confirm' ? 'Token yo kredite.' : 'Refize.'); void load();
    }
    catch (e) { setMsg((e as Error).message); }
  };
  return (
    <>
      <div className="toolbar">
        {['submitted', 'pending', 'confirmed', 'rejected', 'failed'].map(s => <button key={s} aria-pressed={status === s} onClick={() => setStatus(s)}>{s}</button>)}
        <button onClick={load}>Rafrechi</button>
      </div>
      <p className="small">Verifye chak referans nan kont machann MonCash / NatCash la anvan ou konfime. Yon referans ka kredite yon sèl fwa.</p>
      {msg && <p>{msg}</p>}
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : (
        <table>
          <thead><tr><th>Dat</th><th>Jwè</th><th>Telefòn</th><th>Metòd</th><th>Token</th><th>HTG</th><th>Referans</th><th /></tr></thead>
          <tbody>{data.map(p => (
            <tr key={p.id}>
              <td>{new Date(p.created_at).toLocaleString()}</td><td>{p.name}</td><td>{p.payer_phone}</td><td>{p.provider}</td>
              <td>{fmt(p.tokens)}</td><td>{fmt(p.price_htg)}</td><td><code>{p.provider_ref ?? '—'}</code></td>
              <td>{(p.status === 'submitted' || p.status === 'pending') && <>
                <button disabled={!p.provider_ref} onClick={() => act(p.id, 'confirm')}>Konfime</button>
                <button onClick={() => act(p.id, 'reject')}>Refize</button></>}</td>
            </tr>))}
          </tbody>
        </table>
      )}
    </>
  );
}

type UserRow = { id: string; name: string; email: string; phone: string | null; balance: number; role: string; suspended: boolean; matches_played: number; matches_won: number };
function Users() {
  const [q, setQ] = useState('');
  const [search, setSearch] = useState('');
  const { data, error, load } = useLoad<UserRow[]>('admin_users', { p_q: search, p_page: 0 });
  const suspend = async (u: UserRow) => { await rpc('admin_set_suspended', { p_user: u.id, p_suspended: !u.suspended }); void load(); };
  const reset = async (u: UserRow) => {
    const password = prompt(`Nouvo modpas pou ${u.name} (omwen 6 karaktè):`);
    if (!password) return;
    try { await rpc('admin_reset_password', { p_user: u.id, p_password: password }); alert('Modpas la chanje.'); } catch (e) { alert((e as Error).message); }
  };
  return (
    <>
      <div className="toolbar"><input placeholder="Non, imèl oswa telefòn" value={q} onChange={e => setQ(e.target.value)} /><button onClick={() => setSearch(q)}>Chèche</button></div>
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : (
        <table>
          <thead><tr><th>Non</th><th>Imèl</th><th>Balans</th><th>Match</th><th>Genyen</th><th>Wòl</th><th /></tr></thead>
          <tbody>{data.map(u => (
            <tr key={u.id} className={u.suspended ? 'muted' : ''}>
              <td>{u.name}</td><td>{u.email}</td><td>{fmt(u.balance)}</td><td>{u.matches_played}</td><td>{u.matches_won}</td><td>{u.role}</td>
              <td><button onClick={() => suspend(u)}>{u.suspended ? 'Reaktive' : 'Sispann'}</button><button onClick={() => reset(u)}>Chanje modpas</button>
                <button onClick={() => navigator.clipboard.writeText(u.id)}>Kopye ID</button></td>
            </tr>))}
          </tbody>
        </table>
      )}
    </>
  );
}

function Ledger() {
  const [user, setUser] = useState('');
  const [filter, setFilter] = useState('');
  const { data, error } = useLoad<Record<string, unknown>[]>('admin_ledger', { p_user: filter || null, p_page: 0 });
  return (
    <>
      <div className="toolbar"><input placeholder="ID jwè (opsyonèl)" value={user} onChange={e => setUser(e.target.value)} /><button onClick={() => setFilter(user.trim())}>Filtre</button></div>
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : <Rows rows={data} />}
    </>
  );
}

function Adjust() {
  const [f, setF] = useState({ userId: '', delta: '', reason: '' });
  const [msg, setMsg] = useState('');
  const submit = async () => {
    setMsg('');
    try {
      const bal = await rpc<number>('admin_adjust', { p_user: f.userId.trim(), p_delta: Math.trunc(Number(f.delta)), p_reason: f.reason });
      setMsg(`Fèt. Nouvo balans: ${fmt(Number(bal))}`); setF({ userId: '', delta: '', reason: '' });
    } catch (e) { setMsg((e as Error).message); }
  };
  return (
    <div className="form-admin">
      <p>Ajisteman alamen: chak ajisteman ale nan ledger a ak nan odit la. Rezon an obligatwa.</p>
      <label>ID jwè<input value={f.userId} onChange={e => setF({ ...f, userId: e.target.value })} /></label>
      <label>Kantite (+ oswa −)<input type="number" value={f.delta} onChange={e => setF({ ...f, delta: e.target.value })} /></label>
      <label>Rezon<input value={f.reason} onChange={e => setF({ ...f, reason: e.target.value })} /></label>
      <button disabled={!f.userId || !f.delta || f.reason.trim().length < 5} onClick={submit}>Anrejistre</button>
      {msg && <p>{msg}</p>}
    </div>
  );
}

type Pack = { id: number; tokens: number; price_htg: number | null; active: boolean };
function Packs() {
  const { data, error, load } = useLoad<Pack[]>('admin_packs');
  const save = async (p: Pack, price: string, active: boolean) => {
    try { await rpc('admin_set_pack', { p_id: p.id, p_price: price ? Number(price) : null, p_active: active }); void load(); }
    catch (e) { alert((e as Error).message); }
  };
  if (error) return <ErrorBox message={error} />;
  if (!data) return <Spinner />;
  return (
    <>
      <p>Mete pri an HTG pou chak pakè. Yon pakè san pri pa parèt pou vann. Apre sa, louvri vant yo nan Paramèt (sales_open).</p>
      <table>
        <thead><tr><th>Token</th><th>Pri HTG</th><th>Aktif</th><th /></tr></thead>
        <tbody>{data.map(p => <PackRow key={p.id} p={p} onSave={save} />)}</tbody>
      </table>
    </>
  );
}
function PackRow({ p, onSave }: { p: Pack; onSave: (p: Pack, price: string, active: boolean) => void }) {
  const [price, setPrice] = useState(p.price_htg ? String(p.price_htg) : '');
  const [active, setActive] = useState(p.active);
  return (
    <tr><td>{fmt(p.tokens)}</td><td><input type="number" value={price} onChange={e => setPrice(e.target.value)} /></td>
      <td><input type="checkbox" checked={active} onChange={e => setActive(e.target.checked)} /></td>
      <td><button onClick={() => onSave(p, price, active)}>Anrejistre</button></td></tr>
  );
}

function Settings() {
  const { data, error, load } = useLoad<{ key: string; value: unknown }[]>('admin_settings');
  const save = async (key: string, raw: string) => {
    const value = raw === 'true' ? true : raw === 'false' ? false : /^-?\d+(\.\d+)?$/.test(raw) ? Number(raw) : raw;
    try { await rpc('admin_set_setting', { p_key: key, p_value: value }); void load(); } catch (e) { alert((e as Error).message); }
  };
  if (error) return <ErrorBox message={error} />;
  if (!data) return <Spinner />;
  return (
    <table>
      <thead><tr><th>Paramèt</th><th>Valè</th><th /></tr></thead>
      <tbody>{data.map(s => <SettingRow key={s.key} k={s.key} v={typeof s.value === 'string' ? s.value : JSON.stringify(s.value)} editable onSave={save} />)}</tbody>
    </table>
  );
}
function SettingRow({ k, v, editable, onSave }: { k: string; v: string; editable: boolean; onSave: (k: string, v: string) => void }) {
  const [val, setVal] = useState(v);
  return <tr><td>{k}</td><td>{editable ? <input value={val} onChange={e => setVal(e.target.value)} /> : v}</td><td>{editable && <button onClick={() => onSave(k, val)}>Anrejistre</button>}</td></tr>;
}

function Flags() {
  const { data, error, load } = useLoad<Record<string, unknown>[]>('admin_flags');
  if (error) return <ErrorBox message={error} />;
  if (!data) return <Spinner />;
  return (
    <>
      <p>Modèl sispèk pou verifye: menm jwè k ap genyen menm moun yo plizyè fwa, oswa menm IP / menm telefòn sou menm tab.</p>
      <Rows rows={data} action={r => <button onClick={async () => { await rpc('admin_flag_review', { p_id: r.id }); void load(); }}>Verifye</button>} />
    </>
  );
}

function LiveTables() {
  const { data, error, load } = useLoad<Record<string, unknown>[]>('admin_live_tables');
  if (error) return <ErrorBox message={error} />;
  if (!data) return <Spinner />;
  const cancel = async (id: unknown) => {
    if (!confirm('Anile tab sa a epi ranbouse tout miz yo?')) return;
    try { await rpc('admin_cancel_table', { p_table: id }); void load(); } catch (e) { alert((e as Error).message); }
  };
  return <><div className="toolbar"><button onClick={load}>Rafrechi</button></div><Rows rows={data} action={r => <button onClick={() => cancel(r.id)}>Anile + ranbouse</button>} /></>;
}

function JsonList({ fn, args }: { fn: string; args?: Record<string, unknown> }) {
  const { data, error, load } = useLoad<Record<string, unknown>[]>(fn, args);
  if (error) return <ErrorBox message={error} />;
  if (!data) return <Spinner />;
  return <><div className="toolbar"><button onClick={load}>Rafrechi</button></div><Rows rows={data} /></>;
}

function Rows({ rows, action }: { rows: Record<string, unknown>[]; action?: (r: Record<string, unknown>) => React.ReactNode }) {
  if (!rows.length) return <p>Anyen pou kounye a.</p>;
  const cols = Object.keys(rows[0]!);
  return (
    <table>
      <thead><tr>{cols.map(c => <th key={c}>{c}</th>)}{action && <th />}</tr></thead>
      <tbody>{rows.map((r, i) => (
        <tr key={i}>{cols.map(c => <td key={c}>{typeof r[c] === 'object' ? JSON.stringify(r[c]) : String(r[c] ?? '')}</td>)}{action && <td>{action(r)}</td>}</tr>
      ))}</tbody>
    </table>
  );
}
