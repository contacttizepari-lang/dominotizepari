// Live game state straight from Supabase: public table row + your own hand (RLS),
// kept fresh with Realtime, plus the turn timer (game_tick) when the time runs out.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { legalMovesFor, type Tile } from '@tize/engine';
import { supabase } from './supabase';
import { rpc } from './api';
import { useSession } from './session';
import type { TableView } from './types';

interface Ctx { myTableId: string | null; refreshMyTable: () => Promise<void> }
const GameCtx = createContext<Ctx | null>(null);

export function GameProvider({ children }: { children: ReactNode }) {
  const { session, profile } = useSession();
  const [myTableId, setMyTableId] = useState<string | null>(null);
  const refreshMyTable = useCallback(async () => {
    if (!session) return setMyTableId(null);
    try { setMyTableId(await rpc<string | null>('my_table')); } catch { /* offline: keep last */ }
  }, [session]);
  // Every stake, refund or win changes the balance, so re-check the seat when it changes.
  useEffect(() => { void refreshMyTable(); }, [refreshMyTable, profile?.balance, profile?.demo_balance]);
  const value = useMemo(() => ({ myTableId, refreshMyTable }), [myTableId, refreshMyTable]);
  return <GameCtx.Provider value={value}>{children}</GameCtx.Provider>;
}

export function useGame() {
  const c = useContext(GameCtx);
  if (!c) throw new Error('GameProvider missing');
  return c;
}

/* eslint-disable @typescript-eslint/no-explicit-any */
function toView(row: any, hand: { seat: number; tiles: Tile[] } | null): TableView {
  const seat = hand ? hand.seat : -1;
  const started = row.status === 'playing' || row.status === 'finished';
  const chain: Tile[] = row.chain ?? [];
  const tiles: Tile[] = hand?.tiles ?? [];
  const myTurn = started && row.status === 'playing' && !row.result && row.turn === seat;
  const moves = myTurn ? legalMovesFor(tiles, chain, row.opening) : [];
  return {
    id: row.id, size: row.size, mode: row.mode, target: row.target, stake: Number(row.stake), isDemo: !!row.is_demo, championshipId: row.championship_id ?? null,
    pot: Number(row.pot), prize: Number(row.prize ?? row.pot), seat, names: row.names ?? [],
    deadline: row.deadline ? Date.parse(row.deadline) : null,
    revealUntil: row.reveal_until ? Date.parse(row.reveal_until) : null,
    status: row.status, finished: row.status === 'finished', finish: row.finish,
    rematch: { votes: row.rematch_votes ?? [], tableId: row.rematch_id }, started,
    round: row.round, hand: tiles, counts: row.counts ?? [], chain, first: row.first_idx, turn: row.turn,
    stock: row.stock_count, scores: row.scores ?? [], moves,
    canDraw: myTurn && moves.length === 0 && row.stock_count > 0,
    passed: row.passed ?? [], result: row.result, winner: row.winner_seat,
  };
}

/** Subscribes to one table. undefined = loading, null = not found. */
export function useTable(id: string | undefined) {
  const { session } = useSession();
  const uid = session?.user.id;
  const [view, setView] = useState<TableView | null | undefined>(undefined);
  const [online, setOnline] = useState(true);
  const busy = useRef(false);
  const again = useRef(false);

  const load = useCallback(async () => {
    if (!id || !uid) return;
    if (busy.current) { again.current = true; return; }
    busy.current = true;
    try {
      const [t, h] = await Promise.all([
        supabase.from('game_tables').select('*').eq('id', id).maybeSingle(),
        supabase.from('game_hands').select('seat, tiles').eq('table_id', id).eq('user_id', uid).maybeSingle(),
      ]);
      if (t.error) { setOnline(false); return; }
      setOnline(true);
      setView(t.data ? toView(t.data, h.data as never) : null);
    } finally {
      busy.current = false;
      if (again.current) { again.current = false; void load(); }
    }
  }, [id, uid]);

  useEffect(() => {
    if (!id || !uid) return;
    void load();
    const ch = supabase.channel('table:' + id)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'game_tables', filter: `id=eq.${id}` }, () => { void load(); })
      .on('postgres_changes', { event: '*', schema: 'public', table: 'game_hands', filter: `table_id=eq.${id}` }, () => { void load(); })
      .subscribe(status => { if (status === 'SUBSCRIBED') void load(); else if (status !== 'CLOSED') setOnline(false); });
    // Slow connections: a light poll in case a Realtime message is lost.
    const poll = setInterval(() => { void load(); }, 15_000);
    const wake = () => { if (document.visibilityState === 'visible') void load(); };
    document.addEventListener('visibilitychange', wake);
    addEventListener('online', wake);
    return () => {
      clearInterval(poll);
      document.removeEventListener('visibilitychange', wake);
      removeEventListener('online', wake);
      void supabase.removeChannel(ch);
    };
  }, [id, uid, load]);

  // Turn timer and reveal pause: when the time is up, ask the database to move on.
  // The database checks the clock itself, so an early or repeated call does nothing.
  const at = view && view.status === 'playing' ? (view.result ? view.revealUntil : view.deadline) : null;
  useEffect(() => {
    if (!id || !at) return;
    const ms = Math.max(0, at - Date.now()) + 600 + Math.random() * 400;
    const timer = setTimeout(() => { void rpc('game_tick', { p_table: id }).catch(() => undefined).then(load); }, ms);
    return () => clearTimeout(timer);
  }, [id, at, load]);

  return { view, online, reload: load };
}
