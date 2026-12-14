import { useEffect, useState, type ReactNode } from 'react';
import { Link, NavLink, useLocation } from 'react-router-dom';
import { useSession } from '../lib/session';
import { fmt } from '../lib/format';
import { Avatar } from './ui';

const DESKTOP = '(min-width: 1100px)';

/** true on a laptop-sized screen. The phone layout is used below that width. */
export function useIsDesktop() {
  const [on, setOn] = useState(() => typeof matchMedia !== 'undefined' && matchMedia(DESKTOP).matches);
  useEffect(() => {
    const m = matchMedia(DESKTOP);
    const h = () => setOn(m.matches);
    m.addEventListener('change', h);
    return () => m.removeEventListener('change', h);
  }, []);
  return on;
}

const DAYS = ['Dimanch', 'Lendi', 'Madi', 'Mèkredi', 'Jedi', 'Vandredi', 'Samdi'];
const MONTHS = ['janvye', 'fevriye', 'mas', 'avril', 'me', 'jen', 'jiyè', 'out', 'septanm', 'oktòb', 'novanm', 'desanm'];
const today = () => { const d = new Date(); return `${DAYS[d.getDay()]} ${d.getDate()} ${MONTHS[d.getMonth()]}`; };

const TITLES: [string, string, () => string][] = [
  ['/akey', 'Akèy', today],
  ['/jwe', 'Jwe', () => 'Kreye yon tab oswa antre nan youn'],
  ['/top10', 'Top 10', () => 'Klase selon match genyen'],
  ['/pwofil', 'Estatistik', () => 'Jan w ap jwe'],
  ['/istwa', 'Istwa', () => 'Tout token ki antre ak soti'],
  ['/achte', 'Achte token', () => 'MonCash oswa NatCash'],
  ['/retre', 'Retire kòb', () => 'Token yo tounen HTG sou MonCash oswa NatCash'],
];

const P = (d: string) => <path d={d} />;
const NAV: [string, string, ReactNode][] = [
  ['/akey', 'Akèy', P('M4 11l8-7 8 7v9h-5v-6H9v6H4z')],
  ['/jwe', 'Jwe', <><rect x="4" y="4" width="16" height="16" rx="3" /><circle cx="9" cy="9" r="1.2" /><circle cx="15" cy="15" r="1.2" /><path d="M8 16l8-8" /></>],
  ['/top10', 'Top 10', <><path d="M8 4h8v5a4 4 0 0 1-8 0V4z" /><path d="M8 6H5v1a3 3 0 0 0 3 3M16 6h3v1a3 3 0 0 1-3 3M12 13v4M8 20h8" /></>],
  ['/pwofil', 'Estatistik', P('M4 20h16M7 20V11M12 20V6M17 20v-6')],
  ['/istwa', 'Istwa', <><circle cx="12" cy="12" r="8" /><path d="M12 8v4l3 2" /></>],
];
const NAV2: [string, string, ReactNode][] = [
  ['/achte', 'Achte token', <><rect x="3" y="6" width="18" height="13" rx="2" /><path d="M3 10h18M7 15h4" /></>],
  ['/retre', 'Retire kòb', <><path d="M12 4v11M7 10l5 5 5-5" /><path d="M4 19h16" /></>],
  ['/reg', 'Règ jwèt la', <><rect x="6" y="4" width="12" height="16" rx="2" /><path d="M6 15h12" /></>],
];

const NavItem = ({ to, label, icon }: { to: string; label: string; icon: ReactNode }) => (
  <NavLink className="side-link" to={to}>
    <svg viewBox="0 0 24 24" aria-hidden>{icon}</svg>{label}
  </NavLink>
);

/** Laptop layout: menu on the left, title and token balance on top. Phones get the page as is. */
export function AppFrame({ children }: { children: ReactNode }) {
  const desktop = useIsDesktop();
  const { profile } = useSession();
  const loc = useLocation();
  if (!desktop) return <>{children}</>;
  const t = TITLES.find(([p]) => loc.pathname.startsWith(p));
  return (
    <div className="app-frame">
      <aside className="side">
        <Link to="/akey" className="side-logo" aria-label="Tize Pari">
          <i aria-hidden><svg viewBox="0 0 24 24"><rect x="7" y="3" width="10" height="18" rx="2.5" fill="none" stroke="#042350" strokeWidth="2" /><path d="M7.5 12h9" stroke="#042350" strokeWidth="2" /><circle cx="12" cy="7.5" r="1.3" fill="#042350" /><circle cx="12" cy="16.5" r="1.3" fill="#042350" /></svg></i>
          Tize <span>Pari</span>
        </Link>
        <nav className="stack-4" aria-label="Meni">{NAV.map(([to, l, i]) => <NavItem key={to} to={to} label={l} icon={i} />)}</nav>
        <div className="side-sep" />
        <nav className="stack-4" aria-label="Lòt paj">{NAV2.map(([to, l, i]) => <NavItem key={to} to={to} label={l} icon={i} />)}
          {profile?.role === 'admin' && <NavItem to="/admin" label="Panèl admin" icon={<><path d="M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6z" /><path d="M9 12l2 2 4-4" /></>} />}</nav>
        <Link to="/pwofil" className="side-resp">
          <b>Jwe ak responsablite</b>
          Mete yon limit chak jou. Ou dwe gen 18 an oswa plis pou jwe pou lajan.
        </Link>
      </aside>
      <div className="frame-main">
        <header className="topbar">
          <div>
            <div className="topbar-title">{t?.[1] ?? 'Tize Pari'}</div>
            {t && <div className="sub">{t[2]()}</div>}
          </div>
          <div className="grow" />
          <div className="topbar-bal">
            <div><small>Token reyèl</small><div>{profile ? fmt(profile.balance) : '…'}</div></div>
            <Link to="/jwe?demo=1" className="demo-bal" title="Token demo: pou pratike sou tab demo"><small>Token demo</small><div>{profile ? fmt(profile.demo_balance) : '…'}</div></Link>
            <Link className="btn pill primary" to="/achte">+ Achte</Link>
          </div>
          <Link to="/pwofil" aria-label="Pwofil mwen"><Avatar name={profile?.name ?? '?'} tone="green" /></Link>
        </header>
        <div className="frame-body">{children}</div>
      </div>
    </div>
  );
}
