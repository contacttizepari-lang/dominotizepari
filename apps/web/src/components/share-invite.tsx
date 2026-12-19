// "Envite moun": invite people who are not on Tize Domino yet.
// Phone: opens the phone's own share menu (WhatsApp, Facebook, Messenger, SMS…) at once.
// Everywhere: a panel with the link to copy and buttons for the main social networks.
// Nothing is saved: the link only carries the inviter's player name (?envite=), shown on the sign-up page.
import { useEffect, useState } from 'react';
import { useSession } from '../lib/session';

export function inviteLink(name?: string | null) {
  const base = `${window.location.origin}/kont`;
  return name ? `${base}?envite=${encodeURIComponent(name)}` : base;
}
const inviteText = 'Vin jwe domino avè m sou Tize Domino! Kreye kont ou gratis epi jwenn token demo pou w pratike.';

const NETWORKS: { key: string; label: string; color: string; href: (url: string, text: string) => string }[] = [
  { key: 'whatsapp', label: 'WhatsApp', color: '#25D366', href: (u, t) => `https://wa.me/?text=${encodeURIComponent(`${t} ${u}`)}` },
  { key: 'facebook', label: 'Facebook', color: '#1877F2', href: u => `https://www.facebook.com/sharer/sharer.php?u=${encodeURIComponent(u)}` },
  { key: 'messenger', label: 'Messenger', color: '#A033FF', href: u => `fb-messenger://share/?link=${encodeURIComponent(u)}` },
  { key: 'telegram', label: 'Telegram', color: '#229ED9', href: (u, t) => `https://t.me/share/url?url=${encodeURIComponent(u)}&text=${encodeURIComponent(t)}` },
  { key: 'x', label: 'X', color: '#111111', href: (u, t) => `https://twitter.com/intent/tweet?text=${encodeURIComponent(t)}&url=${encodeURIComponent(u)}` },
  { key: 'sms', label: 'SMS', color: '#0C2F68', href: (u, t) => `sms:?&body=${encodeURIComponent(`${t} ${u}`)}` },
  { key: 'email', label: 'Imèl', color: '#5171FF', href: (u, t) => `mailto:?subject=${encodeURIComponent('Vin jwe domino sou Tize Domino')}&body=${encodeURIComponent(`${t}\n\n${u}`)}` },
];

export function InviteButton({ variant = 'card' }: { variant?: 'card' | 'button' }) {
  const { profile } = useSession();
  const [open, setOpen] = useState(false);
  const url = inviteLink(profile?.name);
  const canShare = typeof navigator !== 'undefined' && typeof navigator.share === 'function';

  const start = () => {
    setOpen(true);
    // Phone: the system share menu shows the social apps right away. Cancel = the panel stays open.
    if (canShare) void navigator.share({ title: 'Tize Domino', text: inviteText, url }).catch(() => undefined);
  };

  const btn = <button className="btn v3 invite-btn" onClick={start}><InviteIcon />Envite moun</button>;
  return (
    <>
      {variant === 'card' ? (
        <section className="invite-card3">
          <div className="grow">
            <b>Envite moun ou konnen</b>
            <span>Voye lyen an bay zanmi w sou WhatsApp, Facebook oswa lòt rezo, pou yo vin jwe avè w.</span>
          </div>
          {btn}
        </section>
      ) : btn}
      {open && <InviteSheet url={url} canShare={canShare} onClose={() => setOpen(false)} />}
    </>
  );
}

function InviteSheet({ url, canShare, onClose }: { url: string; canShare: boolean; onClose: () => void }) {
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    const esc = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose(); };
    addEventListener('keydown', esc);
    return () => removeEventListener('keydown', esc);
  }, [onClose]);
  const copy = async () => {
    try { await navigator.clipboard.writeText(url); }
    catch {
      const i = document.getElementById('invite-url') as HTMLInputElement | null;
      i?.select(); document.execCommand?.('copy');
    }
    setCopied(true); setTimeout(() => setCopied(false), 2500);
  };
  return (
    <div className="invite-backdrop" role="presentation" onClick={onClose}>
      <div className="invite-sheet" role="dialog" aria-modal="true" aria-labelledby="invite-title" onClick={e => e.stopPropagation()}>
        <div className="row-between">
          <h2 id="invite-title" className="h2">Envite moun</h2>
          <button className="link-btn" onClick={onClose}>Fèmen</button>
        </div>
        <p className="muted">Pataje lyen sa a. Moun nan ap tonbe sou paj "Kreye kont" la, epi l ap wè se ou ki envite l.</p>
        <div className="invite-link">
          <input id="invite-url" readOnly value={url} onFocus={e => e.currentTarget.select()} aria-label="Lyen envitasyon" />
          <button className="btn v3" onClick={copy}>{copied ? 'Kopye ✓' : 'Kopye'}</button>
        </div>
        <div className="invite-nets">
          {NETWORKS.map(n => (
            <a key={n.key} href={n.href(url, inviteText)} target="_blank" rel="noopener noreferrer" style={{ ['--net' as string]: n.color }}>
              <i aria-hidden="true">{n.label[0]}</i><span>{n.label}</span>
            </a>
          ))}
        </div>
        {canShare && (
          <button className="btn navy-outline" onClick={() => void navigator.share({ title: 'Tize Domino', text: inviteText, url }).catch(() => undefined)}>
            Lòt aplikasyon…
          </button>
        )}
      </div>
    </div>
  );
}

const InviteIcon = () => (
  <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
    <circle cx="9" cy="8" r="3.5" /><path d="M2.5 20c.8-3.6 3.4-5.5 6.5-5.5s5.7 1.9 6.5 5.5M19 8v6M16 11h6" />
  </svg>
);
