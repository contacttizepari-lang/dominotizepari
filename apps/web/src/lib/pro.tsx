// "Jwè pwofesyonèl" badge (who has it) and the HTG value of real tokens.
// Read-only: the badge is given by the server when the MonCash payment is confirmed.
import { useEffect, useMemo, useState } from 'react';
import { rpc } from './api';
import { fmt } from './format';
import { useSession } from './session';
import type { ShopInfo } from '../pages/Buy';

/** The badge is paid every month: active while pro_until is in the future. */
export function isPro(p?: { pro_until?: string | null } | null) {
  return !!p?.pro_until && Date.parse(p.pro_until) > Date.now();
}
/** Championship winner: "Chanpyon" badge for a month (patch-18). */
export function isChampion(p?: { champion_until?: string | null } | null) {
  return !!p?.champion_until && Date.parse(p.champion_until) > Date.now();
}
export function proEndText(p?: { pro_until?: string | null } | null) {
  return p?.pro_until ? new Date(p.pro_until).toLocaleDateString('fr-HT', { day: 'numeric', month: 'long', year: 'numeric' }) : '';
}

/* ---------- shop settings (HTG value, badge price), shared and cached ---------- */
let shopCache: { at: number; data: ShopInfo | null } | null = null;
let shopLoad: Promise<ShopInfo | null> | null = null;
const shopSubs = new Set<(s: ShopInfo | null) => void>();
function loadShop(force = false) {
  if (!force && shopCache && Date.now() - shopCache.at < 120_000) return Promise.resolve(shopCache.data);
  if (!shopLoad) {
    shopLoad = rpc<ShopInfo>('shop_info').catch(() => shopCache?.data ?? null).then(d => {
      shopCache = { at: Date.now(), data: d }; shopLoad = null;
      shopSubs.forEach(f => f(d));
      return d;
    });
  }
  return shopLoad;
}
export function useShop() {
  const { session } = useSession();
  const [shop, setShop] = useState<ShopInfo | null>(shopCache?.data ?? null);
  useEffect(() => {
    if (!session) return;
    shopSubs.add(setShop);
    void loadShop();
    const t = setInterval(() => { void loadShop(); }, 120_000);
    return () => { shopSubs.delete(setShop); clearInterval(t); };
  }, [session]);
  return shop;
}

/** HTG for one real token: the cash-out value (token_htg_rate), or the buying price if that is not set yet. */
export function htgPerToken(shop: ShopInfo | null) {
  const out = Number(shop?.token_htg_rate ?? 0);
  return out > 0 ? out : Number(shop?.buy_htg_per_token ?? 0);
}
export function htgText(tokens: number, rate: number) {
  const v = Math.round(tokens * rate * 100) / 100;
  return `≈ ${fmt(v)} HTG`;
}
/** "≈ 1 250 HTG" under a real-token balance. Nothing when no rate is set. */
export function HtgValue({ tokens, className = 'htg-value' }: { tokens: number | undefined; className?: string }) {
  const rate = htgPerToken(useShop());
  if (tokens == null || !(rate > 0)) return null;
  return <div className={className} title={`1 token = ${fmt(rate)} HTG`}>{htgText(tokens, rate)}</div>;
}

/* ---------- who has the Pro badge ---------- */
const TTL = 60_000;
type Flags = { pro: boolean; champ?: boolean; at: number };
const byId = new Map<string, Flags>();
const byName = new Map<string, Flags>();
let version = 0;
const subs = new Set<(v: number) => void>();
let queued: { ids: Set<string>; names: Set<string> } | null = null;

function flush() {
  const q = queued; queued = null;
  if (!q) return;
  const ids = [...q.ids].slice(0, 150), names = [...q.names].slice(0, 150);
  void rpc<{ ids: string[]; names: string[]; champ_ids?: string[]; champ_names?: string[] }>('pro_lookup', { p_ids: ids, p_names: names }).then(r => {
    const at = Date.now();
    const pi = new Set(r.ids ?? []), pn = new Set((r.names ?? []).map(n => n.toLowerCase()));
    const ci = new Set(r.champ_ids ?? []), cn = new Set((r.champ_names ?? []).map(n => n.toLowerCase()));
    ids.forEach(id => byId.set(id, { pro: pi.has(id), champ: ci.has(id), at }));
    names.forEach(n => byName.set(n, { pro: pn.has(n), champ: cn.has(n), at }));
    version++; subs.forEach(f => f(version));
  }).catch(() => undefined);
}
function want(ids: string[], names: string[]) {
  const now = Date.now();
  const ni = ids.filter(id => { const c = byId.get(id); return !c || now - c.at > TTL; });
  const nn = names.filter(n => { const c = byName.get(n); return !c || now - c.at > TTL; });
  if (!ni.length && !nn.length) return;
  if (!queued) { queued = { ids: new Set(), names: new Set() }; setTimeout(flush, 30); }
  ni.forEach(i => { queued!.ids.add(i); byId.set(i, { ...byId.get(i), pro: byId.get(i)?.pro ?? false, at: now }); });
  nn.forEach(n => { queued!.names.add(n); byName.set(n, { ...byName.get(n), pro: byName.get(n)?.pro ?? false, at: now }); });
}

/** Drops the cached answers (e.g. after an admin gives or removes a badge). */
export function forgetPros() { byId.clear(); byName.clear(); version++; subs.forEach(f => f(version)); }

/** Tells which of these players (by id and/or name) are Pro or Champion. Cached a minute, one request for many players. */
export function usePros(ids: (string | null | undefined)[] = [], names: (string | null | undefined)[] = []) {
  const { profile } = useSession();
  const [v, setV] = useState(version);
  const idKey = ids.filter(Boolean).join(','), nameKey = names.filter(Boolean).map(n => n!.toLowerCase()).join(',');
  useEffect(() => {
    subs.add(setV);
    const run = () => want(idKey ? idKey.split(',') : [], nameKey ? nameKey.split(',') : []);
    run();
    const t = setInterval(run, TTL);
    return () => { subs.delete(setV); clearInterval(t); };
  }, [idKey, nameKey, v]);
  return useMemo(() => {
    const me = isPro(profile) ? profile : null;
    const meC = isChampion(profile) ? profile : null;
    return {
      id: (id?: string | null) => !!id && ((me?.id === id) || !!byId.get(id)?.pro),
      name: (n?: string | null) => !!n && ((me?.name.toLowerCase() === n.toLowerCase()) || !!byName.get(n.toLowerCase())?.pro),
      champId: (id?: string | null) => !!id && ((meC?.id === id) || !!byId.get(id)?.champ),
      champName: (n?: string | null) => !!n && ((meC?.name.toLowerCase() === n.toLowerCase()) || !!byName.get(n.toLowerCase())?.champ),
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [profile?.pro_until, profile?.champion_until, profile?.name, profile?.id, v]);
}

/** Small gold "PRO" badge shown next to a player's name. */
export function ProBadge({ big = false }: { big?: boolean }) {
  return (
    <span className={'pro-badge' + (big ? ' big' : '')} title="Jwè pwofesyonèl" aria-label="Jwè pwofesyonèl">
      <svg viewBox="0 0 24 24" width={big ? 16 : 11} height={big ? 16 : 11} aria-hidden>
        <path fill="currentColor" d="M12 2.5l2.9 5.9 6.5.9-4.7 4.6 1.1 6.5L12 17.3l-5.8 3.1 1.1-6.5L2.6 9.3l6.5-.9z" />
      </svg>
      {big ? 'Jwè pwofesyonèl' : 'PRO'}
    </span>
  );
}

/** Gold "CHANPYON" badge: won a championship, shown for a month. */
export function ChampionBadge({ big = false }: { big?: boolean }) {
  return (
    <span className={'champ-badge' + (big ? ' big' : '')} title="Chanpyon Tize Domino" aria-label="Chanpyon">
      <svg viewBox="0 0 24 24" width={big ? 16 : 11} height={big ? 16 : 11} aria-hidden>
        <path fill="currentColor" d="M7 3h10v2h3v3a4 4 0 01-4 4h-.4A5 5 0 0113 14.9V18h3v3H8v-3h3v-3.1A5 5 0 018.4 12H8a4 4 0 01-4-4V5h3V3zm0 4H6v1a2 2 0 001 1.7V7zm10 0v2.7A2 2 0 0018 8V7h-1z" />
      </svg>
      {big ? 'Chanpyon' : 'CHANPYON'}
    </span>
  );
}

/** Both badges after a name (leading space included). */
export function PlayerBadges({ pro, champ }: { pro?: boolean; champ?: boolean }) {
  if (!pro && !champ) return null;
  return <>{champ && <> <ChampionBadge /></>}{pro && <> <ProBadge /></>}</>;
}

const cheerText = (names: string[], me?: string | null) => {
  const who = names.map(n => (me && n.toLowerCase() === me.toLowerCase() ? `${n} (ou)` : n));
  return who.length === 1 ? who[0]! : `${who.slice(0, -1).join(', ')} ak ${who[who.length - 1]}`;
};

/** Waiting room: everyone at the table sees a congratulation for each Pro player seated. */
export function ProCheer({ names, me }: { names: string[]; me?: string | null }) {
  if (!names.length) return null;
  return (
    <div className="pro-cheer" role="status">
      <span className="pro-cheer-icon" aria-hidden>🏆</span>
      <div>
        <div className="b">Felisitasyon {cheerText(names, me)}!</div>
        <div className="sub">{names.length === 1 ? 'Yon Jwè pwofesyonèl' : 'Jwè pwofesyonèl'} chita sou tab sa a. Bon chans tout moun!</div>
      </div>
      <ProBadge />
    </div>
  );
}

/** Start of the match: a short congratulation in front of everyone, once per table. */
export function ProWelcome({ tableId, round, names, seat }: { tableId: string; round: number; names: (string | null)[]; seat: number }) {
  const pro = usePros([], names);
  const pros = names.filter((n): n is string => !!n && pro.name(n));
  const key = 'pro-cheer:' + tableId;
  const [open, setOpen] = useState(false);
  const has = pros.length > 0;
  useEffect(() => {
    if (!has || (round ?? 1) > 1 || sessionStorage.getItem(key)) return;
    sessionStorage.setItem(key, '1');
    setOpen(true);
  }, [has, round, key]);
  useEffect(() => {
    if (!open) return;
    const t = setTimeout(() => setOpen(false), 4500);
    return () => clearTimeout(t);
  }, [open]);
  if (!open) return null;
  return (
    <div className="pro-welcome" role="status" onClick={() => setOpen(false)}>
      <div className="pro-welcome-card">
        <div className="pro-welcome-burst" aria-hidden>🎉</div>
        <ProBadge big />
        <div className="h2">Felisitasyon {cheerText(pros, names[seat])}!</div>
        <p>{pros.length === 1 ? 'Yon Jwè pwofesyonèl ap jwe nan match sa a.' : 'Jwè pwofesyonèl ap jwe nan match sa a.'} Bon match tout moun!</p>
      </div>
    </div>
  );
}
