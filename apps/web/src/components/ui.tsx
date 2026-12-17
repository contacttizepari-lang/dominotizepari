import { useEffect, useState, type ReactNode } from 'react';
import { Link, NavLink } from 'react-router-dom';
import { useFriends } from '../lib/friends';
import { NAV_ICONS } from './nav-icons';

export const Logo = ({ size = 22 }: { size?: number }) => (
  <div className="logo" style={{ fontSize: size }}>Tize <span>Domino</span></div>
);

const Chevron = () => (
  <svg viewBox="0 0 24 24" width="18" height="18" aria-hidden><path d="M15 5l-7 7 7 7" fill="none" stroke="currentColor" strokeWidth="2.6" strokeLinecap="round" strokeLinejoin="round" /></svg>
);

/** Round back button. */
export function Back({ to = '/akey', label = 'Akèy' }: { to?: string; label?: string }) {
  return <Link className="back-circle" to={to} aria-label={label} title={label}><Chevron /></Link>;
}

/** Back button + page title on one line. */
export function TitleBar({ title, to = '/akey', label = 'Akèy' }: { title: string; to?: string; label?: string }) {
  return <div className="title-bar"><Back to={to} label={label} /><h1 className="h1">{title}</h1></div>;
}

/** Picture header (dominoes and chips) used on the sign-up, login and rules screens. */
export function PhotoHeader({ back, label = 'Tounen' }: { back?: string; label?: string }) {
  return (
    <div className="photo-header">
      {back && <Back to={back} label={label} />}
    </div>
  );
}

/** Initials in a circle. */
export function Avatar({ name, tone = 'light', src }: { name: string; tone?: 'blue' | 'green' | 'gold' | 'pink' | 'light'; src?: string }) {
  if (src) return <img className={'avatar photo ' + tone} src={src} alt="" loading="lazy" />;
  const parts = name.trim().split(/\s+/);
  // "Jean Paul" → JP, "TiJo" → TJ, "Marie" → M
  const caps = name.trim().slice(1).match(/[A-ZÀ-Ý]/);
  const ini = (parts.length > 1 ? parts[0]![0]! + parts[1]![0]! : name.trim()[0]! + (caps ? caps[0] : '')).toUpperCase();
  return <span className={'avatar ' + tone} aria-hidden>{ini || '?'}</span>;
}

const ICONS: Record<string, ReactNode> = {
  stats: <path d="M5 20V11M12 20V5M19 20v-7" />,
  trophy: <><path d="M8 4h8v5a4 4 0 0 1-8 0V4z" /><path d="M8 6H5v1a3 3 0 0 0 3 3M16 6h3v1a3 3 0 0 1-3 3M12 13v4M8 20h8" /></>,
  clock: <><circle cx="12" cy="12" r="8" /><path d="M12 8v4l3 2" /></>,
  rules: <><rect x="6" y="4" width="12" height="16" rx="2" /><path d="M9 9h6M9 13h6M9 17h3" /></>,
  arrow: <path d="M5 12h13M13 6l6 6-6 6" />,
};
export const Icon = ({ name, size = 22 }: { name: keyof typeof ICONS | string; size?: number }) => (
  <svg viewBox="0 0 24 24" width={size} height={size} aria-hidden fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round">{ICONS[name]}</svg>
);

/** Token chip drawing. */
export const Chip = ({ size = 36 }: { size?: number }) => (
  <svg viewBox="0 0 40 40" width={size} height={size} aria-hidden>
    <circle cx="20" cy="20" r="18" fill="#7ED956" />
    <circle cx="20" cy="20" r="18" fill="none" stroke="#fff" strokeWidth="4" strokeDasharray="5 6.3" />
    <circle cx="20" cy="20" r="11" fill="none" stroke="#042350" strokeWidth="2.5" />
  </svg>
);

/** size: how wide the page gets on a laptop (phones always use the full width). */
export function Page({ children, nav = false, className = '', size = 'medium' }: { children: ReactNode; nav?: boolean; className?: string; size?: 'narrow' | 'medium' | 'wide' }) {
  return (
    <div className={'shell' + (nav ? ' with-nav' : '')}>
      <main className={`page size-${size} ${className}`}>{children}</main>
      {nav && <BottomNav />}
    </div>
  );
}

export function BottomNav() {
  // v3: "Jwe" sits in the middle as a raised green domino.
  const items = [['/akey', 'Akèy'], ['/zanmi', 'Zanmi'], ['/jwe', 'Jwe'], ['/top10', 'Top 10'], ['/pwofil', 'Pwofil']] as const;
  const { incoming, invites } = useFriends();
  const badge = incoming + invites.length;
  return (
    <nav className="bottom-nav" aria-label="Meni">
      <Link className="nav-logo" to="/akey" aria-label="Tize Domino"><Logo /></Link>
      {items.map(([to, label]) => (
        <NavLink key={to} to={to} className={to === '/jwe' ? 'nav-play' : undefined} aria-label={to === '/zanmi' && badge > 0 ? `${label}, ${badge} nouvo` : undefined}>
          {to === '/jwe' ? (
            <span className="play-tile" aria-hidden>
              <svg viewBox="0 0 22 44" width="18" height="36"><rect x=".5" y=".5" width="21" height="43" rx="3.5" fill="#FFFDF6" /><rect x="3" y="21.4" width="16" height="1.2" rx=".6" fill="#042350" /><circle cx="11" cy="22" r="1.3" fill="#C9A84A" />{[[5, 5], [17, 5], [5, 11], [17, 11], [5, 17], [17, 17]].flatMap(([x, y], k) => [<circle key={'a' + k} cx={x} cy={y} r="2.3" fill="#042350" />, <circle key={'b' + k} cx={x} cy={y! + 22} r="2.3" fill="#042350" />])}</svg>
            </span>
          ) : (
            <span className="nav-ic">
              <svg viewBox="0 0 24 24" aria-hidden>{NAV_ICONS[to]}</svg>
              {to === '/zanmi' && badge > 0 && <span className="count-badge">{badge > 9 ? '9+' : badge}</span>}
            </span>
          )}
          <span className="nav-label">{label}</span>
        </NavLink>
      ))}
    </nav>
  );
}

export const Spinner = ({ label = 'N ap chaje…' }: { label?: string }) => (
  <div className="state" role="status"><div className="spinner" aria-hidden />{label}</div>
);

export const Empty = ({ children }: { children: ReactNode }) => <div className="state empty">{children}</div>;

export function ErrorBox({ message, retry }: { message: string; retry?: () => void }) {
  return (
    <div className="error-box" role="alert">
      <span>{message}</span>
      {retry && <button className="btn small ghost" onClick={retry}>Eseye ankò</button>}
    </div>
  );
}

export function OfflineBanner() {
  const [online, setOnline] = useState(navigator.onLine);
  useEffect(() => {
    const up = () => setOnline(true), down = () => setOnline(false);
    addEventListener('online', up); addEventListener('offline', down);
    return () => { removeEventListener('online', up); removeEventListener('offline', down); };
  }, []);
  if (online) return null;
  return <div className="offline" role="status">Ou pa gen entènèt. N ap tann koneksyon an tounen…</div>;
}

interface BIPEvent extends Event { prompt: () => Promise<void> }
export function InstallPrompt() {
  const [evt, setEvt] = useState<BIPEvent | null>(null);
  useEffect(() => {
    const h = (e: Event) => { e.preventDefault(); setEvt(e as BIPEvent); };
    addEventListener('beforeinstallprompt', h);
    return () => removeEventListener('beforeinstallprompt', h);
  }, []);
  if (!evt) return null;
  return (
    <div className="install">
      <span>Mete Tize Domino sou telefòn ou</span>
      <button className="btn small" onClick={() => { void evt.prompt(); setEvt(null); }}>Enstale app la</button>
      <button className="link-btn" aria-label="Fèmen" onClick={() => setEvt(null)}>✕</button>
    </div>
  );
}

/** Tally strokes: one per round won, the 5th crosses the 4 others. */
export function Tally({ value }: { value: number }) {
  const groups = Array.from({ length: Math.ceil(value / 5) }, (_, g) => Math.min(5, value - g * 5));
  return <>{groups.map((n, i) => <span key={i} className={'tally' + (n === 5 ? ' five' : '')}>{'|'.repeat(Math.min(n, 4))}</span>)}</>;
}
