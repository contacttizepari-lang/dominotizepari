import { useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { useFriends } from '../lib/friends';
import { useGame } from '../lib/game';
import { useSession } from '../lib/session';
import { rpc } from '../lib/api';
import { fmt, goal } from '../lib/format';
import { DemoBadge } from './wallet';

/** Table invitations from friends, on every screen (hidden while you sit at a table). */
export function InviteToasts() {
  const { session, refresh } = useSession();
  const { invites, reload } = useFriends();
  const { myTableId, refreshMyTable } = useGame();
  const nav = useNavigate();
  const [busy, setBusy] = useState<number | null>(null);
  const [error, setError] = useState<{ id: number; msg: string } | null>(null);
  if (!session || myTableId || !invites.length) return null;

  const answer = async (id: number, accept: boolean) => {
    setBusy(id); setError(null);
    try {
      const table = await rpc<string | null>('invite_respond', { p_invite: id, p_accept: accept });
      await reload();
      if (accept && table) { await Promise.all([refreshMyTable(), refresh()]); nav(`/tab/${table}`); }
    } catch (e) { setError({ id, msg: (e as Error).message }); }
    finally { setBusy(null); }
  };

  return (
    <div className="invite-toasts" role="region" aria-label="Envitasyon">
      {invites.slice(0, 3).map(i => (
        <div key={i.id} className="invite-toast" role="alert">
          <div className="grow">
            <b>{i.from} envite w sou tab li</b> {i.is_demo && <DemoBadge small />}
            <div className="sub">{i.size} jwè · {goal(i.mode, i.target)} · miz {fmt(i.stake)} {i.is_demo ? 'token demo' : 'token'} · {i.seated}/{i.size} chita</div>
            {error?.id === i.id && <div className="sub red">{error.msg}</div>}
          </div>
          <div className="invite-actions">
            <button className="btn primary small" disabled={busy === i.id} onClick={() => answer(i.id, true)}>{busy === i.id ? 'Tann…' : 'Antre'}</button>
            <button className="btn outline small" disabled={busy === i.id} onClick={() => answer(i.id, false)}>Non mèsi</button>
          </div>
        </div>
      ))}
    </div>
  );
}
