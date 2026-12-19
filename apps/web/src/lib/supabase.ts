import { createClient } from '@supabase/supabase-js';

// Public anon key only. It can read the signed-in player's own rows (RLS) and nothing else.
export const supabase = createClient(import.meta.env.VITE_SUPABASE_URL, import.meta.env.VITE_SUPABASE_ANON_KEY, {
  auth: { persistSession: true, autoRefreshToken: true },
});

export interface Profile {
  id: string;
  name: string;
  phone: string | null;
  balance: number;
  /** Practice tokens for demo tables. Never mixed with real tokens. */
  demo_balance: number;
  role: 'player' | 'admin';
  matches_played: number;
  matches_won: number;
  kabes_count: number;
  tokens_staked: number;
  tokens_won: number;
  daily_stake_limit: number | null;
  avatar_path?: string | null;
  city?: string | null;
  bio?: string | null;
  name_changed_at?: string | null;
  show_online?: boolean;
  /** Set when the player bought (or was given) the "Jwè pwofesyonèl" badge. */
  pro_since?: string | null;
  /** End of the paid Pro month (patch-14). The badge is active while this date is in the future. */
  pro_until?: string | null;
  /** End of the "Chanpyon" badge month after winning a championship (patch-18). */
  champion_until?: string | null;
  champion_wins?: number;
  created_at?: string;
  self_excluded_until: string | null;
}
