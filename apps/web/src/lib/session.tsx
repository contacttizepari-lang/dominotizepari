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
  /** 'verify' = account created, the player must open the email link before logging in. */
  signup: (input: { name: string; email: string; phone: string; password: string; adult: boolean }) => Promise<'ok' | 'verify'>;
  resendConfirm: (email: string) => Promise<void>;
  /** "Bliye modpas": Supabase emails a link (Reset Password template) that opens /nouvo-modpas. */
  sendReset: (email: string) => Promise<void>;
  /** Sets a new password for the signed-in player (after opening the reset link). */
  updatePassword: (password: string) => Promise<void>;
  logout: () => Promise<void>;
}

const SessionCtx = createContext<Ctx | null>(null);

const AUTH_ERRORS: [RegExp, string][] = [
  [/invalid login credentials/i, 'Imèl oswa modpas la pa bon.'],
  [/already registered|already been registered/i, 'Imèl sa a gen yon kont deja.'],
  [/should be different|same.?password/i, 'Chwazi yon modpas ki diferan de ansyen an.'],
  [/password/i, 'Modpas la dwe gen omwen 6 karaktè.'],
  [/email.*invalid|invalid.*email/i, 'Imèl la pa bon.'],
  [/rate limit|too many/i, 'Twòp esè. Tann yon ti moman.'],
  [/not confirmed/i, 'Imèl ou poko verifye. Louvri imèl Tize Domino voye ba ou a epi klike sou bouton an (gade nan Spam tou).'],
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
    signup: async ({ name, email, phone, password, adult }) => {
      if (!adult) throw new Error('Ou dwe gen 18 an oswa plis pou w jwe.');
      const free = await rpc<boolean>('name_available', { p_name: name.trim() });
      if (!free) throw new Error('Non sa a deja pran oswa li pa bon (3 a 16 lèt oswa chif).');
      const tel = await rpc<string>('phone_available', { p_phone: phone });
      if (tel === 'invalid_phone') throw new Error('Nimewo telefòn nan pa bon. Mete 8 chif yo, egz: 3712 3456.');
      if (tel === 'phone_taken') throw new Error('Nimewo telefòn sa a deja sou yon lòt kont.');
      const { data, error } = await supabase.auth.signUp({
        email: email.trim(), password,
        options: { data: { name: name.trim(), adult: true, phone: phone.trim() }, emailRedirectTo: `${window.location.origin}/akey` },
      });
      if (error) throw new Error(authError(error.message));
      // With "Confirm email" ON, an email that already has an account comes back with no identities.
      if (data.user && Array.isArray(data.user.identities) && data.user.identities.length === 0) {
        throw new Error('Imèl sa a gen yon kont deja.');
      }
      if (!data.session) return 'verify';
      await rpc('record_login', { p_device: deviceId() ?? null }).catch(() => undefined);
      await refresh();
      return 'ok';
    },
    resendConfirm: async (email) => {
      const { error } = await supabase.auth.resend({
        type: 'signup', email: email.trim(), options: { emailRedirectTo: `${window.location.origin}/akey` },
      });
      if (error) throw new Error(authError(error.message));
    },
    sendReset: async (email) => {
      const { error } = await supabase.auth.resetPasswordForEmail(email.trim(), { redirectTo: `${window.location.origin}/nouvo-modpas` });
      if (error) throw new Error(authError(error.message));
    },
    updatePassword: async (password) => {
      const { error } = await supabase.auth.updateUser({ password });
      if (error) throw new Error(authError(error.message));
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
