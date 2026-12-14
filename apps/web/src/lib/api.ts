import { supabase } from './supabase';

/** Errors raised by the SQL functions, in Haitian Creole for players. */
const MESSAGES: Record<string, string> = {
  insufficient_tokens: 'Ou pa gen ase token.',
  account_suspended: 'Kont ou sispann. Kontakte sèvis kliyan.',
  self_excluded: 'Ou mete tèt ou an poz. Ou pa ka jwe pou kounye a.',
  invalid_stake: 'Miz la pa bon.',
  daily_limit: 'Ou rive nan limit miz ou pou jodi a.',
  table_unavailable: 'Tab sa a pa disponib.',
  already_seated: 'Ou deja chita sou tab sa a.',
  one_active_seat: 'Ou deja chita sou yon lòt tab.',
  table_full: 'Tab la plen.',
  match_started: 'Match la deja kòmanse. Miz yo bloke.',
  not_seated: 'Ou pa chita sou tab sa a.',
  not_your_turn: 'Se pa tou pa w.',
  illegal_move: 'Kou sa a pa posib.',
  cannot_draw: 'Ou pa ka pran domino kounye a.',
  sales_closed: 'Vant token poko louvri.',
  pack_unavailable: 'Pakè sa a pa disponib.',
  invalid_phone: 'Nimewo a pa bon. Mete +509 ak 8 chif.',
  too_many_payments: 'Twòp peman k ap tann. Tann yon ti moman.',
  ref_already_used: 'Referans sa a deja itilize.',
  invalid_ref: 'Referans lan pa bon.',
  payment_not_found: 'Peman an pa egziste.',
  payment_closed: 'Peman sa a deja fèmen.',
  ref_required: 'Pa gen referans pou peman sa a.',
  reason_required: 'Ou dwe bay yon rezon.',
  not_admin: 'Aksyon sa a se pou admin sèlman.',
  mfa_required: 'Ou dwe verifye kòd 2 etap la.',
  not_authenticated: 'Ou dwe konekte ankò.',
  invalid_limit: 'Valè a pa bon.',
  password_too_short: 'Modpas la dwe gen omwen 6 karaktè.',
  invalid_setting: 'Valè a pa bon.',
};

export class ApiError extends Error {}

export function friendly(message: string | undefined): string {
  const m = message ?? '';
  const code = Object.keys(MESSAGES).find(k => m.includes(k));
  if (code) return MESSAGES[code]!;
  if (/fetch|network/i.test(m)) return 'Pa gen koneksyon. Eseye ankò.';
  return 'Gen yon erè. Eseye ankò.';
}

/** Calls a Postgres function. Errors come back in Creole, ready to show. */
export async function rpc<T = unknown>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  if (!navigator.onLine) throw new ApiError('Ou pa gen entènèt. Tcheke koneksyon w.');
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw new ApiError(friendly(error.message));
  return data as T;
}

/** A random id kept on this phone, hashed in the database for fraud checks. */
export function deviceId() {
  try {
    let id = localStorage.getItem('tp_device');
    if (!id) { id = crypto.randomUUID(); localStorage.setItem('tp_device', id); }
    return id;
  } catch { return undefined; }
}
