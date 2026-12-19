// Admin panel (laptop). Requires role = admin and a TOTP second factor.
// UI only: every action calls the same database / Edge Function as before.
import { useCallback, useEffect, useMemo, useState, type ReactNode } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../lib/supabase';
import { callFn, pingBazik, rpc } from '../lib/api';
import { Avatar, ErrorBox, Spinner } from '../components/ui';
import { fmt, goal } from '../lib/format';
import { useSession } from '../lib/session';
import { forgetPros, ProBadge, usePros, PlayerBadges } from '../lib/pro';
import { champPrizes, CHAMP_STATUS, type ChampRow } from '../lib/champ';

type Tab = 'apesi' | 'peman' | 'retre' | 'pake' | 'jwe' | 'ledger' | 'ajiste' | 'tab' | 'chanp' | 'flag' | 'parametr' | 'odit';

// ---------- small pieces ----------
const IC: Record<string, ReactNode> = {
  home: <><path d="M3 11l9-8 9 8" /><path d="M5 10v10h14V10" /></>,
  cash: <><rect x="2" y="6" width="20" height="12" rx="2" /><circle cx="12" cy="12" r="3" /></>,
  out: <><path d="M12 3v12M7 8l5-5 5 5" /><path d="M4 15v4a2 2 0 002 2h12a2 2 0 002-2v-4" /></>,
  users: <><circle cx="9" cy="8" r="4" /><path d="M2 21a7 7 0 0114 0" /><path d="M16 4a4 4 0 010 8M22 21a7 7 0 00-5-6.7" /></>,
  list: <path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01" />,
  adj: <path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6" />,
  box: <><path d="M21 8l-9-5-9 5 9 5 9-5z" /><path d="M3 8v8l9 5 9-5V8" /></>,
  gear: <><circle cx="12" cy="12" r="3" /><path d="M19.4 15a1.7 1.7 0 00.3 1.8l.1.1a2 2 0 11-2.8 2.8l-.1-.1a1.7 1.7 0 00-2.9 1.2V21a2 2 0 11-4 0v-.1a1.7 1.7 0 00-2.9-1.2l-.1.1a2 2 0 11-2.8-2.8l.1-.1a1.7 1.7 0 00-1.2-2.9H3a2 2 0 110-4h.1a1.7 1.7 0 001.2-2.9l-.1-.1a2 2 0 112.8-2.8l.1.1a1.7 1.7 0 002.9-1.2V3a2 2 0 114 0v.1a1.7 1.7 0 002.9 1.2l.1-.1a2 2 0 112.8 2.8l-.1.1a1.7 1.7 0 001.2 2.9H21a2 2 0 110 4h-.1a1.7 1.7 0 00-1.5 1z" /></>,
  alert: <><path d="M12 3l10 18H2L12 3z" /><path d="M12 10v5M12 18h.01" /></>,
  eye: <><path d="M1 12s4-8 11-8 11 8 11 8-4 8-11 8S1 12 1 12z" /><circle cx="12" cy="12" r="3" /></>,
  shield: <><path d="M12 2l8 4v6c0 5-3.5 9-8 10-4.5-1-8-5-8-10V6l8-4z" /><path d="M9 12l2 2 4-4" /></>,
  grid: <><rect x="3" y="3" width="7" height="7" rx="1.5" /><rect x="14" y="3" width="7" height="7" rx="1.5" /><rect x="3" y="14" width="7" height="7" rx="1.5" /><rect x="14" y="14" width="7" height="7" rx="1.5" /></>,
  refresh: <><path d="M21 12a9 9 0 11-3-6.7L21 8" /><path d="M21 3v5h-5" /></>,
  check: <path d="M20 6L9 17l-5-5" />,
  x: <path d="M18 6L6 18M6 6l12 12" />,
  copy: <><rect x="9" y="9" width="12" height="12" rx="2" /><path d="M5 15V5a2 2 0 012-2h10" /></>,
  search: <><circle cx="11" cy="11" r="7" /><path d="M20 20l-3.5-3.5" /></>,
  bell: <><path d="M6 8a6 6 0 0112 0c0 7 3 8 3 8H3s3-1 3-8" /><path d="M10 20a2 2 0 004 0" /></>,
  back: <path d="M19 12H5M11 18l-6-6 6-6" />,
  trophy: <><path d="M8 21h8M12 17v4M7 4h10v5a5 5 0 01-10 0V4z" /><path d="M17 5h3v2a3 3 0 01-3 3M7 5H4v2a3 3 0 003 3" /></>,
};
const I = ({ n, s = 20, c }: { n: string; s?: number; c?: string }) => (
  <svg className="ic" width={s} height={s} viewBox="0 0 24 24" style={c ? { stroke: c } : undefined} aria-hidden>{IC[n]}</svg>
);
const St = ({ s }: { s: string }) => <span className={'st ' + s}>{s}</span>;
const Method = ({ p }: { p: string }) => (
  <span className="mt"><i className={p === 'moncash' ? 'mc' : 'nc'}>{p === 'moncash' ? 'M' : 'N'}</i>{p === 'moncash' ? 'MonCash' : 'NatCash'}</span>
);
const mask = (phone: string | null | undefined) => {
  const d = (phone ?? '').replace(/\D/g, '').replace(/^509(?=\d{8}$)/, '');
  return d.length === 8 ? `+509 ${d.slice(0, 4)} ••${d.slice(6)}` : phone ?? '—';
};
const full = (phone: string | null | undefined) => {
  const d = (phone ?? '').replace(/\D/g, '').replace(/^509(?=\d{8}$)/, '');
  return d.length === 8 ? `+509 ${d.slice(0, 4)} ${d.slice(4)}` : phone ?? '—';
};
const hm = (iso: string) => new Date(iso).toLocaleTimeString('fr-HT', { hour: '2-digit', minute: '2-digit' });
const isToday = (iso: string) => new Date(iso).toDateString() === new Date().toDateString();
const when = (iso: string) => <>{hm(iso)}{!isToday(iso) && <small className="fine"><br />{new Date(iso).toLocaleDateString('fr-HT', { day: 'numeric', month: 'short' })}</small>}</>;
const TONES = ['green', 'pink', 'blue', 'gold', 'light'] as const;
const tone = (s: string) => TONES[[...s].reduce((a, c) => a + c.charCodeAt(0), 0) % TONES.length]!;
const DAYS = ['Dimanch', 'Lendi', 'Madi', 'Mèkredi', 'Jedi', 'Vandredi', 'Samdi'];
const MONTHS = ['janvye', 'fevriye', 'mas', 'avril', 'me', 'jen', 'jiyè', 'out', 'septanm', 'oktòb', 'novanm', 'desanm'];
const today = () => { const d = new Date(); return `${DAYS[d.getDay()]} ${d.getDate()} ${MONTHS[d.getMonth()]}`; };
const pct = (a: number, b: number) => (b > 0 ? Math.round(((a - b) / b) * 100) : null);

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

/** Panel with a title row. */
const Card = ({ title, extra, children, className = '' }: { title?: ReactNode; extra?: ReactNode; children: ReactNode; className?: string }) => (
  <section className={'acard ' + className}>
    {(title || extra) && <div className="acard-head">{title && <h2>{title}</h2>}<div className="grow" />{extra}</div>}
    {children}
  </section>
);
const Kpi = ({ icon, color, label, value, unit, note, noteClass = '', spark }: { icon: string; color: string; label: string; value: ReactNode; unit?: string; note?: ReactNode; noteClass?: string; spark?: number[] }) => (
  <div className="kpi">
    <span className="l"><I n={icon} s={16} c={color} />{label}</span>
    <b>{value}{unit && <small> {unit}</small>}</b>
    {note != null && <span className={'d ' + noteClass}>{note}</span>}
    {spark && spark.length > 1 && <Spark values={spark} color={color} />}
  </div>
);
function Spark({ values, color }: { values: number[]; color: string }) {
  const max = Math.max(1, ...values); const w = 300; const h = 46;
  const pts = values.map((v, i) => `${(i / (values.length - 1)) * w},${h - 4 - (v / max) * (h - 8)}`).join(' ');
  return <svg className="spark" viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none" aria-hidden><polyline points={pts} fill="none" stroke={color} strokeWidth="2.5" strokeLinejoin="round" vectorEffect="non-scaling-stroke" /></svg>;
}
const Pills = <K extends string>({ value, onChange, items }: { value: K; onChange: (k: K) => void; items: [K, string, number?][] }) => (
  <div className="pills">{items.map(([k, l, n]) => (
    <button key={k} aria-pressed={value === k} onClick={() => onChange(k)}>{l}{n != null && n > 0 && <i>{n}</i>}</button>
  ))}</div>
);
const Msg = ({ text }: { text: string }) => (text ? <p className="amsg" role="status">{text}</p> : null);

// ---------- data shapes ----------
interface Overview {
  days: number; deposits: number; deposits_prev: number; deposits_today: number; deposits_yesterday: number; withdrawals: number;
  wd_open: number; wd_open_htg: number; wd_review: number; tokens: number; accounts: number; new_today: number; new_yesterday: number;
  live_tables: number; live_pot: number; payments_waiting: number; flags: number; series: { day: string; dep: number; wd: number; new: number }[];
}
type PaymentRow = { id: string; tokens: number; price_htg: number; provider: string; payer_phone: string; provider_ref: string | null; status: string; created_at: string; name: string; gateway?: string | null; item?: string };
type WdRow = { id: string; name: string; balance: number; tokens: number; amount_htg: number; fee_htg: number; provider: string; phone: string;
  first_name: string; last_name: string; status: string; reference: string; provider_txn: string | null; failure_reason: string | null;
  created_at: string; updated_at: string; decided_at: string | null; sent_at: string | null };
type LiveRow = { id: string; status: string; size: number; mode: string; target: number; stake: number; pot: number; names: (string | null)[]; round: number; scores: number[] | null; created_at: string; started_at: string | null };
type FlagRow = { id: number; kind: string; user_ids: string[]; table_id: string | null; details: Record<string, unknown> | null; created_at: string };
interface Counts { pay: number; wd: number; flags: number }

/** Overview numbers need patch-03. Without it the screens still work, the numbers show "—". */
function useOverview(days: number, tick: number) {
  const [o, setO] = useState<Overview | null | undefined>(undefined);
  useEffect(() => {
    let on = true;
    rpc<Overview>('admin_overview', { p_days: days }).then(r => on && setO(normalize(r))).catch(() => on && setO(null));
    return () => { on = false; };
  }, [days, tick]);
  return o;
}
const normalize = (r: Overview): Overview => {
  const n = (v: unknown) => Number(v ?? 0);
  return { ...r, deposits: n(r.deposits), deposits_prev: n(r.deposits_prev), deposits_today: n(r.deposits_today), deposits_yesterday: n(r.deposits_yesterday),
    withdrawals: n(r.withdrawals), wd_open_htg: n(r.wd_open_htg), tokens: n(r.tokens), live_pot: n(r.live_pot),
    series: (r.series ?? []).map(s => ({ day: s.day, dep: n(s.dep), wd: n(s.wd), new: n(s.new) })) };
};
const dash = (o: Overview | null | undefined, f: (o: Overview) => ReactNode) => (o ? f(o) : o === undefined ? '…' : '—');

// ---------- page ----------
export default function Admin() {
  const [mfa, setMfa] = useState<'loading' | 'ok' | 'need'>('loading');
  const { profile } = useSession();
  const check = useCallback(async () => {
    const { data } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    setMfa(data?.currentLevel === 'aal2' ? 'ok' : 'need');
  }, []);
  useEffect(() => { void check(); }, [check]);

  if (profile && profile.role !== 'admin') return <Gate><p>Kont sa a pa admin. Si ou fèk mete l admin, dekonekte epi konekte ankò.</p><Link className="btn outline" to="/akey">← Tounen nan app la</Link></Gate>;
  if (mfa === 'loading') return <Gate><Spinner /></Gate>;
  if (mfa === 'need') return <Gate><Mfa onDone={check} /></Gate>;
  return <Shell />;
}

const Logo = () => (
  <div className="adm-logo">
    <i><svg width="16" height="26" viewBox="0 0 22 44" aria-hidden><rect width="22" height="44" rx="4" fill="#042350" /><rect x="3" y="21" width="16" height="1.6" fill="#7ED956" /><circle cx="11" cy="11" r="3" fill="#7ED956" /><circle cx="6" cy="29" r="2.6" fill="#7ED956" /><circle cx="16" cy="37" r="2.6" fill="#7ED956" /></svg></i>
    Tize <span>Domino</span><em>ADMIN</em>
  </div>
);
const Gate = ({ children }: { children: ReactNode }) => <div className="adm adm-gate"><Logo />{children}</div>;

const GROUPS: [string, [Tab, string, string][]][] = [
  ['KÒB', [['peman', 'cash', 'Peman'], ['retre', 'out', 'Retrè'], ['pake', 'box', 'Pakè ak pri']]],
  ['JWÈ', [['jwe', 'users', 'Jwè'], ['ledger', 'list', 'Ledger'], ['ajiste', 'adj', 'Voye token']]],
  ['JWÈT', [['tab', 'grid', 'Tab an dirèk'], ['chanp', 'trophy', 'Chanpyona'], ['flag', 'alert', 'Sispèk']]],
  ['SISTÈM', [['parametr', 'gear', 'Paramèt'], ['odit', 'eye', 'Odit']]],
];
const TITLES: Record<Tab, [string, string]> = {
  apesi: ['Apèsi', 'tout bagay an dirèk'], peman: ['Peman', 'MonCash ak NatCash'], retre: ['Retrè', 'Bazik MonCash'],
  pake: ['Pakè ak pri', 'pri token yo an HTG'], jwe: ['Jwè', 'kont yo'], ledger: ['Ledger', 'tout mouvman token'],
  ajiste: ['Voye token', 'voye oswa retire token alamen'], tab: ['Tab an dirèk', 'tab k ap tann ak k ap jwe'],
  chanp: ['Chanpyona', 'kreye, lanse oswa anile yon chanpyona'],
  flag: ['Sispèk', 'modèl pou verifye'], parametr: ['Paramèt', 'konfigirasyon platfòm lan'], odit: ['Odit', 'tout aksyon admin'],
};

function Shell() {
  const { profile } = useSession();
  const [tab, setTab] = useState<Tab>('apesi');
  const [tick, setTick] = useState(0);
  const [counts, setCounts] = useState<Counts>({ pay: 0, wd: 0, flags: 0 });
  const [q, setQ] = useState('');
  const [search, setSearch] = useState('');
  const [sendTo, setSendTo] = useState<UserRow | null>(null);
  const bump = useCallback(() => setTick(t => t + 1), []);

  useEffect(() => {
    let on = true;
    const load = async () => {
      const [p, w, f] = await Promise.all([
        rpc<unknown[]>('admin_payments', { p_status: 'submitted' }).catch(() => []),
        rpc<unknown[]>('admin_withdrawals', { p_status: null }).catch(() => []),
        rpc<unknown[]>('admin_flags').catch(() => []),
      ]);
      if (on) setCounts({ pay: p?.length ?? 0, wd: w?.length ?? 0, flags: f?.length ?? 0 });
    };
    void load();
    const t = setInterval(load, 30_000);
    return () => { on = false; clearInterval(t); };
  }, [tick]);

  const go = (t: Tab) => { if (t !== 'ajiste') setSendTo(null); setTab(t); window.scrollTo(0, 0); };
  const cnt: Partial<Record<Tab, [number, boolean]>> = { peman: [counts.pay, true], retre: [counts.wd, false], flag: [counts.flags, false] };
  const waiting = counts.pay + counts.wd + counts.flags;
  const [title, sub] = TITLES[tab];

  return (
    <div className="adm">
      <aside className="adm-side">
        <Logo />
        <nav aria-label="Meni admin">
          <button className="adm-nav" aria-current={tab === 'apesi' ? 'page' : undefined} onClick={() => go('apesi')}><I n="home" />Apèsi</button>
          {GROUPS.map(([g, items]) => (
            <div key={g}>
              <div className="adm-grp">{g}</div>
              {items.map(([k, icon, label]) => {
                const c = cnt[k];
                return (
                  <button key={k} className="adm-nav" aria-current={tab === k ? 'page' : undefined} onClick={() => go(k)}>
                    <I n={icon} />{label}{c && c[0] > 0 && <span className={'cnt' + (c[1] ? ' y' : '')}>{c[0]}</span>}
                  </button>
                );
              })}
            </div>
          ))}
        </nav>
        <div className="adm-sec"><I n="shield" s={22} c="#7ED956" /><div><b>2 etap aktif</b>Kòd 2 etap la verifye</div></div>
        <Link className="adm-back" to="/akey"><I n="back" s={16} />Tounen nan app la</Link>
      </aside>
      <div className="adm-main">
        <header className="adm-top">
          <div><h1>{title}</h1><div className="fine">{today()} · {sub}</div></div>
          <div className="grow" />
          <form className="adm-search" role="search" onSubmit={e => { e.preventDefault(); setSearch(q.trim()); go('jwe'); }}>
            <I n="search" s={18} /><input placeholder="Chèche jwè: non, imèl, telefòn…" value={q} onChange={e => setQ(e.target.value)} aria-label="Chèche jwè" />
          </form>
          <button className="adm-bell" onClick={() => go('apesi')} aria-label={`${waiting} bagay ap tann`} title={`${waiting} bagay ap tann`}>
            <I n="bell" s={19} c="#C9D4F5" />{waiting > 0 && <i />}
          </button>
          <div className="adm-me"><div><b>{profile?.name ?? ''}</b><div className="fine">Administratè</div></div><Avatar name={profile?.name ?? '?'} tone="gold" /></div>
        </header>
        <main className="adm-body">
          {tab === 'apesi' && <Overview tick={tick} bump={bump} go={go} counts={counts} />}
          {tab === 'peman' && <Payments bump={bump} />}
          {tab === 'retre' && <Withdrawals tick={tick} bump={bump} go={go} counts={counts} />}
          {tab === 'pake' && <Packs />}
          {tab === 'jwe' && <Users initial={search} key={search} onSend={u => { setSendTo(u); go('ajiste'); }} />}
          {tab === 'ledger' && <Ledger />}
          {tab === 'ajiste' && <Adjust preset={sendTo} key={sendTo?.id ?? 'none'} />}
          {tab === 'tab' && <LiveTables bump={bump} />}
          {tab === 'chanp' && <AdminChampionships />}
          {tab === 'flag' && <Flags bump={bump} />}
          {tab === 'parametr' && <Settings />}
          {tab === 'odit' && <JsonList fn="admin_audit_log" args={{ p_page: 0 }} />}
        </main>
      </div>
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
      const { data: en, error } = await supabase.auth.mfa.enroll({ factorType: 'totp', friendlyName: 'Tize Domino admin ' + Date.now() });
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
    <div className="acard mfa">
      <h2>Verifikasyon 2 etap</h2>
      {qr && <><p className="fine">Eskane kòd QR sa a ak Google Authenticator oswa yon lòt app TOTP.</p><img src={qr} alt="Kòd QR 2FA" width={180} height={180} className="qr" /></>}
      <label className="afield">Kòd 6 chif<input inputMode="numeric" autoComplete="one-time-code" value={code} onChange={e => setCode(e.target.value)} onKeyDown={e => e.key === 'Enter' && code.length >= 6 && factorId && verify()} /></label>
      <button className="mb g big" disabled={!factorId || code.length < 6} onClick={verify}>Verifye</button>
      {error && <ErrorBox message={error} />}
      <Link className="fine" to="/akey">← Tounen nan app la</Link>
    </div>
  );
}

// ---------- Apèsi ----------
function Overview({ tick, bump, go, counts }: { tick: number; bump: () => void; go: (t: Tab) => void; counts: Counts }) {
  const [days, setDays] = useState<'7' | '14' | '30'>('14');
  const o = useOverview(Number(days), tick);
  const o14 = useOverview(14, tick);
  const ch = o14 ? pct(o14.deposits, o14.deposits_prev) : null;
  const nd = o14 ? o14.new_today - o14.new_yesterday : 0;
  return (
    <div className="stack-a">
      {o14 === null && <p className="amsg warn">Pou chif yo parèt, kouri <code>patch-03-admin-stats.sql</code> nan SQL Editor Supabase la. Tout lòt bagay mache san li.</p>}
      <div className="kpis">
        <Kpi icon="cash" color="#7ED956" label="Depo (14 jou)" value={dash(o14, o => fmt(o.deposits))} unit="HTG"
          note={ch == null ? (o14 ? 'Pa gen done 14 jou avan' : '') : `${ch >= 0 ? '▲' : '▼'} ${Math.abs(ch)}% sou 14 jou avan`} noteClass={ch != null && ch < 0 ? 'dn' : 'up'} />
        <Kpi icon="out" color="#FFD166" label="Retrè (14 jou)" value={dash(o14, o => fmt(o.withdrawals))} unit="HTG" note={`${counts.wd} ann atant`} noteClass="gold" />
        <Kpi icon="box" color="#A9BAFF" label="Token nan sikilasyon" value={dash(o14, o => fmt(o.tokens))} note={o14 ? `Nan ${fmt(o14.accounts)} kont` : ''} noteClass="fine" />
        <Kpi icon="users" color="#7FD8FF" label="Jwè nouvo jodi a" value={dash(o14, o => fmt(o.new_today))}
          note={o14 ? `${nd >= 0 ? '▲' : '▼'} ${Math.abs(nd)} sou yè` : ''} noteClass={nd < 0 ? 'dn' : 'up'} />
      </div>
      <div className="adm-cols">
        <div className="stack-a">
          <Card title={<>Depo ak retrè <span className="fine">{o?.series.length ? rangeLabel(o.series) : ''} · HTG</span></>}
            extra={<><span className="legend"><i className="g" />Depo</span><span className="legend"><i className="y" />Retrè</span>
              <Pills value={days} onChange={setDays} items={[['7', '7 j'], ['14', '14 j'], ['30', '30 j']]} /></>}>
            {o ? <AreaChart series={o.series} /> : o === undefined ? <Spinner /> : <p className="fine">Grafik la bezwen patch-03.</p>}
          </Card>
          <LiveCard bump={bump} go={go} compact />
        </div>
        <div className="stack-a">
          <PayConfirmCard bump={bump} count={counts.pay} go={go} />
          <FlagsCard bump={bump} go={go} />
        </div>
      </div>
    </div>
  );
}
const rangeLabel = (s: { day: string }[]) => {
  const a = new Date(s[0]!.day + 'T12:00:00'); const b = new Date(s[s.length - 1]!.day + 'T12:00:00');
  return a.getMonth() === b.getMonth() ? `${MONTHS[b.getMonth()]} ${a.getDate()}–${b.getDate()}` : `${a.getDate()} ${MONTHS[a.getMonth()]} – ${b.getDate()} ${MONTHS[b.getMonth()]}`;
};

function AreaChart({ series }: { series: { day: string; dep: number; wd: number }[] }) {
  const W = 900, H = 290, L = 52, R = 14, T = 14, B = 34;
  const max0 = Math.max(1, ...series.map(s => Math.max(s.dep, s.wd)));
  const step = niceStep(max0 / 5); const max = Math.ceil(max0 / step) * step;
  const x = (i: number) => L + (series.length > 1 ? (i / (series.length - 1)) * (W - L - R) : (W - L - R) / 2);
  const y = (v: number) => T + (1 - v / max) * (H - T - B);
  const line = (k: 'dep' | 'wd') => series.map((s, i) => `${i ? 'L' : 'M'}${x(i)},${y(s[k])}`).join('');
  const area = (k: 'dep' | 'wd') => `${line(k)}L${x(series.length - 1)},${y(0)}L${x(0)},${y(0)}Z`;
  const ticks = Array.from({ length: Math.round(max / step) + 1 }, (_, i) => i * step);
  const every = series.length > 16 ? 5 : 2;
  const last = series[series.length - 1];
  const k = (v: number) => (v >= 1000 ? `${Math.round(v / 100) / 10}k`.replace('.0k', 'k') : String(v));
  return (
    <svg className="chart" viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Depo ak retrè chak jou">
      <defs>
        <linearGradient id="gd" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stopColor="#7ED956" stopOpacity=".45" /><stop offset="1" stopColor="#7ED956" stopOpacity="0" /></linearGradient>
        <linearGradient id="gy" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stopColor="#FFD166" stopOpacity=".3" /><stop offset="1" stopColor="#FFD166" stopOpacity="0" /></linearGradient>
      </defs>
      {ticks.map(t => <g key={t}><line x1={L} x2={W - R} y1={y(t)} y2={y(t)} stroke="rgba(255,255,255,.07)" /><text x={L - 10} y={y(t) + 4} textAnchor="end">{k(t)}</text></g>)}
      {series.map((s, i) => (i % every === every - 1 || i === series.length - 1) && <text key={s.day} x={x(i)} y={H - 10} textAnchor="middle">{new Date(s.day + 'T12:00:00').getDate()}</text>)}
      <path d={area('dep')} fill="url(#gd)" /><path d={area('wd')} fill="url(#gy)" />
      <path d={line('dep')} fill="none" stroke="#7ED956" strokeWidth="3" strokeLinejoin="round" />
      <path d={line('wd')} fill="none" stroke="#FFD166" strokeWidth="3" strokeLinejoin="round" />
      {last && <><line x1={x(series.length - 1)} x2={x(series.length - 1)} y1={y(last.dep)} y2={y(0)} stroke="rgba(255,255,255,.25)" strokeDasharray="4 4" /><circle cx={x(series.length - 1)} cy={y(last.dep)} r="6" fill="#7ED956" stroke="#042350" strokeWidth="3" /></>}
      {series.map((s, i) => <circle key={'h' + i} cx={x(i)} cy={y(s.dep)} r="10" fill="transparent"><title>{`${s.day}: depo ${fmt(s.dep)} HTG · retrè ${fmt(s.wd)} HTG`}</title></circle>)}
    </svg>
  );
}
const niceStep = (raw: number) => { const p = 10 ** Math.floor(Math.log10(Math.max(raw, 1))); const m = raw / p; return (m <= 1 ? 1 : m <= 2 ? 2 : m <= 5 ? 5 : 10) * p; };

function usePaymentActions(load: () => void, bump: () => void) {
  const [msg, setMsg] = useState('');
  const act = async (id: string, action: 'confirm' | 'reject') => {
    setMsg('');
    const reason = action === 'reject' ? prompt('Rezon refi a:') : null;
    if (action === 'reject' && !reason) return;
    try {
      if (action === 'confirm') await rpc('admin_payment_confirm', { p_payment: id });
      else await rpc('admin_payment_reject', { p_payment: id, p_reason: reason });
      setMsg(action === 'confirm' ? 'Token yo kredite.' : 'Refize.');
    } catch (e) { setMsg((e as Error).message); }
    load(); bump();
  };
  return { msg, act };
}

function PayConfirmCard({ bump, count, go }: { bump: () => void; count: number; go: (t: Tab) => void }) {
  const { data, error, load } = useLoad<PaymentRow[]>('admin_payments', { p_status: 'submitted' });
  const { msg, act } = usePaymentActions(load, bump);
  return (
    <Card title="Peman pou konfime" extra={count > 0 && <span className="cnt y big">{count}</span>}>
      <p className="fine">Peman manyèl: tcheke referans lan nan MonCash anvan w konfime.</p>
      <Msg text={msg} />
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : !data.length ? <p className="empty">Pa gen peman k ap tann. ✓</p> : (
        <div className="plist">{data.slice(0, 5).map(p => (
          <div key={p.id} className="prow">
            <Avatar name={p.name} tone={tone(p.name)} />
            <div className="grow"><b>{p.name}</b><div className="fine">{p.provider === 'moncash' ? 'MonCash' : 'NatCash'} · {mask(p.payer_phone)}</div><div className="mono">Ref: {p.provider_ref ?? '—'}</div></div>
            <div className="right"><b>{fmt(p.price_htg)} HTG</b><div className="fine">{p.item === 'badge_pro' ? 'Badj Pro' : `${fmt(p.tokens)} tk`}</div></div>
            <button className="sq g" disabled={!p.provider_ref} title="Konfime" aria-label={`Konfime peman ${p.name}`} onClick={() => act(p.id, 'confirm')}><I n="check" s={18} /></button>
            <button className="sq r" title="Refize" aria-label={`Refize peman ${p.name}`} onClick={() => act(p.id, 'reject')}><I n="x" s={16} /></button>
          </div>))}
          {data.length > 5 && <button className="link" onClick={() => go('peman')}>Wè tout {data.length} yo →</button>}
        </div>
      )}
    </Card>
  );
}

function LiveCard({ bump, go, compact }: { bump: () => void; go?: (t: Tab) => void; compact?: boolean }) {
  const { data, error, load } = useLoad<LiveRow[]>('admin_live_tables');
  const cancel = async (id: string) => {
    if (!confirm('Anile tab sa a epi ranbouse tout miz yo?')) return;
    try { await rpc('admin_cancel_table', { p_table: id }); } catch (e) { alert((e as Error).message); }
    load(); bump();
  };
  const rows = compact ? data?.slice(0, 4) : data;
  return (
    <Card title={<>Tab an dirèk {data && <span className="live-pill"><i />{data.length} tab</span>}</>}
      extra={compact && go ? <button className="link" onClick={() => go('tab')}>Wè tout →</button> : <button className="sq n" onClick={load} aria-label="Rafrechi"><I n="refresh" s={16} /></button>}>
      {error ? <ErrorBox message={error} /> : !rows ? <Spinner /> : !rows.length ? <p className="empty">Pa gen tab an dirèk kounye a.</p> : (
        <div className="tlist">{rows.map(t => {
          const players = t.names.filter(Boolean) as string[];
          const stale = t.status === 'playing' && t.started_at && Date.now() - new Date(t.started_at).getTime() > 60 * 60 * 1000;
          return (
            <div key={t.id} className="trow">
              <span className="mono id">#{t.id.slice(0, 4).toUpperCase()}</span>
              <div className="grow"><b>{t.size} jwè · {goal(t.mode, t.target)}</b><div className="fine">{players.join(', ') || '—'}</div></div>
              <span className="pot"><b>{fmt(t.pot || t.stake * players.length)}</b> tk</span>
              <span className={'st ' + (t.status === 'waiting' ? 'review' : stale ? 'review' : 'sent')}>
                {t.status === 'waiting' ? `Ap tann ${players.length}/${t.size}` : t.scores ? (t.mode === 'pati' ? `Pati ${t.round}` : t.scores.join('–')) : 'Ap jwe'}
              </span>
              <button className="mb r" onClick={() => cancel(t.id)}>Anile + ranbouse</button>
            </div>
          );
        })}</div>
      )}
    </Card>
  );
}

const FLAG_LABEL: Record<string, string> = { shared_network: 'Menm rezo / aparèy sou menm tab', repeat_winner: 'Menm jwè genyen menm moun yo plizyè fwa' };
function FlagsCard({ bump, go, full: all }: { bump: () => void; go?: (t: Tab) => void; full?: boolean }) {
  const { data, error, load } = useLoad<FlagRow[]>('admin_flags');
  const review = async (id: number) => { try { await rpc('admin_flag_review', { p_id: id }); } catch (e) { alert((e as Error).message); } load(); bump(); };
  const rows = all ? data : data?.slice(0, 4);
  return (
    <Card title="Sispèk" extra={!all && go && data && data.length > 4 ? <button className="link" onClick={() => go('flag')}>Wè tout →</button> : null}>
      {all && <p className="fine">Modèl sispèk pou verifye: menm jwè k ap genyen menm moun yo plizyè fwa, oswa menm IP / menm telefòn sou menm tab.</p>}
      {error ? <ErrorBox message={error} /> : !rows ? <Spinner /> : !rows.length ? <p className="empty">Pa gen anyen sispèk. ✓</p> : (
        <div className="plist">{rows.map(f => (
          <div key={f.id} className="prow">
            <span className={'fic ' + (f.kind === 'shared_network' ? 'r' : 'y')}><I n={f.kind === 'shared_network' ? 'alert' : 'eye'} s={20} /></span>
            <div className="grow wrap"><b>{FLAG_LABEL[f.kind] ?? f.kind}</b>
              <div className="fine">{f.user_ids.length} kont · {new Date(f.created_at).toLocaleString('fr-HT', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}{f.table_id ? ` · tab #${f.table_id.slice(0, 4).toUpperCase()}` : ''}</div>
              {all && f.details && <div className="mono">{JSON.stringify(f.details)}</div>}
              {all && <div className="mono">{f.user_ids.join(', ')}</div>}
            </div>
            <button className="mb n" onClick={() => review(f.id)}>Verifye</button>
          </div>))}
        </div>
      )}
    </Card>
  );
}

// ---------- Peman ----------
function Payments({ bump }: { bump: () => void }) {
  const [status, setStatus] = useState<'submitted' | 'pending' | 'confirmed' | 'rejected' | 'failed'>('submitted');
  const { data, error, load } = useLoad<PaymentRow[]>('admin_payments', { p_status: status });
  const { msg, act } = usePaymentActions(load, bump);
  return (
    <Card title="Peman yo" extra={<>
      <Pills value={status} onChange={setStatus} items={[['submitted', 'Pou konfime'], ['pending', 'Ap tann'], ['confirmed', 'Konfime'], ['rejected', 'Refize'], ['failed', 'Echwe']]} />
      <button className="sq n" onClick={load} aria-label="Rafrechi"><I n="refresh" s={16} /></button></>}>
      <p className="fine">Verifye chak referans nan kont machann MonCash / NatCash la anvan ou konfime. Yon referans ka kredite yon sèl fwa. Peman MonCash otomatik (Bazik) konfime poukont yo.</p>
      <Msg text={msg} />
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : !data.length ? <p className="empty">Anyen pou kounye a.</p> : (
        <table className="atable">
          <thead><tr><th>Lè</th><th>Jwè</th><th>Metòd</th><th>Kantite</th><th>Referans</th><th>Estati</th><th /></tr></thead>
          <tbody>{data.map(p => (
            <tr key={p.id}>
              <td>{when(p.created_at)}</td><td><b>{p.name}</b></td>
              <td><Method p={p.provider} /><div className="mono">{full(p.payer_phone)}</div></td>
              <td><b>{fmt(p.price_htg)} HTG</b><div className="fine">{p.item === 'badge_pro' ? 'Badj Jwè pwofesyonèl' : `${fmt(p.tokens)} token`}</div></td>
              <td className="mono">{p.provider_ref ?? '—'}{p.gateway === 'bazik' && <div className="fine">Bazik</div>}</td>
              <td><St s={p.status} /></td>
              <td className="act">{(p.status === 'submitted' || p.status === 'pending') && <>
                <button className="mb g" disabled={!p.provider_ref} onClick={() => act(p.id, 'confirm')}><I n="check" s={15} />Konfime</button>
                <button className="sq r" aria-label="Refize" onClick={() => act(p.id, 'reject')}><I n="x" s={16} /></button></>}</td>
            </tr>))}
          </tbody>
        </table>
      )}
    </Card>
  );
}

// ---------- Retrè ----------
type WdFilter = '' | 'review' | 'approved' | 'sending' | 'sent' | 'failed' | 'rejected';
function Withdrawals({ tick, bump, go, counts }: { tick: number; bump: () => void; go: (t: Tab) => void; counts: Counts }) {
  const [status, setStatus] = useState<WdFilter>('');
  const { data, error, load } = useLoad<WdRow[]>('admin_withdrawals', { p_status: status || null });
  const open = useLoad<WdRow[]>('admin_withdrawals', { p_status: null });
  const o = useOverview(14, tick);
  const [sel, setSel] = useState<string | null>(null);
  const [msg, setMsg] = useState('');
  useEffect(() => { void open.load(); /* eslint-disable-next-line react-hooks/exhaustive-deps */ }, [tick]);
  const byStatus = useMemo(() => {
    const m: Record<string, number> = {};
    for (const w of open.data ?? []) m[w.status] = (m[w.status] ?? 0) + 1;
    return m;
  }, [open.data]);
  const selected = data?.find(w => w.id === sel) ?? open.data?.find(w => w.id === sel) ?? data?.find(w => w.status === 'sending') ?? data?.[0];

  const run = async (f: () => Promise<string>) => {
    setMsg('');
    try { const m = await f(); if (m) setMsg(m); } catch (e) { setMsg((e as Error).message); }
    void load(); void open.load(); bump();
  };
  const send = (w: WdRow) => run(async () => {
    if (!confirm(`Voye ${fmt(w.amount_htg)} HTG sou ${w.provider} 509${w.phone} (${w.first_name} ${w.last_name})?`)) return '';
    if (w.status === 'review') await rpc('admin_withdrawal_approve', { p_id: w.id });
    const r = await callFn<{ status: string; reason?: string }>('bazik-withdraw', { id: w.id, action: 'send' });
    return `Rezilta: ${r.status}${r.reason ? ' (' + r.reason + ')' : ''}`;
  });
  const reject = (w: WdRow) => run(async () => {
    const reason = prompt('Rezon refi a (jwè a ap wè l):');
    if (!reason) return '';
    await rpc('admin_withdrawal_reject', { p_id: w.id, p_reason: reason });
    return 'Refize. Token yo retounen.';
  });
  const check = (w: WdRow) => run(async () => `Estati: ${(await callFn<{ status: string }>('bazik-withdraw', { id: w.id, action: 'check' })).status}`);
  const resolve = (w: WdRow, sent: boolean) => run(async () => {
    const note = prompt(sent ? 'Kisa ki montre kòb la te rive? (nòt pou odit)' : 'Poukisa kòb la pa t rive? Token yo ap retounen.');
    if (!note) return '';
    await rpc('admin_withdrawal_resolve', { p_id: w.id, p_sent: sent, p_note: note });
    return 'Fèt.';
  });
  const series = o?.series ?? [];
  const dc = o ? pct(o.deposits_today, o.deposits_yesterday) : null;

  return (
    <div className="stack-a">
      <div className="kpis">
        <Kpi icon="cash" color="#7ED956" label="Depo jodi a" value={dash(o, o => fmt(o.deposits_today))} unit="HTG"
          note={dc == null ? '' : `${dc >= 0 ? '▲' : '▼'} ${Math.abs(dc)}% sou yè`} noteClass={dc != null && dc < 0 ? 'dn' : 'up'} spark={series.map(s => s.dep)} />
        <Kpi icon="out" color="#FFD166" label="Retrè ann atant" value={<>{counts.wd}{o && <small> · {fmt(o.wd_open_htg)} HTG</small>}</>}
          note={`${byStatus.review ?? 0} bezwen revize`} noteClass="gold" spark={series.map(s => s.wd)} />
        <Kpi icon="users" color="#A9BAFF" label="Jwè total" value={dash(o, o => fmt(o.accounts))} note={o ? `▲ ${o.new_today} nouvo jodi a` : ''} noteClass="up" spark={series.map(s => s.new)} />
        <Kpi icon="grid" color="#7FD8FF" label="Tab an dirèk" value={dash(o, o => fmt(o.live_tables))} note={o ? `Pòt total: ${fmt(o.live_pot)} tk` : ''} noteClass="fine" />
      </div>
      <div className="adm-cols wd">
        <Card title="Demann retrè" extra={<>
          <Pills value={status} onChange={s => { setStatus(s); setSel(null); }} items={[['', 'Ouvè', counts.wd], ['review', 'review', byStatus.review], ['approved', 'approved', byStatus.approved], ['sending', 'sending', byStatus.sending], ['sent', 'sent'], ['failed', 'failed'], ['rejected', 'rejected']]} />
          <button className="sq n" onClick={() => { void load(); void open.load(); }} aria-label="Rafrechi"><I n="refresh" s={16} /></button></>}>
          <Msg text={msg} />
          {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : !data.length ? <p className="empty">Anyen pou kounye a.</p> : (
            <table className="atable">
              <thead><tr><th>Lè</th><th>Jwè</th><th>Metòd</th><th>Kantite</th><th>Estati</th><th /></tr></thead>
              <tbody>{data.map(w => (
                <tr key={w.id} className={selected?.id === w.id ? 'sel' : ''} onClick={() => setSel(w.id)}>
                  <td>{when(w.created_at)}</td>
                  <td><b>{w.name}</b><div className="fine">{w.first_name} {w.last_name}</div></td>
                  <td><Method p={w.provider} /><div className="mono">{mask(w.phone)}</div></td>
                  <td><b>{fmt(w.amount_htg)} HTG</b><div className="fine">{fmt(w.tokens)} token</div></td>
                  <td><St s={w.status} />{w.provider_txn && <div className="mono">{w.provider_txn}</div>}</td>
                  <td className="act" onClick={e => e.stopPropagation()}>
                    {(w.status === 'review' || w.status === 'approved') && <>
                      <button className="mb g" onClick={() => send(w)}>{w.status === 'review' && <I n="check" s={15} />}{w.status === 'review' ? 'Apwouve + voye' : 'Voye'}</button>
                      <button className="sq r" aria-label="Refize" onClick={() => reject(w)}><I n="x" s={16} /></button></>}
                    {w.status === 'sending' && <button className="mb n" onClick={() => check(w)}><I n="refresh" s={15} />Tcheke</button>}
                    {w.status === 'sent' && <span className="fine">Fini</span>}
                    {(w.status === 'failed' || w.status === 'rejected') && <button className="mb n" onClick={() => setSel(w.id)}>Wè detay</button>}
                  </td>
                </tr>))}
              </tbody>
            </table>
          )}
        </Card>
        <div className="stack-a">
          {selected ? <WdDetail w={selected} tick={tick} onCheck={check} onResolve={resolve} onSend={send} onReject={reject} /> : <Card title="Retrè an kou"><p className="empty">Chwazi yon retrè.</p></Card>}
          <QuickControls go={go} flags={counts.flags} />
        </div>
      </div>
    </div>
  );
}

const EVENT_LABEL: Record<string, string> = {
  requested: 'Demann voye', approved: 'Apwouve', sending: 'Bazik ap trete l', sent: 'Kòb la rive', failed: 'Pa pase, token yo retounen',
  rejected: 'Refize, token yo retounen', bazik_accepted: 'Bazik aksepte l', sent_manual: 'Make voye alamen',
};
function WdDetail({ w, tick, onCheck, onResolve, onSend, onReject }: { w: WdRow; tick: number; onCheck: (w: WdRow) => void; onResolve: (w: WdRow, sent: boolean) => void; onSend: (w: WdRow) => void; onReject: (w: WdRow) => void }) {
  const [events, setEvents] = useState<{ kind: string; created_at: string }[] | null>(null);
  useEffect(() => {
    let on = true;
    rpc<{ kind: string; created_at: string }[]>('admin_withdrawal_events', { p_id: w.id }).then(e => on && setEvents(e)).catch(() => on && setEvents(null));
    return () => { on = false; };
  }, [w.id, w.status, tick]);
  // Without patch-03: build the timeline from the row itself.
  const steps = events?.length ? events.map(e => [EVENT_LABEL[e.kind] ?? e.kind, e.created_at] as const)
    : ([['Demann voye', w.created_at], w.decided_at ? [w.status === 'rejected' ? 'Refize' : 'Apwouve', w.decided_at] : null, w.sent_at ? ['Kòb la rive', w.sent_at] : null] as ([string, string] | null)[])
      .filter((x): x is [string, string] => x != null);
  const copy = () => navigator.clipboard?.writeText(w.provider_txn ?? w.reference);
  return (
    <Card title="Retrè an kou" extra={<St s={w.status} />}>
      <div className="who"><Avatar name={w.name} tone={tone(w.name)} /><div><b className="h">{w.first_name} {w.last_name}</b><div className="fine">{w.name} · balans {fmt(w.balance)} tk</div></div></div>
      <div className="facts">
        <div><span className="fine">Kantite</span><b className="big">{fmt(w.amount_htg)} HTG</b>{w.fee_htg > 0 && <span className="fine">frè {fmt(w.fee_htg)} HTG</span>}</div>
        <div><span className="fine">Token</span><b className="big">{fmt(w.tokens)}</b></div>
        <div><span className="fine">{w.provider === 'moncash' ? 'MonCash' : 'NatCash'}</span><b className="mono w">{full(w.phone)}</b></div>
        <div><span className="fine">{w.provider_txn ? 'Referans Bazik' : 'Referans'}</span><b className="mono w">{w.provider_txn ?? w.reference} <button className="icon-btn" onClick={copy} aria-label="Kopye referans"><I n="copy" s={14} /></button></b></div>
      </div>
      <ul className="tl">{steps.map(([l, t], i) => <li key={i}>{l} · {hm(t)}{!isToday(t) && ` (${new Date(t).toLocaleDateString('fr-HT', { day: 'numeric', month: 'short' })})`}</li>)}</ul>
      {w.failure_reason && <p className="amsg warn">{w.failure_reason}</p>}
      {w.status === 'sending' && <>
        <button className="mb blue big" onClick={() => onCheck(w)}><I n="refresh" s={16} />Tcheke estati a</button>
        <div className="row2"><button className="mb g big" onClick={() => onResolve(w, true)}>Make voye</button><button className="mb r big" onClick={() => onResolve(w, false)}>Make pa pase</button></div>
        <p className="fine">Make alamen sèlman apre ou verifye nan dashboard Bazik la (10 minit apre).</p>
      </>}
      {(w.status === 'review' || w.status === 'approved') && <div className="row2">
        <button className="mb g big" onClick={() => onSend(w)}>{w.status === 'review' ? 'Apwouve + voye' : 'Voye'}</button>
        <button className="mb r big" onClick={() => onReject(w)}>Refize</button></div>}
    </Card>
  );
}

function QuickControls({ go, flags }: { go: (t: Tab) => void; flags: number }) {
  const st = useSettings();
  return (
    <Card title="Kontwòl rapid">
      <ToggleRow st={st} k="bazik_payments" />
      <ToggleRow st={st} k="withdrawals_open" />
      <div className="qrow"><div><b>Sispèk pou revize</b><div className="fine">{flags} alèt</div></div><button className="mb r" onClick={() => go('flag')}>Wè yo</button></div>
      <Msg text={st.msg} />
    </Card>
  );
}

// ---------- Jwè, Ledger, Ajisteman ----------
type UserRow = { id: string; name: string; email: string; phone: string | null; balance: number; demo_balance?: number; role: string; suspended: boolean; matches_played: number; matches_won: number };
function Users({ initial, onSend }: { initial: string; onSend: (u: UserRow) => void }) {
  const [q, setQ] = useState(initial);
  const [search, setSearch] = useState(initial);
  const { data, error, load } = useLoad<UserRow[]>('admin_users', { p_q: search, p_page: 0 });
  const suspend = async (u: UserRow) => {
    if (!confirm(u.suspended ? `Reaktive kont ${u.name}?` : `Sispann kont ${u.name}? Li p ap ka jwe ni achte.`)) return;
    try { await rpc('admin_set_suspended', { p_user: u.id, p_suspended: !u.suspended }); } catch (e) { alert((e as Error).message); }
    void load();
  };
  const reset = async (u: UserRow) => {
    const password = prompt(`Nouvo modpas pou ${u.name} (omwen 6 karaktè):`);
    if (!password) return;
    try { await rpc('admin_reset_password', { p_user: u.id, p_password: password }); alert('Modpas la chanje.'); } catch (e) { alert((e as Error).message); }
  };
  const pro = usePros((data ?? []).map(u => u.id));
  const setPro = async (u: UserRow, on: boolean) => {
    const reason = prompt(on ? `Bay ${u.name} 1 mwa badj Jwè pwofesyonèl gratis. Rezon (omwen 5 karaktè):` : `Retire badj Jwè pwofesyonèl ${u.name}. Rezon (omwen 5 karaktè):`);
    if (!reason) return;
    try { await rpc('admin_set_pro', { p_user: u.id, p_on: on, p_reason: reason }); alert(on ? 'Badj la bay pou 1 mwa.' : 'Badj la retire.'); }
    catch (e) { alert((e as Error).message); }
    forgetPros(); void load();
  };
  const clearProfile = async (u: UserRow) => {
    if (!confirm(`Efase foto ak ti mesaj ${u.name}?`)) return;
    try { await rpc('admin_clear_profile', { p_user: u.id }); alert('Foto ak mesaj la efase.'); } catch (e) { alert((e as Error).message); }
  };
  return (
    <Card title="Jwè yo" extra={<form className="afilter" onSubmit={e => { e.preventDefault(); setSearch(q); }}><input placeholder="Non, imèl oswa telefòn" value={q} onChange={e => setQ(e.target.value)} /><button className="mb n">Chèche</button></form>}>
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : !data.length ? <p className="empty">Pa jwenn pèsonn.</p> : (
        <table className="atable">
          <thead><tr><th>Jwè</th><th>Imèl</th><th>Balans</th><th>Demo</th><th>Match</th><th>Genyen</th><th>Wòl</th><th /></tr></thead>
          <tbody>{data.map(u => (
            <tr key={u.id} className={u.suspended ? 'muted' : ''}>
              <td><div className="who sm"><Avatar name={u.name} tone={tone(u.name)} /><div><b>{u.name}</b><PlayerBadges pro={pro.id(u.id)} champ={pro.champId(u.id)} />{u.suspended && <div className="st failed">sispann</div>}</div></div></td>
              <td className="fine">{u.email}</td><td><b>{fmt(u.balance)}</b> tk</td><td className="fine">{fmt(Number(u.demo_balance ?? 0))}</td><td>{u.matches_played}</td><td>{u.matches_won}</td>
              <td>{u.role === 'admin' ? <span className="st review">admin</span> : <span className="fine">jwè</span>}</td>
              <td className="act">
                <button className="mb g" onClick={() => onSend(u)}>Voye token</button>
                <button className={'mb ' + (u.suspended ? 'g' : 'r')} onClick={() => suspend(u)}>{u.suspended ? 'Reaktive' : 'Sispann'}</button>
                <button className="mb n" onClick={() => reset(u)}>Chanje modpas</button>
                <button className="mb n" title="Efase foto ak ti mesaj pwofil la" onClick={() => clearProfile(u)}>Efase foto</button>
                <button className="mb n" title="Bay oswa retire badj Jwè pwofesyonèl la" onClick={() => setPro(u, !pro.id(u.id))}>{pro.id(u.id) ? 'Retire badj' : 'Bay badj'}</button>
                <button className="sq n" title="Kopye ID" aria-label="Kopye ID" onClick={() => navigator.clipboard.writeText(u.id)}><I n="copy" s={15} /></button>
              </td>
            </tr>))}
          </tbody>
        </table>
      )}
    </Card>
  );
}

function Ledger() {
  const [user, setUser] = useState('');
  const [filter, setFilter] = useState('');
  const { data, error } = useLoad<Record<string, unknown>[]>('admin_ledger', { p_user: filter || null, p_page: 0 });
  return (
    <Card title="Ledger" extra={<form className="afilter" onSubmit={e => { e.preventDefault(); setFilter(user.trim()); }}><input placeholder="ID jwè (opsyonèl)" value={user} onChange={e => setUser(e.target.value)} /><button className="mb n">Filtre</button></form>}>
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : <Rows rows={data} />}
    </Card>
  );
}

const REASONS = ['Bonis', 'Konpansasyon', 'Peman manyèl konfime', 'Pri konkou', 'Korije yon erè'];
const AMOUNTS = [50, 100, 500, 1000, 5000];

/** Send tokens by hand to any player (real or demo), or take real tokens back. Every action is in the ledger and the audit log. */
function Adjust({ preset }: { preset: UserRow | null }) {
  const [q, setQ] = useState('');
  const [search, setSearch] = useState('');
  const [found, setFound] = useState<UserRow[] | null>(null);
  const [user, setUser] = useState<UserRow | null>(preset);
  const [mode, setMode] = useState<'send' | 'take'>('send');
  const [wallet, setWallet] = useState<'real' | 'demo'>('real');
  const [amount, setAmount] = useState('');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null);

  useEffect(() => {
    if (!search) { setFound(null); return; }
    let on = true;
    rpc<UserRow[]>('admin_users', { p_q: search, p_page: 0 }).then(r => on && setFound(r ?? [])).catch(e => on && setMsg({ ok: false, text: (e as Error).message }));
    return () => { on = false; };
  }, [search]);
  const refreshUser = async (id: string, name: string) => {
    const r = await rpc<UserRow[]>('admin_users', { p_q: name, p_page: 0 }).catch(() => null);
    const u = r?.find(x => x.id === id); if (u) setUser(u);
  };

  const n = Math.floor(Number(amount) || 0);
  const w = mode === 'take' ? 'real' : wallet;
  const unit = w === 'demo' ? 'token demo' : 'token';
  const ok = !!user && n >= 1 && n <= 1_000_000 && reason.trim().length >= 5 && !busy;
  const submit = async () => {
    if (!user) return;
    const what = mode === 'send' ? `Voye ${fmt(n)} ${unit} bay ${user.name}?` : `Retire ${fmt(n)} token nan kont ${user.name}?`;
    if (!confirm(`${what}\nRezon: ${reason.trim()}`)) return;
    setBusy(true); setMsg(null);
    try {
      const bal = mode === 'send'
        ? await rpc<number>('admin_send_tokens', { p_user: user.id, p_amount: n, p_wallet: w, p_reason: reason.trim() })
        : await rpc<number>('admin_adjust', { p_user: user.id, p_delta: -n, p_reason: reason.trim() });
      setMsg({ ok: true, text: `${mode === 'send' ? 'Voye' : 'Retire'}: ${fmt(n)} ${unit}. Nouvo balans ${w === 'demo' ? 'demo' : 'reyèl'} ${user.name}: ${fmt(Number(bal))}.` });
      setAmount(''); setReason('');
      void refreshUser(user.id, user.name);
    } catch (e) { setMsg({ ok: false, text: (e as Error).message }); }
    finally { setBusy(false); }
  };

  return (
    <Card title="Voye token bay yon jwè" className="narrow">
      <p className="fine">Chak voye oswa retire ale nan ledger a ak nan odit la, ak non ou. Rezon an obligatwa.</p>
      {!user ? (
        <>
          <form className="afilter" onSubmit={e => { e.preventDefault(); setSearch(q.trim()); }}>
            <input placeholder="Chèche jwè: non, imèl oswa telefòn" value={q} onChange={e => setQ(e.target.value)} autoFocus />
            <button className="mb n">Chèche</button>
          </form>
          {found && (!found.length ? <p className="empty">Pa jwenn pèsonn.</p> : (
            <div className="pick-list">
              {found.slice(0, 8).map(u => (
                <button key={u.id} className="pick-row" onClick={() => { setUser(u); setMsg(null); }}>
                  <Avatar name={u.name} tone={tone(u.name)} />
                  <span className="grow"><b>{u.name}</b><span className="fine"> {u.email}</span></span>
                  <span className="fine">{fmt(u.balance)} tk · {fmt(Number(u.demo_balance ?? 0))} demo</span>
                </button>
              ))}
            </div>
          ))}
        </>
      ) : (
        <>
          <div className="pick-row sel">
            <Avatar name={user.name} tone={tone(user.name)} />
            <span className="grow"><b>{user.name}</b>{user.suspended && <span className="st failed"> sispann</span>}<div className="fine">{user.email}</div></span>
            <span className="right"><b>{fmt(user.balance)}</b> <span className="fine">reyèl</span><div className="fine">{fmt(Number(user.demo_balance ?? 0))} demo</div></span>
            <button className="sq n" aria-label="Chwazi yon lòt jwè" title="Chwazi yon lòt jwè" onClick={() => { setUser(null); setMsg(null); }}><I n="x" s={16} /></button>
          </div>
          <div className="aseg" role="group" aria-label="Aksyon">
            <button aria-pressed={mode === 'send'} onClick={() => setMode('send')}>Voye token</button>
            <button aria-pressed={mode === 'take'} onClick={() => setMode('take')}>Retire token</button>
          </div>
          {mode === 'send' ? (
            <div className="aseg" role="group" aria-label="Ki token">
              <button aria-pressed={wallet === 'real'} onClick={() => setWallet('real')}>Token reyèl</button>
              <button aria-pressed={wallet === 'demo'} onClick={() => setWallet('demo')}>Token demo</button>
            </div>
          ) : <p className="fine">Retire se sèlman sou token reyèl yo. Jwè a pa ka tonbe anba 0.</p>}
          <label className="afield">Kantite ({unit})
            <input type="number" inputMode="numeric" min={1} max={1000000} value={amount} onChange={e => setAmount(e.target.value)} placeholder="Egz: 500" />
          </label>
          <div className="achips">{AMOUNTS.map(a => <button key={a} className={'mb ' + (n === a ? 'g' : 'n')} onClick={() => setAmount(String(a))}>{fmt(a)}</button>)}</div>
          <label className="afield">Rezon
            <input value={reason} maxLength={200} onChange={e => setReason(e.target.value)} placeholder="Egz: Bonis lansman" />
          </label>
          <div className="achips">{REASONS.map(r => <button key={r} className="mb n" onClick={() => setReason(r)}>{r}</button>)}</div>
          <button className={'mb big ' + (mode === 'send' ? 'g' : 'r')} disabled={!ok} onClick={submit}>
            {busy ? 'Tann…' : mode === 'send' ? `Voye ${n ? fmt(n) : ''} ${unit} bay ${user.name}` : `Retire ${n ? fmt(n) : ''} token nan kont ${user.name}`}
          </button>
        </>
      )}
      {msg && <p className={'amsg' + (msg.ok ? '' : ' err')} role="status">{msg.text}</p>}
    </Card>
  );
}

// ---------- Pakè, Paramèt ----------
type SettingKind = 'bool' | 'int' | 'num' | 'text';
interface SettingMeta { label: string; kind: SettingKind; unit?: string; min?: number; max?: number; note?: string; ping?: 'bazik-pay' | 'bazik-withdraw' }
const SETTINGS: [string, [string, SettingMeta][]][] = [
  ['Vant token ak peman', [
    ['sales_open', { label: 'Vant token louvri', kind: 'bool', note: 'Pakè yo dwe gen yon pri (Pakè ak pri).' }],
    ['bazik_payments', { label: 'MonCash otomatik (Bazik)', kind: 'bool', ping: 'bazik-pay', note: 'Edge Functions ak sekrè Bazik yo dwe la.' }],
    ['buy_htg_per_token', { label: 'Pri 1 token (lòt kantite)', kind: 'num', unit: 'HTG', min: 0, max: 1000, note: 'Pou jwè a ka mete kantite token li vle. 0 = pakè sèlman.' }],
    ['buy_min_tokens', { label: 'Minimòm token pou yon acha', kind: 'int', unit: 'token', min: 1, max: 10_000_000 }],
    ['buy_max_tokens', { label: 'Maksimòm token pou yon acha', kind: 'int', unit: 'token', min: 1, max: 10_000_000 }],
    ['badge_pro_price_htg', { label: 'Pri badj Jwè pwofesyonèl', kind: 'int', unit: 'HTG', min: 0, max: 75_000, note: 'Pri pou 1 mwa. Peye ak MonCash otomatik (Bazik). 0 = badj la pa an vant.' }],
    ['badge_pro_days', { label: 'Konbyen jou yon peman badj bay', kind: 'int', unit: 'jou', min: 1, max: 366 }],
    ['demo_daily_games', { label: 'Pati demo ak moun pa jou (san badj)', kind: 'int', unit: 'pati', min: 0, max: 1000, note: '0 = pa gen limit. Jwè pwofesyonèl yo pa gen limit.' }],
    ['bot_daily_games', { label: 'Pati ak bot pa jou (san badj)', kind: 'int', unit: 'pati', min: 0, max: 1000, note: '0 = pa gen limit. Jwè pwofesyonèl yo pa gen limit.' }],
    ['bot_seconds', { label: 'Tan bot la reflechi', kind: 'int', unit: 'segonn', min: 0, max: 10 }],
    ['moncash_number', { label: 'Nimewo machann MonCash', kind: 'text', note: 'Pou peman manyèl.' }],
    ['natcash_number', { label: 'Nimewo machann NatCash', kind: 'text', note: 'Pou peman manyèl.' }],
  ]],
  ['Retrè', [
    ['withdrawals_open', { label: 'Retrè louvri', kind: 'bool', ping: 'bazik-withdraw', note: 'Bezwen yon to HTG pi gran pase 0.' }],
    ['token_htg_rate', { label: 'HTG pou 1 token', kind: 'num', unit: 'HTG', min: 0, max: 1000 }],
    ['withdraw_min_tokens', { label: 'Minimòm pou yon retrè', kind: 'int', unit: 'token', min: 1, max: 10_000_000 }],
    ['withdraw_max_tokens', { label: 'Maksimòm pou yon retrè', kind: 'int', unit: 'token', min: 1, max: 10_000_000 }],
    ['withdraw_fee_percent', { label: 'Frè retrè', kind: 'num', unit: '%', min: 0, max: 50 }],
    ['withdraw_auto_daily_htg', { label: 'Retrè otomatik jiska (24 è)', kind: 'int', unit: 'HTG', min: 0, max: 1_000_000, note: '0 = admin apwouve tout retrè.' }],
  ]],
  ['Jwèt', [
    ['rake_percent', { label: 'Komisyon sou chak pòt', kind: 'int', unit: '%', min: 0, max: 50, note: 'Aplike sou match ki kòmanse apre chanjman an.' }],
    ['min_stake', { label: 'Miz minimòm', kind: 'int', unit: 'token', min: 1, max: 10_000_000 }],
    ['max_stake', { label: 'Miz maksimòm', kind: 'int', unit: 'token', min: 1, max: 1_000_000_000 }],
    ['turn_seconds', { label: 'Tan pou chak tou', kind: 'int', unit: 'segonn', min: 15, max: 120, note: 'Pou nouvo tab yo.' }],
    ['reveal_seconds', { label: 'Tan pou montre men yo', kind: 'int', unit: 'segonn', min: 2, max: 30, note: 'Pou nouvo tab yo.' }],
    ['two_player_draw', { label: '2 jwè: pran nan pil la', kind: 'bool', note: 'Pou nouvo tab yo.' }],
  ]],
  ['Enskripsyon', [
    ['signup_webhook_url', { label: 'Webhook nouvo kont', kind: 'text', note: 'Lè yon moun kreye kont, nou voye non, imèl ak nimewo telefòn li sou lyen sa a (https). Kite l vid pou fèmen l.' }],
  ]],
  ['Sekirite ak tès', [
    ['admin_require_mfa', { label: 'Admin bezwen kòd 2 etap', kind: 'bool', note: 'Kite l aktive.' }],
    ['demo_mode', { label: 'Mòd demo (ansyen)', kind: 'bool', note: 'Pa sèvi ankò: token demo yo toujou nan bous demo apa a. Kite l fèmen.' }],
    ['demo_bonus', { label: 'Token demo pou chak jwè', kind: 'int', unit: 'token demo', min: 0, max: 1_000_000, note: 'Chak nouvo kont resevwa yo. Jwè ka rechaje jiska kantite sa a yon fwa chak èdtan. 0 = pa gen token demo.' }],
  ]],
];
const META: Record<string, SettingMeta> = Object.fromEntries(SETTINGS.flatMap(([, rows]) => rows));

/** "5%", " 10 ", "2,5", "1 000" -> number, or null. */
const toNum = (raw: string) => {
  const v = raw.toLowerCase().replace(/[\s%  ]|htg|token|tk|segonn/g, '').replace(',', '.');
  return /^-?\d+(\.\d+)?$/.test(v) ? Number(v) : null;
};
function check(k: string, raw: string): { value?: unknown; error?: string } {
  const m = META[k];
  if (!m) return { value: raw === 'true' ? true : raw === 'false' ? false : toNum(raw) ?? raw };
  if (m.kind === 'bool') return { value: raw === 'true' };
  if (m.kind === 'text') return { value: raw.trim() };
  const n = toNum(raw);
  if (n == null) return { error: 'Mete yon nonb sèlman (egz: 5).' };
  if (m.kind === 'int' && !Number.isInteger(n)) return { error: 'Mete yon nonb antye, san vigil.' };
  if ((m.min != null && n < m.min) || (m.max != null && n > m.max)) return { error: `Nonb lan dwe ant ${fmt(m.min ?? 0)} ak ${fmt(m.max ?? 0)}.` };
  return { value: n };
}

/** Settings read and written from the admin screen. Every save is applied by the server at once. */
function useSettings() {
  const { data, error, load } = useLoad<{ key: string; value: unknown; updated_at?: string }[]>('admin_settings');
  const [busy, setBusy] = useState('');
  const [msg, setMsg] = useState('');
  const raw = (k: string) => { const v = data?.find(s => s.key === k)?.value; return v == null ? '' : typeof v === 'string' ? v : JSON.stringify(v); };
  useEffect(() => { if (!msg) return; const t = setTimeout(() => setMsg(''), 5000); return () => clearTimeout(t); }, [msg]);
  const on = (k: string) => { const v = data?.find(s => s.key === k)?.value; return v === true || v === 'true'; };
  const save = async (k: string, input: string): Promise<string | null> => {
    const c = check(k, input);
    if (c.error) return c.error;
    const m = META[k];
    if (m?.ping && c.value === true) {
      const problem = await pingBazik(m.ping);
      if (problem) return `Pa ka louvri l: ${problem}`;
    }
    setBusy(k); setMsg('');
    try {
      await rpc('admin_set_setting', { p_key: k, p_value: c.value });
      await load();
      setMsg(`✓ ${m?.label ?? k}: anrejistre. Sa aplike touswit.`);
      return null;
    } catch (e) { return (e as Error).message; } finally { setBusy(''); }
  };
  return { data, error, load, busy, msg, setMsg, raw, on, save };
}
type SettingsApi = ReturnType<typeof useSettings>;

function ToggleRow({ st, k }: { st: SettingsApi; k: string }) {
  const m = META[k]!;
  const [err, setErr] = useState('');
  const flip = async () => {
    setErr('');
    const next = !st.on(k);
    if (next && m.ping && !confirm(`Louvri "${m.label}"? Asire w ou teste Bazik nan sandbox anvan.`)) return;
    const e = await st.save(k, String(next));
    if (e) setErr(e);
  };
  return (
    <div className="qrow">
      <div><b>{m.label}</b><div className="fine mono">{k}</div>{m.note && <div className="fine">{m.note}</div>}{err && <div className="err">{err}</div>}</div>
      <button className={'tg' + (st.on(k) ? ' on' : '')} role="switch" aria-checked={st.on(k)} aria-label={m.label} disabled={!st.data || st.busy === k} onClick={flip} />
    </div>
  );
}

function ValueRow({ st, k }: { st: SettingsApi; k: string }) {
  const m = META[k] ?? { label: k, kind: 'text' as const };
  const current = st.raw(k);
  const [val, setVal] = useState(current);
  const [err, setErr] = useState('');
  useEffect(() => { setVal(current); }, [current]);
  const submit = async () => { setErr(''); const e = await st.save(k, val); if (e) setErr(e); };
  return (
    <div className="qrow">
      <div className="grow"><b>{m.label}</b><div className="fine mono">{k}</div>{m.note && <div className="fine">{m.note}</div>}{err && <div className="err">{err}</div>}</div>
      <form className="valbox" onSubmit={e => { e.preventDefault(); void submit(); }}>
        <input className="ainput" inputMode={m.kind === 'text' ? 'text' : 'decimal'} value={val} onChange={e => { setVal(e.target.value); setErr(''); }} aria-label={m.label} />
        {m.unit && <span className="unit">{m.unit}</span>}
        <button className="mb g" disabled={val === current || st.busy === k}>{st.busy === k ? '…' : 'Anrejistre'}</button>
      </form>
    </div>
  );
}

type Pack = { id: number; tokens: number; price_htg: number | null; active: boolean };
function Packs() {
  const { data, error, load } = useLoad<Pack[]>('admin_packs');
  const st = useSettings();
  const [msg, setMsg] = useState('');
  const save = async (p: Pack, price: string, active: boolean) => {
    setMsg('');
    const n = price.trim() ? toNum(price) : null;
    if (price.trim() && (n == null || n <= 0)) return setMsg('Pri a dwe yon nonb pi gran pase 0.');
    try { await rpc('admin_set_pack', { p_id: p.id, p_price: n, p_active: active }); setMsg(`✓ Pakè ${fmt(p.tokens)} token anrejistre. Jwè yo wè l touswit.`); void load(); }
    catch (e) { setMsg((e as Error).message); }
  };
  const forSale = data?.filter(p => p.active && p.price_htg).length ?? 0;
  const customOn = Number(st.raw('buy_htg_per_token') || 0) > 0;
  const warn = st.data && st.on('sales_open') && data && !forSale && !customOn ? 'Vant lan louvri men okenn pakè aktif pa gen pri, epi "Pri 1 token" se 0: jwè yo pa ka achte anyen.'
    : st.data && st.on('sales_open') && !st.on('bazik_payments') && !st.raw('moncash_number').replace(/"/g, '') ? 'Pa gen nimewo machann MonCash: jwè yo p ap konn ki kote pou voye kòb la. Mete l nan Paramèt.' : '';
  return (
    <div className="stack-a">
      <Card title="Vant token" className="narrow">
        <ToggleRow st={st} k="sales_open" />
        <ToggleRow st={st} k="bazik_payments" />
        {st.data?.some(x => x.key === 'buy_htg_per_token') && <ValueRow st={st} k="buy_htg_per_token" />}
        {st.data?.some(x => x.key === 'badge_pro_price_htg') && <ValueRow st={st} k="badge_pro_price_htg" />}
        {warn && <p className="amsg warn">{warn}</p>}
        <Msg text={st.msg} />
      </Card>
      <Card title="Pakè ak pri" className="narrow">
        <p className="fine">Mete pri an HTG pou chak pakè. Yon pakè san pri oswa ki pa aktif pa parèt pou vann.</p>
        <Msg text={msg} />
        {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : (
          <table className="atable">
            <thead><tr><th>Token</th><th>Pri HTG</th><th>Aktif</th><th /></tr></thead>
            <tbody>{data.map(p => <PackRow key={p.id + ':' + p.price_htg + ':' + p.active} p={p} onSave={save} />)}</tbody>
          </table>
        )}
      </Card>
    </div>
  );
}
function PackRow({ p, onSave }: { p: Pack; onSave: (p: Pack, price: string, active: boolean) => void }) {
  const [price, setPrice] = useState(p.price_htg ? String(p.price_htg) : '');
  const [active, setActive] = useState(p.active);
  const changed = price !== (p.price_htg ? String(p.price_htg) : '') || active !== p.active;
  return (
    <tr><td><b>{fmt(p.tokens)}</b> token</td><td><input className="ainput" inputMode="decimal" value={price} onChange={e => setPrice(e.target.value)} placeholder="—" /></td>
      <td><button className={'tg' + (active ? ' on' : '')} role="switch" aria-checked={active} aria-label="Aktif" onClick={() => setActive(!active)} /></td>
      <td className="act"><button className="mb g" disabled={!changed} onClick={() => onSave(p, price, active)}>Anrejistre</button></td></tr>
  );
}

function Settings() {
  const st = useSettings();
  if (st.error) return <ErrorBox message={st.error} retry={st.load} />;
  if (!st.data) return <Spinner />;
  const known = new Set(Object.keys(META));
  const others = st.data.filter(s => !known.has(s.key));
  const missing = Object.keys(META).filter(k => !st.data!.some(s => s.key === k));
  return (
    <div className="stack-a">
      <div className="msg-sticky"><Msg text={st.msg} /></div>
      {missing.length > 0 && <p className="amsg warn">Kèk paramèt poko egziste nan baz done a ({missing.join(', ')}). Kouri patch-02 ak patch-04 nan SQL Editor.</p>}
      <div className="set-grid">
        {SETTINGS.map(([title, rows]) => (
          <Card key={title} title={title}>
            {rows.filter(([k]) => st.data!.some(s => s.key === k)).map(([k, m]) => m.kind === 'bool' ? <ToggleRow key={k} st={st} k={k} /> : <ValueRow key={k} st={st} k={k} />)}
          </Card>
        ))}
        {others.length > 0 && <Card title="Lòt">{others.map(s => <ValueRow key={s.key} st={st} k={s.key} />)}</Card>}
      </div>
    </div>
  );
}

// ---------- Tab, Sispèk, Odit ----------
const LiveTables = ({ bump }: { bump: () => void }) => <LiveCard bump={bump} />;
const Flags = ({ bump }: { bump: () => void }) => <FlagsCard bump={bump} full />;

function JsonList({ fn, args }: { fn: string; args?: Record<string, unknown> }) {
  const { data, error, load } = useLoad<Record<string, unknown>[]>(fn, args);
  return (
    <Card title="Dènye aksyon yo" extra={<button className="sq n" onClick={load} aria-label="Rafrechi"><I n="refresh" s={16} /></button>}>
      {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : <Rows rows={data} />}
    </Card>
  );
}

function Rows({ rows }: { rows: Record<string, unknown>[] }) {
  if (!rows.length) return <p className="empty">Anyen pou kounye a.</p>;
  const cols = Object.keys(rows[0]!);
  const show = (c: string, v: unknown) => {
    if (v == null) return '';
    if (typeof v === 'object') return JSON.stringify(v);
    if (c.endsWith('_at') && typeof v === 'string') return new Date(v).toLocaleString('fr-HT', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
    return String(v);
  };
  return (
    <div className="scroll-x">
      <table className="atable dense">
        <thead><tr>{cols.map(c => <th key={c}>{c}</th>)}</tr></thead>
        <tbody>{rows.map((r, i) => (
          <tr key={i}>{cols.map(c => <td key={c} className={c === 'delta' ? (Number(r[c]) < 0 ? 'neg' : 'pos') : c.endsWith('id') ? 'mono' : ''}>{show(c, r[c])}</td>)}</tr>
        ))}</tbody>
      </table>
    </div>
  );
}

// ---------- championships (patch-17) ----------
function AdminChampionships() {
  const { data, error, load } = useLoad<ChampRow[]>('champ_list');
  const [name, setName] = useState('');
  const [size, setSize] = useState<8 | 16>(8);
  const [entry, setEntry] = useState('100');
  const [mode, setMode] = useState<'pwen' | 'pati'>('pwen');
  const [target, setTarget] = useState('100');
  const [noshow, setNoshow] = useState('10');
  const [rake, setRake] = useState('10');
  const [closes, setCloses] = useState('');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null);
  useEffect(() => {
    const ch = supabase.channel('admin-champs')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'championships' }, () => { void load(); }).subscribe();
    return () => { void supabase.removeChannel(ch); };
  }, [load]);

  const e = Math.floor(Number(entry) || 0);
  const tg = Math.floor(Number(target) || 0);
  const ns = Math.floor(Number(noshow) || 0);
  const rk = Number(rake.replace(',', '.'));
  const prev = champPrizes(size, e, Number.isFinite(rk) ? rk : 0);
  const targetOk = mode === 'pwen' ? tg >= 5 && tg <= 200 : tg >= 1 && tg <= 15;
  const ok = name.trim().length >= 3 && e >= 1 && targetOk && ns >= 1 && ns <= 240 && rk >= 0 && rk <= 50 && !busy;

  const create = async () => {
    if (!confirm(`Kreye "${name.trim()}"?\n${size} jwè · antre ${fmt(e)} token · ${goal(mode, tg)}\nGanyan: ${fmt(prev.first)} · 2èm: ${fmt(prev.second)} · Platfòm: ${fmt(prev.rake)}`)) return;
    setBusy(true); setMsg(null);
    try {
      await rpc('champ_create', { p_name: name.trim(), p_size: size, p_entry: e, p_mode: mode, p_target: tg, p_noshow_minutes: ns,
        p_rake_percent: rk, p_reg_closes_at: closes ? new Date(closes).toISOString() : null });
      setMsg({ ok: true, text: `✓ "${name.trim()}" kreye. Jwè yo ka enskri kounye a nan paj Chanpyona a.` });
      setName(''); setCloses(''); void load();
    } catch (err) { setMsg({ ok: false, text: (err as Error).message }); }
    finally { setBusy(false); }
  };
  const start = async (c: ChampRow) => {
    if (!confirm(`Lanse "${c.name}"? App la ap tire pè yo osaza epi louvri ${c.size / 2} tab. Jwè yo gen ${c.noshow_minutes} minit pou parèt.`)) return;
    try { await rpc('champ_start', { p_champ: c.id }); setMsg({ ok: true, text: `✓ "${c.name}" lanse. Tab premye tou a louvri.` }); void load(); }
    catch (err) { setMsg({ ok: false, text: (err as Error).message }); }
  };
  const cancel = async (c: ChampRow) => {
    const why = prompt(`Anile "${c.name}"? Tout ${c.players} jwè ap jwenn ${fmt(c.entry)} token yo tounen.\nRezon (opsyonèl):`, c.status === 'open' ? 'Pa ranpli' : '');
    if (why === null) return;
    try { const n = await rpc<number>('champ_cancel', { p_champ: c.id, p_reason: why }); setMsg({ ok: true, text: `✓ "${c.name}" anile. ${n} jwè ranbouse.` }); void load(); }
    catch (err) { setMsg({ ok: false, text: (err as Error).message }); }
  };

  return (
    <div className="stack-a">
      <Card title="Nouvo chanpyona" className="narrow">
        <p className="fine">Jwè yo peye antre a ak token reyèl lè yo enskri. Si chanpyona a pa ranpli, ou anile l epi tout moun ranbouse.</p>
        <label className="afield">Non chanpyona a
          <input value={name} maxLength={60} onChange={ev => setName(ev.target.value)} placeholder="Egz: Chanpyona Nwèl" />
        </label>
        <div className="aseg" role="group" aria-label="Kantite jwè">
          <button aria-pressed={size === 8} onClick={() => setSize(8)}>8 jwè (3 tou)</button>
          <button aria-pressed={size === 16} onClick={() => setSize(16)}>16 jwè (4 tou)</button>
        </div>
        <label className="afield">Antre pou chak jwè (token reyèl)
          <input type="number" inputMode="numeric" min={1} value={entry} onChange={ev => setEntry(ev.target.value)} />
        </label>
        <div className="aseg" role="group" aria-label="Fason pou genyen yon match">
          <button aria-pressed={mode === 'pwen'} onClick={() => { setMode('pwen'); if (tg < 5) setTarget('100'); }}>Pwen</button>
          <button aria-pressed={mode === 'pati'} onClick={() => { setMode('pati'); if (tg > 15) setTarget('3'); }}>Pati</button>
        </div>
        <label className="afield">{mode === 'pwen' ? 'Pwen pou genyen yon match (5 a 200)' : 'Kantite pati (1 a 15)'}
          <input type="number" inputMode="numeric" value={target} onChange={ev => setTarget(ev.target.value)} />
        </label>
        <label className="afield">Tan pou jwè a parèt sou tab li (minit). Apre sa li diskalifye.
          <input type="number" inputMode="numeric" min={1} max={240} value={noshow} onChange={ev => setNoshow(ev.target.value)} />
        </label>
        <label className="afield">Pousantaj platfòm lan sou pòt la (%)
          <input inputMode="decimal" value={rake} onChange={ev => setRake(ev.target.value)} />
        </label>
        <label className="afield">Dènye dat pou enskri (opsyonèl). Si l pa ranpli rive lè sa a, tout moun ranbouse otomatikman.
          <input type="datetime-local" value={closes} onChange={ev => setCloses(ev.target.value)} />
        </label>
        <div className="champ-prev">
          <span>Pòt: <b>{fmt(prev.pot)}</b></span>
          <span>Ganyan: <b className="pos">{fmt(prev.first)}</b></span>
          <span>2èm: <b>{fmt(prev.second)}</b></span>
          <span>Platfòm: <b>{fmt(prev.rake)}</b></span>
        </div>
        <button className="mb big g" disabled={!ok} onClick={create}>{busy ? 'Tann…' : 'Kreye chanpyona a'}</button>
        {msg && <p className={'amsg' + (msg.ok ? '' : ' err')} role="status">{msg.text}</p>}
      </Card>
      <Card title="Chanpyona yo" extra={<button className="sq n" onClick={load} aria-label="Rafrechi"><I n="refresh" s={16} /></button>}>
        {error ? <ErrorBox message={error} /> : !data ? <Spinner /> : !data.length ? <p className="empty">Poko gen chanpyona.</p> : (
          <table className="atable">
            <thead><tr><th>Chanpyona</th><th>Jwè</th><th>Antre</th><th>Pòt</th><th>Platfòm</th><th>Eta</th><th /></tr></thead>
            <tbody>{data.map(c => (
              <tr key={c.id}>
                <td><b>{c.name}</b><div className="fine">{goal(c.mode, c.target)} · {c.noshow_minutes} min pou parèt{c.reg_closes_at ? ` · enskri jiska ${new Date(c.reg_closes_at).toLocaleString('fr-HT', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}` : ''}</div></td>
                <td><b>{c.players}/{c.size}</b></td>
                <td>{fmt(c.entry)}</td>
                <td><b>{fmt(c.status === 'open' ? c.pot : c.size * c.entry)}</b></td>
                <td>{c.status === 'cancelled' ? '—' : <>{fmt(c.rake)} <span className="fine">({c.rake_percent}%)</span></>}</td>
                <td><span className={'st ' + (c.status === 'open' ? 'pending' : c.status === 'running' ? 'sending' : c.status === 'finished' ? 'sent' : 'failed')}>{CHAMP_STATUS[c.status]}</span>
                  {c.status === 'running' && <div className="fine">Tou {c.current_round}/{c.rounds}</div>}
                  {c.winner_name && <div className="fine">🏆 {c.winner_name}</div>}</td>
                <td className="act">
                  <Link className="mb n" to={`/chanpyona/${c.id}`}>Wè</Link>
                  {c.status === 'open' && <button className="mb g" disabled={c.players < c.size} title={c.players < c.size ? 'Tout plas yo dwe plen' : ''} onClick={() => start(c)}>Start</button>}
                  {(c.status === 'open' || c.status === 'running') && <button className="mb r" onClick={() => cancel(c)}>Anile</button>}
                </td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </Card>
    </div>
  );
}
