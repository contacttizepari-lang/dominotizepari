import { Link, Navigate } from 'react-router-dom';
import { Logo } from '../components/ui';
import { useSession } from '../lib/session';

export function Hero() {
  return (
    <svg viewBox="0 0 342 330" className="hero" role="img" aria-label="Domino ak token">
      <circle cx="171" cy="165" r="150" fill="#5171FF" />
      <g transform="translate(72 60) rotate(-14 55 105)">
        <rect width="110" height="212" rx="16" fill="#fff" /><rect x="14" y="104" width="82" height="4" fill="#042350" />
        <g fill="#042350">{[[28, 24], [82, 24], [28, 53], [82, 53], [28, 82], [82, 82], [28, 130], [82, 130], [28, 159], [82, 159], [28, 188], [82, 188]].map(([x, y]) => <circle key={`${x}${y}`} cx={x} cy={y} r="9" />)}</g>
      </g>
      <g transform="translate(182 82) rotate(16 42 80)">
        <rect width="86" height="166" rx="13" fill="#fff" stroke="#042350" strokeWidth="5" /><rect x="11" y="81" width="64" height="4" fill="#042350" />
        <g fill="#042350">{[[22, 20], [43, 42], [64, 64], [22, 102], [64, 102], [43, 124], [22, 146], [64, 146]].map(([x, y]) => <circle key={`${x}${y}`} cx={x} cy={y} r="7" />)}</g>
      </g>
      <g fill="#7ED956" stroke="#042350" strokeWidth="4"><circle cx="76" cy="282" r="30" /><circle cx="270" cy="58" r="24" /><circle cx="116" cy="300" r="22" /></g>
      <g fill="none" stroke="#042350" strokeWidth="3"><circle cx="76" cy="282" r="17" /><circle cx="270" cy="58" r="13" /></g>
    </svg>
  );
}

export default function Landing() {
  const { session, loading } = useSession();
  if (!loading && session) return <Navigate to="/akey" replace />;
  return (
    <div className="landing-wrap">
      <div className="landing-photo" aria-hidden />
      <main className="landing">
        <div className="landing-top">
          <Logo size={24} />
          <span className="badge-18">18+</span>
        </div>
        <div className="landing-bottom">
          <div className="stack-10">
            <h1 className="display">Jwe domino.<br /><span className="green">Epi fe Lajan.</span></h1>
            <p className="muted lead">Domino Ayisyen an dirèk, 2 oswa 4 jwè.</p>
          </div>
          <div className="stack-12">
            <Link className="btn primary big" to="/kont">Kreye yon kont</Link>
            <Link className="btn outline big" to="/konekte">Konekte</Link>
          </div>
        </div>
      </main>
    </div>
  );
}
