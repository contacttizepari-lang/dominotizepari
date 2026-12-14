import { createContext, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import { io, type Socket } from 'socket.io-client';
import { supabase } from './supabase';
import { SERVER } from './api';
import { useSession } from './session';
import type { TableView } from './types';

interface Ctx {
  socket: Socket | null;
  connected: boolean;
  table: TableView | null;
  setTable: (t: TableView | null) => void;
  send: <T = Record<string, unknown>>(event: string, data?: unknown) => Promise<T & { error?: string }>;
}
export const SocketCtx = createContext<Ctx | null>(null);

export function SocketProvider({ children }: { children: ReactNode }) {
  const { session, refresh } = useSession();
  const [socket, setSocket] = useState<Socket | null>(null);
  const [connected, setConnected] = useState(false);
  const [table, setTable] = useState<TableView | null>(null);
  const userId = session?.user.id;

  useEffect(() => {
    if (!userId) return;
    const s = io(SERVER || undefined, {
      // Called on every (re)connection, so a refreshed token is always used.
      auth: cb => { void supabase.auth.getSession().then(({ data }) => cb({ token: data.session?.access_token ?? '' })); },
      transports: ['websocket', 'polling'],
      reconnectionDelayMax: 5000,
    });
    s.on('connect', () => setConnected(true));
    s.on('disconnect', () => setConnected(false));
    s.on('table', (t: TableView | null) => setTable(t));
    s.on('me', () => { void refresh(); });
    setSocket(s);
    return () => { s.close(); setSocket(null); setConnected(false); };
  }, [userId, refresh]);

  const value = useMemo<Ctx>(() => ({
    socket, connected, table, setTable,
    send: (event, data) => new Promise(resolve => {
      if (!socket?.connected) return resolve({ error: 'Ou pa konekte. N ap eseye ankò…' } as never);
      socket.timeout(10_000).emit(event, data ?? {}, (err: Error | null, res: never) =>
        resolve(err ? ({ error: 'Sèvè a pa reponn. Eseye ankò.' } as never) : res));
    }),
  }), [socket, connected, table]);

  return <SocketCtx.Provider value={value}>{children}</SocketCtx.Provider>;
}

export function useGame() {
  const c = useContext(SocketCtx);
  if (!c) throw new Error('SocketProvider missing');
  return c;
}
