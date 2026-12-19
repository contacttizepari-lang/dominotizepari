import { useEffect, useState } from 'react';
import { supabase } from './supabase';
import type { LobbyTable } from './types';

/** Tables waiting for players, kept fresh with Realtime (read-only, same query as the lobby). */
export function useWaitingTables(channel = 'lobby-home') {
  const [list, setList] = useState<LobbyTable[] | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const load = async () => {
      const { data, error } = await supabase.from('game_tables').select('id, size, mode, target, stake, names, is_demo')
        .eq('status', 'waiting').is('championship_id', null).order('created_at', { ascending: false }).limit(50);
      if (error) return setError('Nou pa t ka chaje tab yo.');
      setError(''); setList(data as LobbyTable[]);
    };
    void load();
    const ch = supabase.channel(channel)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'game_tables' }, () => { clearTimeout(timer); timer = setTimeout(load, 500); })
      .subscribe();
    const poll = setInterval(load, 20_000);
    return () => { clearTimeout(timer); clearInterval(poll); void supabase.removeChannel(ch); };
  }, [channel]);
  return { list, error };
}

export interface RankRow { rank: number; name: string; matches_won: number }

/** Top players and your own rank. */
export function useRanking(limit = 10) {
  const [rows, setRows] = useState<RankRow[] | null>(null);
  const [me, setMe] = useState<RankRow | null>(null);
  useEffect(() => {
    void Promise.all([supabase.rpc('leaderboard_top', { p_limit: limit }), supabase.rpc('my_rank')]).then(([top, mine]) => {
      setRows((top.data as RankRow[] | null) ?? []);
      setMe(((mine.data as RankRow[] | null) ?? [])[0] ?? null);
    });
  }, [limit]);
  return { rows, me };
}
