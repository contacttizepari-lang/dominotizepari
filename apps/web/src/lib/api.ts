import { supabase } from './supabase';

/** Errors raised by the SQL functions, in Haitian Creole for players. */
const MESSAGES: Record<string, string> = {
  insufficient_tokens: 'Ou pa gen ase token reyèl.',
  insufficient_demo_tokens: 'Ou pa gen ase token demo. Peze "Rechaje token demo".',
  demo_refill_wait: 'Ou deja rechaje token demo ou mwa sa a. Ou ka rechaje ankò premye jou mwa pwochen an.',
  demo_off: 'Token demo yo pa disponib pou kounye a.',
  demo_wallet_only_for_games: 'Token demo yo sèvi sèlman pou jwe sou tab demo.',
  account_suspended: 'Kont ou sispann. Kontakte sèvis kliyan.',
  self_excluded: 'Ou mete tèt ou an poz. Ou pa ka jwe pou kounye a.',
  invalid_stake: 'Miz la pa bon.',
  invalid_target: 'Objektif la pa bon: 1 a 15 pati, oswa 5 a 200 pwen.',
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
  badge_already_owned: 'Badj ou a toujou aktif. Ou ka renouvle l 7 jou anvan li fini.',
  demo_daily_limit: 'Ou rive nan limit pati demo pou jodi a. Pran badj Jwè pwofesyonèl la pou jwe san limit, oswa tounen demen.',
  bot_daily_limit: 'Ou rive nan limit pati ak bot pou jodi a. Pran badj Jwè pwofesyonèl la pou jwe san limit, oswa tounen demen.',
  bots_unavailable: 'Bot yo pa disponib pou kounye a.',
  badge_unavailable: 'Badj la pa an vant pou kounye a.',
  not_admin: 'Aksyon sa a se pou admin sèlman.',
  mfa_required: 'Ou dwe verifye kòd 2 etap la.',
  not_authenticated: 'Ou dwe konekte ankò.',
  invalid_limit: 'Valè a pa bon.',
  password_too_short: 'Modpas la dwe gen omwen 6 karaktè.',
  invalid_setting: 'Valè a pa bon.',
  withdrawals_closed: 'Retrè poko louvri. Tounen pita.',
  withdraw_too_small: 'Kantite a twò piti pou yon retrè.',
  withdraw_too_big: 'Kantite a twò gwo pou yon sèl retrè.',
  name_required: 'Mete non ak siyati ki sou kont MonCash / NatCash la.',
  withdrawal_pending: 'Ou gen yon retrè k ap trete deja. Tann li fini.',
  withdrawal_closed: 'Retrè sa a deja fèmen.',
  withdrawal_too_recent: 'Tann 10 minit anvan ou fèmen retrè sa a alamen.',
  withdrawal_not_found: 'Retrè a pa egziste.',
  bazik_off: 'Peman otomatik MonCash poko louvri.',
  bazik_unavailable: 'MonCash pa reponn kounye a. Eseye ankò nan kèk minit.',
  not_allowed: 'Ou pa gen dwa fè sa.',
  custom_amount_off: 'Ou pa ka chwazi kantite token pou kounye a. Chwazi yon pakè.',
  buy_too_small: 'Kantite token sa a twò piti.',
  buy_too_big: 'Kantite token sa a twò gwo pou yon sèl peman.',
  setting_bool_expected: 'Valè a dwe wi oswa non.',
  setting_number_expected: 'Mete yon nonb sèlman (egz: 5).',
  setting_whole_number: 'Mete yon nonb antye, san vigil (egz: 5).',
  setting_out_of_range: 'Nonb sa a twò piti oswa twò gwo pou paramèt sa a.',
  setting_min_max: 'Minimòm lan pa ka pi gwo pase maksimòm lan.',
  player_not_found: 'Pa gen jwè ki gen non sa a.',
  cannot_friend_self: 'Ou pa ka voye demand ami bay tèt ou.',
  already_friends: 'Nou deja zanmi.',
  friend_request_pending: 'Ou deja voye yon demand bay jwè sa a.',
  friend_request_wait: 'Jwè sa a te refize demand ou. Tann 7 jou anvan w voye youn ankò.',
  friend_request_not_found: 'Demand ami sa a pa la ankò.',
  too_many_requests: 'Ou gen twòp demand ami k ap tann. Tann yo reponn.',
  too_many_friends: 'Ou rive nan limit zanmi yo (500).',
  not_friends: 'Ou ka envite zanmi w sèlman.',
  friend_already_at_table: 'Zanmi w lan deja chita sou tab sa a.',
  too_many_invites: 'Twòp envitasyon. Tann kèk minit.',
  invite_not_found: 'Envitasyon sa a pa la ankò.',
  invalid_name: 'Non an dwe gen 3 a 16 lèt oswa chif (espas ak _ aksepte).',
  name_taken: 'Non sa a deja pran. Chwazi yon lòt.',
  name_change_wait: 'Ou ka chanje non w yon fwa chak 30 jou.',
  name_change_at_table: 'Ou pa ka chanje non pandan w chita sou yon tab.',
  phone_taken: 'Nimewo sa a deja sou yon lòt kont.',
  invalid_avatar: 'Foto a pa bon. Eseye ankò.',
  player_offline: 'Jwè sa a pa online ankò. Ou ka envite l lè l tounen.',
  emoji_invalid: 'Emoji sa a pa disponib.',
  emoji_too_fast: 'Ralanti yon ti kras ak emoji yo.',
  championship_table: 'Sa pa posib sou yon tab chanpyona.',
  championship_match_pending: 'Ou gen yon match chanpyona k ap tann ou. Ale jwe l anvan.',
  championship_not_found: 'Chanpyona sa a pa egziste.',
  championship_closed: 'Enskripsyon chanpyona sa a fèmen.',
  championship_full: 'Chanpyona a plen.',
  championship_already_in: 'Ou deja enskri nan chanpyona sa a.',
  championship_not_in: 'Ou pa enskri nan chanpyona sa a.',
  championship_started: 'Chanpyona a deja kòmanse: ou pa ka kite l ankò.',
  championship_not_full: 'Tout plas yo dwe plen anvan ou lanse chanpyona a.',
  championship_name: 'Non chanpyona a dwe gen 3 a 60 karaktè.',
  championship_noshow: 'Tan pou parèt la dwe ant 1 ak 240 minit.',
  championship_date: 'Dat limit enskripsyon an dwe nan lavni.',
  invalid_size: 'Kantite jwè a pa bon.',
};

export class ApiError extends Error {}

export function friendly(message: string | undefined): string {
  const m = message ?? '';
  const code = Object.keys(MESSAGES).find(k => m.includes(k));
  if (code) return MESSAGES[code]!;
  if (/invalid input syntax/i.test(m)) return 'Valè a pa bon: mete yon nonb sèlman.';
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

/** Calls a Supabase Edge Function (Bazik). Errors come back in Creole, ready to show. */
export async function callFn<T = unknown>(name: string, body: Record<string, unknown>): Promise<T> {
  if (!navigator.onLine) throw new ApiError('Ou pa gen entènèt. Tcheke koneksyon w.');
  const { data, error } = await supabase.functions.invoke(name, { body });
  if (error) {
    let code = '';
    try {
      const ctx = (error as { context?: Response }).context;
      const body = await ctx?.json();
      code = String(body?.error ?? '');
      console.warn(`[${name}]`, ctx?.status, JSON.stringify(body));   // details for the admin (F12 → Console)
    } catch { /* no body */ }
    throw new ApiError(friendly(code || error.message));
  }
  return data as T;
}

/** Admin check before turning Bazik on: is the Edge Function deployed and are the keys right? */
export async function pingBazik(fn: 'bazik-pay' | 'bazik-withdraw'): Promise<string | null> {
  try {
    const r = await callFn<{ ok: boolean; missing: string[]; bazik_auth: boolean; env: string }>(fn, { ping: true });
    if (r.ok) return null;
    if (r.missing?.length) return `Sekrè sa yo manke nan Supabase (Edge Functions → Secrets): ${r.missing.join(', ')}.`;
    return 'Bazik refize kle yo (BAZIK_USER_ID / BAZIK_SECRET_KEY). Verifye yo nan dashboard Bazik la.';
  } catch {
    return `Edge Function "${fn}" pa reponn. Verifye ou deplwaye l nan Supabase (gade README, seksyon 5).`;
  }
}

/** A random id kept on this phone, hashed in the database for fraud checks. */
export function deviceId() {
  try {
    let id = localStorage.getItem('tp_device');
    if (!id) { id = crypto.randomUUID(); localStorage.setItem('tp_device', id); }
    return id;
  } catch { return undefined; }
}
