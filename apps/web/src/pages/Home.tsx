import { Link } from 'react-router-dom';
import { Avatar, Icon, Logo, Page } from '../components/ui';
import { useSession } from '../lib/session';
import { useGame } from '../lib/game';
import { fmt } from '../lib/format';

export default function Home() {
  const { profile } = useSession();
  const { myTableId } = useGame();
  const name = profile?.name ?? '';
  return (
    <Page nav size="wide">
      <div className="home-head">
        <div className="who-am-i">
          <Avatar name={name || '…'} tone="green" />
          <div><div className="sub">Bonjou</div><div className="b">{name || '…'}</div></div>
        </div>
        <Logo size={18} />
      </div>
      {myTableId && (
        <Link className="banner" to={`/tab/${myTableId}`}>Ou gen yon match k ap jwe. Tounen sou tab la →</Link>
      )}
      <div className="home-grid">
        <div className="stack-12">
          <section className="balance-card">
            <div>
              <div className="b small">Token ou genyen</div>
              <div className="big-number">{profile ? fmt(profile.balance) : '…'}</div>
            </div>
            <Link className="btn pill navy" to="/achte">+ Achte</Link>
          </section>
          <Link className="play-card" to="/jwe">
            <span className="btn primary play">Jwe kounye a <Icon name="arrow" size={26} /></span>
          </Link>
        </div>
        <div className="grid-2 home-tiles">
          <Link className="tile-link" to="/pwofil"><Icon name="stats" />Estatistik mwen</Link>
          <Link className="tile-link" to="/top10"><Icon name="trophy" />Top 10 jwè</Link>
          <Link className="tile-link" to="/istwa"><Icon name="clock" />Istwa token</Link>
          <Link className="tile-link" to="/reg"><Icon name="rules" />Règ jwèt la</Link>
        </div>
      </div>
    </Page>
  );
}
