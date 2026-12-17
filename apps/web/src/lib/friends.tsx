import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import { supabase } from './supabase';
import { rpc } from './api';
import { useSession } from './session';

export interface FriendTable { id: string; status: 'waiting' | 'playing'; size: number; mode: 'pati' | 'pwen'; target: number; stake: number; is_demo: boolean; seated: number }
export interface Friend {
  id: string; name: string; avatar?: string | null;
  /** friend = accepted; incoming = they asked me; outgoing = I asked them. */
  status: 'friend' | 'incoming' | 'outgoing';
  online: boolean;
  last_seen: string | null;
  table: FriendTable | null;
}
export interface Invite { id: number; table_id: string; from: string; size: number; mode: 'pati' | 'pwen'; target: number; stake: number; is_demo: boolean; seated: number; created_at: string }

interface Ctx {
  friends: Friend[] | null;
  invites: Invite[];
  /** Friend requests waiting for my answer. */
  incoming: number;
  reload: () => Promise<void>;
}
const FriendsCtx = createContext<Ctx | null>(null);

const HEARTBEAT_MS = 45_000;   // the database counts a player online for 90 s after each heartbeat

/** Friends, online status and table invitations, kept fresh with Realtime + a light poll. */
export function FriendsProvider({ children }: { children: ReactNode }) {
  const { session } = useSession();
  const uid = session?.user.id;
  const [friends, setFriends] = useState<Friend[] | null>(null);
  const [invites, setInvites] = useState<Invite[]>([]);

  const reload = useCallback(async () => {
    if (!uid) return;
    try {
      const [f, i] = await Promise.all([rpc<Friend[]>('friends_list'), rpc<Invite[]>('my_invites')]);
      setFriends(f ?? []); setInvites(i ?? []);
    } catch { /* offline or patch-07 not installed yet: keep last */ }
  }, [uid]);

  useEffect(() => {
    if (!uid) { setFriends(null); setInvites([]); return; }
    let timer: ReturnType<typeof setTimeout> | undefined;
    const soon = () => { clearTimeout(timer); timer = setTimeout(() => { void reload(); }, 300); };
    const beat = () => { if (document.visibilityState === 'visible') void rpc('heartbeat').catch(() => undefined); };
    beat(); void reload();
    // RLS: each player only receives changes on rows they are part of.
    const ch = supabase.channel('friends:' + uid)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'friendships' }, soon)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'table_invites' }, soon)
      .subscribe();
    const hb = setInterval(beat, HEARTBEAT_MS);
    const poll = setInterval(() => { if (document.visibilityState === 'visible') void reload(); }, 30_000);
    const wake = () => { if (document.visibilityState === 'visible') { beat(); void reload(); } };
    document.addEventListener('visibilitychange', wake);
    return () => {
      clearTimeout(timer); clearInterval(hb); clearInterval(poll);
      document.removeEventListener('visibilitychange', wake);
      void supabase.removeChannel(ch);
    };
  }, [uid, reload]);

  const value = useMemo<Ctx>(() => ({
    friends, invites, reload,
    incoming: (friends ?? []).filter(f => f.status === 'incoming').length,
  }), [friends, invites, reload]);
  return <FriendsCtx.Provider value={value}>{children}</FriendsCtx.Provider>;
}

export function useFriends() {
  const c = useContext(FriendsCtx);
  if (!c) throw new Error('FriendsProvider missing');
  return c;
}

/** "Online", "Ap jwe", "Te la 5 min de sa"... */
export function presenceLabel(f: Friend) {
  if (f.online && f.table?.status === 'playing') return 'Online · ap jwe';
  if (f.online && f.table?.status === 'waiting') return 'Online · ap tann sou yon tab';
  if (f.online) return 'Online';
  if (!f.last_seen) return 'Offline';
  const min = Math.max(1, Math.round((Date.now() - new Date(f.last_seen).getTime()) / 60_000));
  if (min < 60) return `Te la ${min} min de sa`;
  const h = Math.round(min / 60);
  if (h < 24) return `Te la ${h} è de sa`;
  return `Te la ${Math.round(h / 24)} jou de sa`;
}

export interface OnlinePlayer {
  id: string; name: string; avatar: string | null; city: string | null;
  relation: 'friend' | 'incoming' | 'outgoing' | 'none';
  table: FriendTable | null;
}

/** Everyone online now (players who hide themselves are left out). Refreshes every 20 s while shown. */
export function useOnlinePlayers(enabled = true) {
  const { session } = useSession();
  const [list, setList] = useState<OnlinePlayer[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setList((await rpc<OnlinePlayer[]>('online_players', { p_q: '' })) ?? []); setError(''); }
    catch (e) { setError((e as Error).message); setList(l => l ?? []); }
  }, []);
  useEffect(() => {
    if (!enabled || !session) return;
    void load();
    const t = setInterval(() => { if (document.visibilityState === 'visible') void load(); }, 20_000);
    return () => clearInterval(t);
  }, [enabled, session, load]);
  return { list, error, reload: load };
}

/** "Online", "Ap jwe", "Ap tann sou yon tab" for any online player. */
export function onlineLabel(p: { table: FriendTable | null }) {
  if (p.table?.status === 'playing') return 'Online · ap jwe';
  if (p.table?.status === 'waiting') return 'Online · ap tann sou yon tab';
  return 'Online';
}
