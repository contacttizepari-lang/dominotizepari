import { useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import type { FriendTable } from '../lib/friends';
import { useGame } from '../lib/game';
import { useSession } from '../lib/session';
import { rpc } from '../lib/api';

/**
 * What you can do with a player (friend or anyone online):
 * - you sit at a waiting table → "Envite" sends a table invitation;
 * - they wait at a table → "Antre sou tab li" joins it;
 * - otherwise → "Jwe ak li" creates a table and invites them.
 */
export function PlayerActions({ id, name, table, onError }: { id: string; name: string; table: FriendTable | null; onError?: (m: string) => void }) {
  const { myTableId, refreshMyTable } = useGame();
  const { refresh } = useSession();
  const nav = useNavigate();
  const [state, setState] = useState<'' | 'busy' | 'sent'>('');

  const invite = async () => {
    setState('busy');
    try { await rpc('table_invite', { p_table: myTableId, p_friend: id }); setState('sent'); }
    catch (e) { setState(''); onError?.((e as Error).message); }
  };
  const join = async () => {
    setState('busy');
    try { await rpc('table_join', { p_table: table!.id }); await Promise.all([refreshMyTable(), refresh()]); nav(`/tab/${table!.id}`); }
    catch (e) { setState(''); onError?.((e as Error).message); }
  };

  if (myTableId) {
    if (table?.id === myTableId) return <span className="sub">Sou tab ou</span>;
    return <button className="btn primary small" disabled={!!state} onClick={invite}>{state === 'sent' ? 'Envite ✓' : state === 'busy' ? 'Tann…' : 'Envite'}</button>;
  }
  if (table?.status === 'waiting') return <button className="btn primary small" disabled={!!state} onClick={join}>{state === 'busy' ? 'Tann…' : 'Antre sou tab li'}</button>;
  if (table?.status === 'playing') return <span className="sub">Ap jwe</span>;
  return <Link className="btn primary small" to={`/jwe?envite=${id}&non=${encodeURIComponent(name)}`}>Jwe ak li</Link>;
}
