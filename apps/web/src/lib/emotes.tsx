import { useCallback, useEffect, useRef, useState } from 'react';
import { supabase } from './supabase';
import { rpc } from './api';

/** Same list as table_emote() in the database (patch-11). */
export const EMOJIS = ['👍', '👏', '😂', '😎', '😮', '😱', '😡', '😭', '🤔', '🙏', '💪', '🔥', '🎉', '💯', '👋', '🤝'] as const;
const SHOW_MS = 3500;

interface Bubble { emoji: string; key: number }

/** Emoji sent at this table, by seat, each shown for a few seconds. Only seated players receive them (RLS). */
export function useTableEmotes(tableId: string | undefined, mySeat: number) {
  const [bubbles, setBubbles] = useState<Record<number, Bubble>>({});
  const [error, setError] = useState('');
  const timers = useRef<Record<number, ReturnType<typeof setTimeout>>>({});

  const show = useCallback((seat: number, emoji: string) => {
    const key = Date.now() + Math.random();
    setBubbles(b => ({ ...b, [seat]: { emoji, key } }));
    clearTimeout(timers.current[seat]);
    timers.current[seat] = setTimeout(() => setBubbles(b => (b[seat]?.key === key ? (({ [seat]: _, ...rest }) => rest)(b) : b)), SHOW_MS);
  }, []);

  useEffect(() => {
    if (!tableId) return;
    const ch = supabase.channel('emotes:' + tableId)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'table_emotes', filter: `table_id=eq.${tableId}` },
        p => { const r = p.new as { seat: number; emoji: string }; if (r.seat !== mySeat) show(r.seat, r.emoji); })
      .subscribe();
    const all = timers.current;
    return () => { void supabase.removeChannel(ch); Object.values(all).forEach(clearTimeout); };
  }, [tableId, mySeat, show]);

  const send = useCallback(async (emoji: string) => {
    if (!tableId) return;
    setError('');
    show(mySeat, emoji);   // show mine right away
    try { await rpc('table_emote', { p_table: tableId, p_emoji: emoji }); }
    catch (e) { setError((e as Error).message); setTimeout(() => setError(''), 2500); }
  }, [tableId, mySeat, show]);

  return { bubbles, send, error };
}

/** The emoji floating next to a player's seat. */
export const EmojiBubble = ({ b }: { b?: Bubble }) => (b ? <span key={b.key} className="emo-bubble" aria-live="polite">{b.emoji}</span> : null);

/** Button that opens the emoji grid. */
export function EmojiPicker({ onPick, className = '' }: { onPick: (e: string) => void; className?: string }) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const close = (e: MouseEvent | TouchEvent) => { if (box.current && !box.current.contains(e.target as Node)) setOpen(false); };
    document.addEventListener('pointerdown', close);
    return () => document.removeEventListener('pointerdown', close);
  }, [open]);
  return (
    <div className={'emo-picker ' + className} ref={box}>
      <button className="emo-btn" aria-expanded={open} aria-label="Voye yon emoji" onClick={() => setOpen(!open)}>😊</button>
      {open && (
        <div className="emo-grid" role="menu" aria-label="Emoji">
          {EMOJIS.map(e => <button key={e} role="menuitem" onClick={() => { onPick(e); setOpen(false); }}>{e}</button>)}
        </div>
      )}
    </div>
  );
}
