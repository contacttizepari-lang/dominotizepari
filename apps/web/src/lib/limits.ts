// How many demo matches the player has left today (patch-14). Read-only: the database
// enforces the limits itself (demo_daily_limit / bot_daily_limit).
import { useCallback, useEffect, useState } from 'react';
import { rpc } from './api';
import { useSession } from './session';

export interface PlayLimits {
  pro: boolean;
  pro_until: string | null;
  demo_used: number;
  /** 0 = no limit (Pro, or limit turned off). */
  demo_limit: number;
  bot_used: number;
  bot_limit: number;
  demo_limit_base: number;
  bot_limit_base: number;
  badge_days: number;
  /** Demo refill already used this calendar month (patch-16), and when it opens again. */
  refill_used?: boolean;
  refill_next?: string;
}

export function usePlayLimits() {
  const { session, profile } = useSession();
  const [limits, setLimits] = useState<PlayLimits | null>(null);
  const load = useCallback(() => rpc<PlayLimits>('play_limits').then(setLimits).catch(() => undefined), []);
  // Reload when the balance or the badge changes (a match ended, the badge was bought).
  useEffect(() => { if (session) void load(); }, [session, load, profile?.demo_balance, profile?.pro_until]);
  return limits;
}

/** Matches left today, or null when there is no limit. */
export function left(used: number, limit: number) {
  return limit > 0 ? Math.max(0, limit - used) : null;
}
