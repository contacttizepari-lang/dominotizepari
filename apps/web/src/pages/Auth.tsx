import { useState, type FormEvent } from 'react';
import { Link, Navigate, useLocation, useNavigate, useSearchParams } from 'react-router-dom';
import { ErrorBox, PhotoHeader, Spinner } from '../components/ui';
import { useSession } from '../lib/session';

function useAfterLogin() {
  const nav = useNavigate();
  const loc = useLocation();
  const next = new URLSearchParams(loc.search).get('next');
  return () => nav(next && next.startsWith('/') ? next : '/akey', { replace: true });
}

export function Signup() {
  const { signup, session } = useSession();
  const done = useAfterLogin();
  const [f, setF] = useState({ name: '', email: '', phone: '', password: '', adult: false });
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [sentTo, setSentTo] = useState('');
  // Invitation link from a player (?envite=Name): only shown, nothing is saved.
  const [params] = useSearchParams();
  const inviter = (params.get('envite') ?? '').trim().slice(0, 16);
  if (session) return <Navigate to="/akey" replace />;
  if (sentTo) return <CheckEmail email={sentTo} />;

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setError('');
    if (!f.adult) return setError('Ou dwe gen 18 an oswa plis pou w jwe.');
    if (f.password.length < 6) return setError('Modpas la dwe gen omwen 6 karaktè.');
    const digits = f.phone.replace(/\D/g, '');
    if (!(digits.length === 8 || (digits.length === 11 && digits.startsWith('509')))) return setError('Nimewo telefòn nan pa bon. Mete 8 chif yo, egz: 3712 3456.');
    setBusy(true);
    try { if ((await signup(f)) === 'verify') setSentTo(f.email.trim()); else done(); } catch (err) { setError((err as Error).message); } finally { setBusy(false); }
  };
  return (
    <div className="photo-page"><div className="photo-card">
      <PhotoHeader back="/" />
      <main className="sheet">
      <h1 className="h1">Kreye kont ou</h1>
      {inviter && /^[\p{L}\p{N}_ ]{3,16}$/u.test(inviter) && <p className="ok-box"><b>{inviter}</b> envite w vin jwe domino avè l sou Tize Domino.</p>}
      <p className="muted">Antre nan tab la an mwens pase yon minit.</p>
      <form className="form" onSubmit={submit} noValidate>
        <label>Non jwè<input required maxLength={16} placeholder="Egz: TiJo" autoComplete="username" value={f.name} onChange={e => setF({ ...f, name: e.target.value })} /></label>
        <label>Imèl<input required type="email" inputMode="email" placeholder="non@egzanp.com" autoComplete="email" value={f.email} onChange={e => setF({ ...f, email: e.target.value })} /></label>
        <label>Nimewo telefòn
          <div className="phone-field"><span>+509</span><input required type="tel" inputMode="tel" placeholder="3712 3456" autoComplete="tel-national" value={f.phone} onChange={e => setF({ ...f, phone: e.target.value })} /></div>
        </label>
        <label>Modpas<input required type="password" minLength={6} placeholder="Omwen 6 karaktè" autoComplete="new-password" value={f.password} onChange={e => setF({ ...f, password: e.target.value })} /></label>
        <label className="check"><input type="checkbox" checked={f.adult} onChange={e => setF({ ...f, adult: e.target.checked })} />Mwen gen 18 an oswa plis</label>
        {error && <ErrorBox message={error} />}
        <button className="btn primary big" disabled={busy}>{busy ? 'N ap kreye kont lan…' : 'Kreye kont la'}</button>
      </form>
      <div className="center small">Ou gen kont deja? <Link to="/konekte">Konekte</Link></div>
      </main>
    </div></div>
  );
}

function CheckEmail({ email }: { email: string }) {
  const { resendConfirm } = useSession();
  const [state, setState] = useState<'idle' | 'busy' | 'sent'>('idle');
  const [error, setError] = useState('');
  const resend = async () => {
    setError(''); setState('busy');
    try { await resendConfirm(email); setState('sent'); } catch (err) { setError((err as Error).message); setState('idle'); }
  };
  return (
    <div className="photo-page"><div className="photo-card">
      <PhotoHeader back="/" />
      <main className="sheet verify3">
        <div className="verify3-icon" aria-hidden="true">✉</div>
        <h1 className="h1">Verifye imèl ou</h1>
        <p>Kont ou kreye. Nou voye yon imèl bay <b>{email}</b>.</p>
        <p className="muted">Louvri imèl la epi klike sou bouton <b>Konfime imèl mwen</b> pou w ka konekte. Si w pa wè l, gade nan Spam oswa Promosyon.</p>
        {error && <ErrorBox message={error} />}
        <Link className="btn primary big" to="/konekte">Mwen verifye l, konekte</Link>
        <button className="btn ghost" onClick={resend} disabled={state !== 'idle'}>
          {state === 'busy' ? 'N ap voye l…' : state === 'sent' ? 'Nou voye l ankò' : 'Voye imèl la ankò'}
        </button>
      </main>
    </div></div>
  );
}

export function Login() {
  const { login, session } = useSession();
  const done = useAfterLogin();
  const [f, setF] = useState({ email: '', password: '' });
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  if (session) return <Navigate to="/akey" replace />;
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setError(''); setBusy(true);
    try { await login(f.email, f.password); done(); } catch (err) { setError((err as Error).message); } finally { setBusy(false); }
  };
  return (
    <div className="photo-page"><div className="photo-card">
      <PhotoHeader back="/" />
      <main className="sheet">
      <h1 className="h1">Konekte</h1>
      <p className="muted">Mete imèl ak modpas ou.</p>
      <form className="form" onSubmit={submit}>
        <label>Imèl<input required type="email" inputMode="email" autoComplete="email" value={f.email} onChange={e => setF({ ...f, email: e.target.value })} /></label>
        <label>Modpas<input required type="password" autoComplete="current-password" value={f.password} onChange={e => setF({ ...f, password: e.target.value })} /></label>
        {error && <ErrorBox message={error} />}
        <button className="btn primary big" disabled={busy}>{busy ? 'N ap konekte…' : 'Konekte'}</button>
      </form>
      <div className="center small"><Link to={`/bliye-modpas${f.email.trim() ? `?email=${encodeURIComponent(f.email.trim())}` : ''}`}>Ou bliye modpas ou?</Link></div>
      <div className="center small">Ou poko gen kont? <Link to="/kont">Kreye yon kont</Link></div>
      </main>
    </div></div>
  );
}

/** "Bliye modpas": the player types their email, Supabase sends the reset link. */
export function ForgotPassword() {
  const { sendReset } = useSession();
  const [params] = useSearchParams();
  const [email, setEmail] = useState(params.get('email') ?? '');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [sentTo, setSentTo] = useState('');
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setError('');
    if (!/^\S+@\S+\.\S+$/.test(email.trim())) return setError('Imèl la pa bon.');
    setBusy(true);
    try { await sendReset(email); setSentTo(email.trim()); } catch (err) { setError((err as Error).message); } finally { setBusy(false); }
  };
  return (
    <div className="photo-page"><div className="photo-card">
      <PhotoHeader back="/konekte" />
      <main className="sheet">
      {sentTo ? (
        <div className="verify3">
          <div className="verify3-icon" aria-hidden="true">✉</div>
          <h1 className="h1">Gade imèl ou</h1>
          {/* Same answer whether or not the email has an account: nobody can use this page to find out who plays. */}
          <p>Si gen yon kont Tize Domino ak <b>{sentTo}</b>, nou voye yon lyen pou w chwazi yon nouvo modpas.</p>
          <p className="muted">Louvri imèl la epi klike sou <b>Chanje modpas mwen</b>. Lyen an mache yon sèl fwa. Si w pa wè l, gade nan Spam oswa Promosyon.</p>
          <button className="btn ghost" onClick={() => setSentTo('')}>Voye l ankò</button>
          <Link className="btn primary big" to="/konekte">Tounen nan Konekte</Link>
        </div>
      ) : (
        <>
          <h1 className="h1">Bliye modpas</h1>
          <p className="muted">Mete imèl kont ou a. N ap voye yon lyen pou w chwazi yon nouvo modpas.</p>
          <form className="form" onSubmit={submit} noValidate>
            <label>Imèl<input required type="email" inputMode="email" autoComplete="email" placeholder="non@egzanp.com" value={email} onChange={e => setEmail(e.target.value)} /></label>
            {error && <ErrorBox message={error} />}
            <button className="btn primary big" disabled={busy}>{busy ? 'N ap voye l…' : 'Voye lyen an'}</button>
          </form>
          <div className="center small"><Link to="/konekte">Tounen nan Konekte</Link></div>
        </>
      )}
      </main>
    </div></div>
  );
}

/** Opened from the reset email: the link signs the player in, then they choose a new password. */
export function NewPassword() {
  const { session, loading, updatePassword } = useSession();
  const nav = useNavigate();
  const [pw, setPw] = useState('');
  const [pw2, setPw2] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  // An expired or already used link comes back with #error=... in the address.
  const linkError = /error_code=|error=/.test(window.location.hash + window.location.search);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setError('');
    if (pw.length < 6) return setError('Modpas la dwe gen omwen 6 karaktè.');
    if (pw !== pw2) return setError('De modpas yo pa menm.');
    setBusy(true);
    try { await updatePassword(pw); nav('/akey', { replace: true }); } catch (err) { setError((err as Error).message); } finally { setBusy(false); }
  };
  return (
    <div className="photo-page"><div className="photo-card">
      <PhotoHeader back="/" />
      <main className="sheet">
      {loading ? <Spinner /> : !session ? (
        <>
          <h1 className="h1">Lyen an pa mache</h1>
          <p className="muted">{linkError ? 'Lyen sa a ekspire oswa li deja sèvi.' : 'Ouvri lyen ki nan imèl la ankò.'} Mande yon nouvo lyen pou chanje modpas ou.</p>
          <Link className="btn primary big" to="/bliye-modpas">Mande yon nouvo lyen</Link>
        </>
      ) : (
        <>
          <h1 className="h1">Nouvo modpas</h1>
          <p className="muted">Chwazi yon nouvo modpas pou kont ou. Token ou yo ak istwa ou pa chanje.</p>
          <form className="form" onSubmit={submit} noValidate>
            <label>Nouvo modpas<input required type="password" minLength={6} autoComplete="new-password" placeholder="Omwen 6 karaktè" value={pw} onChange={e => setPw(e.target.value)} /></label>
            <label>Konfime modpas la<input required type="password" minLength={6} autoComplete="new-password" value={pw2} onChange={e => setPw2(e.target.value)} /></label>
            {error && <ErrorBox message={error} />}
            <button className="btn primary big" disabled={busy}>{busy ? 'N ap chanje l…' : 'Chanje modpas la'}</button>
          </form>
        </>
      )}
      </main>
    </div></div>
  );
}
