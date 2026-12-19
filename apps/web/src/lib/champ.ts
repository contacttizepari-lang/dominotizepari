// Championships (patch-17): read through champ_list / champ_get, kept fresh with Realtime on "championships".
import { useCallback, useEffect, useState } from 'react';
import { supabase } from './supabase';
import { rpc } from './api';

export type ChampStatus = 'open' | 'running' | 'finished' | 'cancelled';
export interface ChampRow {
  id: string; name: string; size: 8 | 16; entry: number; mode: 'pati' | 'pwen'; target: number; noshow_minutes: number;
  rake_percent: number; status: ChampStatus; reg_closes_at: string | null; pot: number; current_round: number; rounds: number;
  created_at: string; started_at: string | null; ended_at: string | null; cancel_reason: string | null;
  rake: number; prize_first: number; prize_second: number; players: number; entered: boolean; winner_name: string | null;
}
export interface ChampMatch {
  id: number; round: number; slot: number; p1: string; p2: string; p1_name: string | null; p2_name: string | null;
  table_id: string | null; status: 'waiting' | 'playing' | 'done' | 'cancelled'; p1_ready: boolean; p2_ready: boolean;
  deadline: string | null; winner_id: string | null; forfeit: 'noshow' | 'both_noshow' | null; scores: number[] | null; table_status: string | null;
}
export interface ChampEntry { user_id: string; name: string; status: string; eliminated_round: number | null; place: number | null }
export interface ChampDetail extends ChampRow { me: string; entries: ChampEntry[]; matches: ChampMatch[] }

export const CHAMP_STATUS: Record<ChampStatus, string> = {
  open: 'Enskripsyon louvri', running: 'Ap jwe', finished: 'Fini', cancelled: 'Anile',
};

/** Same split as the database: platform keeps the rake, 2nd gets the entry back, the winner gets the rest. */
export function champPrizes(size: number, entry: number, rakePercent: number) {
  const pot = size * entry;
  const rake = Math.floor((pot * rakePercent) / 100);
  return { pot, rake, second: entry, first: Math.max(0, pot - rake - entry) };
}

/** "Premye tou", "Semi-final", "Final"… */
export function roundName(round: number, rounds: number) {
  if (round === rounds) return 'Final';
  if (round === rounds - 1) return 'Semi-final';
  if (round === rounds - 2 && rounds >= 4) return 'Ka-final';
  return `Tou ${round}`;
}

const num = (v: unknown) => Number(v ?? 0);
function fix<T extends ChampRow>(r: T): T {
  return { ...r, entry: num(r.entry), pot: num(r.pot), rake: num(r.rake), prize_first: num(r.prize_first), prize_second: num(r.prize_second),
    players: num(r.players), rake_percent: num(r.rake_percent), size: num(r.size) as 8 | 16, rounds: num(r.rounds) };
}

function useChampRealtime(channel: string, filter: string | undefined, onChange: () => void) {
  useEffect(() => {
    const ch = supabase.channel(channel)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'championships', ...(filter ? { filter } : {}) }, onChange)
      .subscribe();
    const poll = setInterval(onChange, 20_000);
    return () => { clearInterval(poll); void supabase.removeChannel(ch); };
  }, [channel, filter, onChange]);
}

export function useChampList() {
  const [list, setList] = useState<ChampRow[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setList(((await rpc<ChampRow[]>('champ_list')) ?? []).map(fix)); setError(''); }
    catch (e) { setError((e as Error).message); }
  }, []);
  useEffect(() => { void load(); }, [load]);
  useChampRealtime('champ-list', undefined, load);
  return { list, error, reload: load };
}

/** One championship. undefined = loading, null = not found. */
export function useChamp(id: string | undefined) {
  const [c, setC] = useState<ChampDetail | null | undefined>(undefined);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    if (!id) return;
    try { const d = await rpc<ChampDetail>('champ_get', { p_champ: id }); setC(d ? fix(d) : null); setError(''); }
    catch (e) { const m = (e as Error).message; if (/pa egziste/.test(m)) setC(null); else setError(m); }
  }, [id]);
  useEffect(() => { void load(); }, [load]);
  useChampRealtime('champ:' + id, id ? `id=eq.${id}` : undefined, load);
  return { c, error, reload: load };
}

/** When a no-show countdown ends, ask the database to decide (it checks the clock itself). */
export function useChampTick(champId: string | null | undefined, at: number | null, after?: () => void) {
  useEffect(() => {
    if (!champId || !at) return;
    const ms = Math.max(0, at - Date.now()) + 800 + Math.random() * 500;
    if (ms > 2 ** 31 - 1) return;
    const t = setTimeout(() => { void rpc('champ_tick', { p_champ: champId }).catch(() => undefined).then(() => after?.()); }, ms);
    return () => clearTimeout(t);
  }, [champId, at, after]);
}
