import { useRef, useState } from 'react';
import { Avatar } from '../components/ui';
import { avatarUrl, removeAvatar, uploadAvatar } from '../lib/avatar';
import { Link } from 'react-router-dom';
import { ErrorBox, Page, Spinner, TitleBar } from '../components/ui';
import { useSession } from '../lib/session';
import { rpc } from '../lib/api';
import { fmt, signed, shortDate } from '../lib/format';
import { ChampionBadge, ProBadge, isChampion, isPro, proEndText, useShop } from '../lib/pro';

export default function Stats() {
  const { profile, logout, refresh } = useSession();
  if (!profile) return <Page nav><Spinner /></Page>;
  const rate = profile.matches_played ? Math.round((100 * profile.matches_won) / profile.matches_played) : 0;
  const net = Number(profile.tokens_won) - Number(profile.tokens_staked);
  return (
    <Page nav className="v3-profile">
      <TitleBar title="Pwofil mwen" />
      <ProfileCard />
      <h2 className="h2">Estatistik mwen</h2>
      <section className="ring-card ring3">
        <div className="ring" role="progressbar" aria-label="Match ou genyen" aria-valuenow={rate} aria-valuemin={0} aria-valuemax={100}
          style={{ ['--p' as string]: rate }}>
          <div className="ring-in"><div className="ring-v">{rate}%</div><div className="sub">genyen</div></div>
        </div>
        <div className="ring-stats">
          <div><b>{fmt(profile.matches_played)}</b><span>Match jwe</span></div>
          <div><b className="green">{fmt(profile.matches_won)}</b><span>Match genyen</span></div>
          <div><b className="gold">{fmt(profile.kabes_count)}</b><span>Fwa 2 kabès</span></div>
          <div><b className={net >= 0 ? 'green' : 'red'}>{signed(net)}</b><span>Token net</span></div>
        </div>
      </section>
      <Link className="btn v3 big3" to="/top10">Gade ran mwen nan platfòm la</Link>
      <Limits onSaved={refresh} current={profile.daily_stake_limit} until={profile.self_excluded_until} />
      {profile.role === 'admin' && <Link className="btn v3 ghost big3" to="/admin">Panèl admin</Link>}
      <button className="btn v3 ghost big3" onClick={() => void logout()}>Dekonekte</button>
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

const MONTHS = ['janvye', 'fevriye', 'mas', 'avril', 'me', 'jen', 'jiyè', 'out', 'septanm', 'oktòb', 'novanm', 'desanm'];
const since = (iso?: string) => { if (!iso) return ''; const d = new Date(iso); return `${MONTHS[d.getMonth()]} ${d.getFullYear()}`; };

/** Photo, name, city, bio and phone. Every field is checked again by profile_update() on the server. */
function ProfileCard() {
  const { profile, session, refresh } = useSession();
  const p = profile!;
  const file = useRef<HTMLInputElement>(null);
  const [editing, setEditing] = useState(false);
  const [f, setF] = useState({ name: p.name, city: p.city ?? '', bio: p.bio ?? '', phone: p.phone ?? '' });
  const [busy, setBusy] = useState<'' | 'photo' | 'save'>('');
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const nameLocked = !!p.name_changed_at && Date.now() - new Date(p.name_changed_at).getTime() < 30 * 86_400_000;
  const unlockDay = p.name_changed_at ? new Date(new Date(p.name_changed_at).getTime() + 30 * 86_400_000).toLocaleDateString('fr-HT') : '';

  const pick = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const chosen = e.target.files?.[0]; e.target.value = '';
    if (!chosen || !session) return;
    setBusy('photo'); setMsg(null);
    try { await uploadAvatar(session.user.id, chosen, p.avatar_path ?? null); await refresh(); setMsg({ ok: true, text: 'Foto a chanje.' }); }
    catch (err) { setMsg({ ok: false, text: (err as Error).message }); }
    finally { setBusy(''); }
  };
  const dropPhoto = async () => {
    setBusy('photo'); setMsg(null);
    try { await removeAvatar(p.avatar_path ?? null); await refresh(); setMsg({ ok: true, text: 'Foto a retire.' }); }
    catch (err) { setMsg({ ok: false, text: (err as Error).message }); }
    finally { setBusy(''); }
  };
  const save = async () => {
    setBusy('save'); setMsg(null);
    try {
      await rpc('profile_update', { p_name: f.name.trim(), p_city: f.city, p_bio: f.bio, p_phone: f.phone });
      await refresh(); setEditing(false); setMsg({ ok: true, text: 'Pwofil ou anrejistre.' });
    } catch (err) { setMsg({ ok: false, text: (err as Error).message }); }
    finally { setBusy(''); }
  };
  const toggleOnline = async (show: boolean) => {
    setBusy('save'); setMsg(null);
    try { await rpc('profile_set_show_online', { p_show: show }); await refresh(); }
    catch (err) { setMsg({ ok: false, text: (err as Error).message }); }
    finally { setBusy(''); }
  };
  const startEdit = () => { setF({ name: p.name, city: p.city ?? '', bio: p.bio ?? '', phone: p.phone ?? '' }); setMsg(null); setEditing(true); };

  return (
    <section className="profile-card">
      <div className="profile-head">
        <button className="avatar-edit" onClick={() => file.current?.click()} disabled={busy === 'photo'} aria-label="Chanje foto pwofil">
          <Avatar name={p.name} tone="green" src={avatarUrl(p.avatar_path)} />
          <span className="cam" aria-hidden>{busy === 'photo' ? '…' : <svg viewBox="0 0 24 24"><path d="M4 8h3l2-3h6l2 3h3v11H4z" /><circle cx="12" cy="13" r="3.5" /></svg>}</span>
        </button>
        <input ref={file} type="file" accept="image/jpeg,image/png,image/webp" hidden onChange={pick} />
        <div className="grow">
          <div className="profile-name">{p.name} {isChampion(p) && <ChampionBadge />} {isPro(p) && <ProBadge />}</div>
          {isChampion(p) && <div className="champ-line">🏆 Chanpyon jiska {shortDate(p.champion_until!)}{(p.champion_wins ?? 0) > 1 ? ` · ${p.champion_wins} tit` : ''}</div>}
          <div className="sub">{[p.city, p.created_at && `Manm depi ${since(p.created_at)}`].filter(Boolean).join(' · ')}</div>
          {p.bio && <p className="profile-bio">{p.bio}</p>}
        </div>
      </div>
      <div className="row-gap wrap">
        <button className="btn pill outline small" onClick={() => file.current?.click()} disabled={busy === 'photo'}>{p.avatar_path ? 'Chanje foto' : 'Mete yon foto'}</button>
        {p.avatar_path && <button className="link-btn" onClick={dropPhoto} disabled={busy === 'photo'}>Retire foto a</button>}
        {!editing && <button className="btn pill primary small" onClick={startEdit}>Modifye pwofil</button>}
      </div>
      <ProOffer />
      <label className="check">
        <input type="checkbox" checked={p.show_online !== false} disabled={busy !== ''} onChange={e => void toggleOnline(e.target.checked)} />
        <span>Lòt jwè ka wè lè m online epi envite m sou tab yo <span className="sub">(zanmi w toujou wè w)</span></span>
      </label>
      {editing && (
        <div className="stack-10">
          <label className="field">Non itilizatè
            <input value={f.name} maxLength={16} disabled={nameLocked} onChange={e => setF({ ...f, name: e.target.value })} autoComplete="nickname" />
          </label>
          <p className="sub">{nameLocked ? `Ou ka chanje non w ankò apati ${unlockDay}.` : '3 a 16 lèt oswa chif. Ou ka chanje l yon fwa chak 30 jou.'}</p>
          <label className="field">Vil / zòn
            <input value={f.city} maxLength={40} placeholder="Egz: Pòtoprens" onChange={e => setF({ ...f, city: e.target.value })} autoComplete="address-level2" />
          </label>
          <label className="field">Ti mesaj sou ou
            <textarea value={f.bio} maxLength={120} rows={2} placeholder="Egz: Mwen renmen tize 4 jwè" onChange={e => setF({ ...f, bio: e.target.value })} />
          </label>
          <div className="sub right">{f.bio.length}/120</div>
          <label className="field">Telefòn (MonCash / NatCash)
            <input value={f.phone} inputMode="tel" placeholder="+509 3712 3456" onChange={e => setF({ ...f, phone: e.target.value })} autoComplete="tel" />
          </label>
          <label className="field">Imèl
            <input value={session?.user.email ?? ''} disabled />
          </label>
          <div className="row-gap">
            <button className="btn primary" disabled={busy === 'save' || f.name.trim().length < 3} onClick={save}>{busy === 'save' ? 'Tann…' : 'Anrejistre'}</button>
            <button className="btn outline" disabled={busy === 'save'} onClick={() => { setEditing(false); setMsg(null); }}>Anile</button>
          </div>
        </div>
      )}
      {msg && (msg.ok ? <div className="ok-box" role="status">{msg.text}</div> : <ErrorBox message={msg.text} />)}
    </section>
  );
}

/** Pro badge: a link to buy it, or a line saying the player has it. */
function ProOffer() {
  const { profile } = useSession();
  const shop = useShop();
  const price = Number(shop?.badge_pro_price_htg ?? 0);
  if (!profile) return null;
  if (isPro(profile)) return <Link className="pro-offer owned" to="/badj"><ProBadge big /><span className="sub">Aktif jiska {proEndText(profile)} · pati demo ilimite</span></Link>;
  if (!(price > 0) || !shop?.bazik_payments) return null;
  return (
    <Link className="pro-offer" to="/badj">
      <ProBadge big />
      <b>{fmt(price)} HTG / mwa →</b>
      <span>Vin Jwè pwofesyonèl chak mwa: badj lò bò non w ak pati demo ilimite.</span>
    </Link>
  );
}
