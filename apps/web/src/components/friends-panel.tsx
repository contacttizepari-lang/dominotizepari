import { useState } from 'react';
import { Link } from 'react-router-dom';
import { Avatar } from './ui';
import { toneOf } from '../pages/Home';
import { presenceLabel, useFriends } from '../lib/friends';
import { rpc } from '../lib/api';
import { avatarUrl } from '../lib/avatar';

/**
 * Friends at a glance (online first). With `tableId` (waiting room), each friend
 * gets an "Envite" button that sends a table invitation.
 */
export function FriendsPanel({ tableId, seatedIds = [] }: { tableId?: string; seatedIds?: string[] }) {
  const { friends, incoming } = useFriends();
  const [sent, setSent] = useState<Record<string, 'busy' | 'ok' | string>>({});
  const mine = (friends ?? []).filter(f => f.status === 'friend');
  const online = mine.filter(f => f.online);
  const shown = tableId ? mine.slice(0, 8) : online.slice(0, 5);

  const invite = async (id: string) => {
    setSent(s => ({ ...s, [id]: 'busy' }));
    try { await rpc('table_invite', { p_table: tableId, p_friend: id }); setSent(s => ({ ...s, [id]: 'ok' })); }
    catch (e) { setSent(s => ({ ...s, [id]: (e as Error).message })); }
  };

  return (
    <section className="fr-card stack-10 friends-panel">
      <div className="row-between">
        <h2 className="h2">{tableId ? 'Envite zanmi w' : 'Zanmi online'} <span className="sub">· {online.length}/{mine.length}</span></h2>
        <Link className="small" to="/zanmi">{incoming > 0 ? <>Demand <span className="count-badge">{incoming}</span></> : 'Tout zanmi →'}</Link>
      </div>
      {!friends ? <p className="sub">N ap chaje…</p> : !mine.length ? (
        <p className="sub">Ou poko gen zanmi. <Link to="/zanmi">Chèche jwè epi voye demand →</Link></p>
      ) : !shown.length ? (
        <p className="sub">Okenn zanmi pa online kounye a.</p>
      ) : (
        <div className="friend-list">
          {shown.map(f => {
            const st = sent[f.id];
            const here = seatedIds.includes(f.id) || f.table?.id === tableId;
            return (
              <div key={f.id} className="friend-row">
                <span className="av-wrap"><Avatar name={f.name} tone={toneOf(f.name)} src={avatarUrl(f.avatar)} /><i className={'dot' + (f.online ? ' on' : '')} aria-hidden /></span>
                <div className="grow">
                  <b>{f.name}</b>
                  <div className={'sub' + (f.online ? ' green' : '')}>{presenceLabel(f)}</div>
                  {st && st !== 'busy' && st !== 'ok' && <div className="sub red">{st}</div>}
                </div>
                {tableId && (here ? <span className="sub">Sou tab la</span> : (
                  <button className="btn primary small" disabled={st === 'busy' || st === 'ok'} onClick={() => invite(f.id)}>
                    {st === 'ok' ? 'Envite ✓' : st === 'busy' ? 'Tann…' : 'Envite'}
                  </button>
                ))}
              </div>
            );
          })}
        </div>
      )}
    </section>
  );
}
