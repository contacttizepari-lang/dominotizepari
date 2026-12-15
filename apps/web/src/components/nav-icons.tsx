import type { ReactNode } from 'react';

/** Menu icons, shared by the laptop side menu and the phone bottom bar (24×24, stroke). */
export const NAV_ICONS: Record<string, ReactNode> = {
  '/akey': <path d="M4 11l8-7 8 7v9h-5v-6H9v6H4z" />,
  '/jwe': <><rect x="4" y="4" width="16" height="16" rx="3" /><circle cx="9" cy="9" r="1.2" /><circle cx="15" cy="15" r="1.2" /><path d="M8 16l8-8" /></>,
  '/zanmi': <><circle cx="9" cy="8" r="3.2" /><path d="M3.5 19a5.5 5.5 0 0 1 11 0" /><circle cx="17" cy="9" r="2.5" /><path d="M15.5 14.2A4.5 4.5 0 0 1 21 18.5" /></>,
  '/top10': <><path d="M8 4h8v5a4 4 0 0 1-8 0V4z" /><path d="M8 6H5v1a3 3 0 0 0 3 3M16 6h3v1a3 3 0 0 1-3 3M12 13v4M8 20h8" /></>,
  '/pwofil': <><circle cx="12" cy="8" r="4" /><path d="M4.5 20a7.5 7.5 0 0 1 15 0" /></>,
};
