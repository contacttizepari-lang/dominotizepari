import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from 'react';
import type { Session } from '@supabase/supabase-js';
import { supabase, type Profile } from './supabase';
import { deviceId, rpc } from './api';

interface Ctx {
  session: Session | null;
  profile: Profile | null;
  loading: boolean;
  refresh: () => Promise<void>;
  login: (email: string, password: string) => Promise<void>;
  signup: (input: { name: string; email: string; password: string; adult: boolean }) => Promise<void>;
  logout: () => Promise<void>;
}

const SessionCtx = createContext<Ctx | null>(null);

const AUTH_ERRORS: [RegExp, string][] = [
  [/invalid login credentials/i, 'Imèl oswa modpas la pa bon.'],
  [/already registered|already been registered/i, 'Imèl sa a gen yon kont deja.'],
  [/password/i, 'Modpas la dwe gen omwen 6 karaktè.'],
  [/email.*invalid|invalid.*email/i, 'Imèl la pa bon.'],
  [/rate limit|too many/i, 'Twòp esè. Tann yon ti moman.'],
  [/not confirmed/i, 'Imèl la poko konfime.'],
];
const authError = (m: string) => AUTH_ERRORS.find(([r]) => r.test(m))?.[1] ?? 'Nou pa t ka konekte ou. Eseye ankò.';

export function SessionProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const [loading, setLoading] = useState(true);

  const refresh = useCallback(async () => {
    const { data } = await supabase.from('profiles').select('*').maybeSingle();
    setProfile(data ? ({ ...data, balance: Number(data.balance), demo_balance: Number(data.demo_balance ?? 0) } as Profile) : null);
  }, []);

  useEffect(() => {
    supabase.auth.getSession().then(async ({ data }) => {
      setSession(data.session);
      if (data.session) await refresh();
      setLoading(false);
    });
    const { data: sub } = supabase.auth.onAuthStateChange((_e, s) => {
      setSession(s);
      if (!s) setProfile(null);
    });
    return () => sub.subscription.unsubscribe();
  }, [refresh]);

  // Live balance: the profile row is in the Realtime publication (owner only, via RLS).
  const uid = session?.user.id;
  useEffect(() => {
    if (!uid) return;
    const ch = supabase.channel('me:' + uid)
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'profiles', filter: `id=eq.${uid}` }, () => { void refresh(); })
      .subscribe();
    return () => { void supabase.removeChannel(ch); };
  }, [uid, refresh]);

  const value = useMemo<Ctx>(() => ({
    session, profile, loading, refresh,
    login: async (email, password) => {
      const { error } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
      if (error) throw new Error(authError(error.message));
      await rpc('record_login', { p_device: deviceId() ?? null }).catch(() => undefined);
      await refresh();
    },
    signup: async ({ name, email, password, adult }) => {
      if (!adult) throw new Error('Ou dwe gen 18 an oswa plis pou w jwe.');
      const free = await rpc<boolean>('name_available', { p_name: name.trim() });
      if (!free) throw new Error('Non sa a deja pran oswa li pa bon (3 a 16 lèt oswa chif).');
      const { data, error } = await supabase.auth.signUp({
        email: email.trim(), password, options: { data: { name: name.trim(), adult: true } },
      });
      if (error) throw new Error(authError(error.message));
      if (!data.session) throw new Error('Kont lan kreye. Konekte kounye a.');
      await rpc('record_login', { p_device: deviceId() ?? null }).catch(() => undefined);
      await refresh();
    },
    logout: async () => { await rpc('presence_off').catch(() => undefined); await supabase.auth.signOut(); setProfile(null); },
  }), [session, profile, loading, refresh]);

  return <SessionCtx.Provider value={value}>{children}</SessionCtx.Provider>;
}

export function useSession() {
  const c = useContext(SessionCtx);
  if (!c) throw new Error('SessionProvider missing');
  return c;
}
