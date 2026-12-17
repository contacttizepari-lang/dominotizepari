import { useState, type FormEvent } from 'react';
import { Link, Navigate, useLocation, useNavigate } from 'react-router-dom';
import { ErrorBox, PhotoHeader } from '../components/ui';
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
  const [f, setF] = useState({ name: '', email: '', password: '', adult: false });
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [sentTo, setSentTo] = useState('');
  if (session) return <Navigate to="/akey" replace />;
  if (sentTo) return <CheckEmail email={sentTo} />;

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setError('');
    if (!f.adult) return setError('Ou dwe gen 18 an oswa plis pou w jwe.');
    if (f.password.length < 6) return setError('Modpas la dwe gen omwen 6 karaktè.');
    setBusy(true);
    try { if ((await signup(f)) === 'verify') setSentTo(f.email.trim()); else done(); } catch (err) { setError((err as Error).message); } finally { setBusy(false); }
  };
  return (
    <div className="photo-page"><div className="photo-card">
      <PhotoHeader back="/" />
      <main className="sheet">
      <h1 className="h1">Kreye kont ou</h1>
      <p className="muted">Antre nan tab la an mwens pase yon minit.</p>
      <form className="form" onSubmit={submit} noValidate>
        <label>Non jwè<input required maxLength={16} placeholder="Egz: TiJo" autoComplete="username" value={f.name} onChange={e => setF({ ...f, name: e.target.value })} /></label>
        <label>Imèl<input required type="email" inputMode="email" placeholder="non@egzanp.com" autoComplete="email" value={f.email} onChange={e => setF({ ...f, email: e.target.value })} /></label>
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
      <p className="center small muted">Ou bliye modpas ou? Kontakte sèvis kliyan Tize Domino pou yo chanje l pou ou.</p>
      <div className="center small">Ou poko gen kont? <Link to="/kont">Kreye yon kont</Link></div>
      </main>
    </div></div>
  );
}
