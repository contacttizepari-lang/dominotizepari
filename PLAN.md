# Tize Pari — Plan

Haitian domino PWA with token stakes. Source of truth: `tize-pari-kit/TizePari-MASTER-PROMPT.md`
and the 11 mockups. User-facing text is Haitian Creole; code and docs are English.

## Architecture (Supabase only, decided by the owner for the first months)

```
 Phone (PWA, React) ──supabase-js──► Supabase
   reads: own profile/ledger/payments/hand (RLS), public table state
   writes: only RPC calls to SECURITY DEFINER functions (auth.uid())
   live: Realtime on game_tables, game_hands (own row), profiles (own row)
                                     Postgres: rules engine, ledger, escrow, payments, admin
                                     pg_cron: game_tick_all() every 5 s
```

- **packages/engine** — reference rules engine and board layout (TypeScript, 24 tests). The app uses it for
  the layout and to enable legal tiles; the database re-checks every move.
- **supabase/schema.sql** — the real game engine in PL/pgSQL (port of the TS engine), tables, RLS, grants,
  Realtime publication and the cron job.
- **apps/web** — React + Vite + vite-plugin-pwa. Static hosting only.

### How the game runs without a server
- Moves: `game_play`, `game_draw` lock the table row, validate, update state. Winning move settles the pot in the same transaction.
- Hidden information: hands in `game_hands` (owner-only RLS), stock in `game_stock` (no access).
- Timer: `deadline` is stored on the table. Every seated app calls `game_tick` when it expires; the DB checks
  the clock and auto-plays (draw until playable, then first legal tile). `pg_cron` is the safety net.
- Round end: hands revealed in `result` for 8 s, then the next `game_tick` deals.
- Disconnects: nothing to do; the timer plays for absent players, and the app reloads state on reconnect.

## Data model

| Table | Purpose | Client access |
|---|---|---|
| `profiles` | name, 18+, role, **balance** (CHECK ≥ 0), stats, limits | read own row |
| `ledger` | append-only token movements | read own rows |
| `game_tables` | public state of each table (chain, scores, counts, turn, deadline, result) | read all |
| `table_seats` | escrow per seat; one active seat per account | read own |
| `game_hands` | one hand per seat | read own |
| `game_stock` | remaining tiles | none |
| `token_packs` | 100 / 500 / 1 000 tokens, admin-set HTG price | read active |
| `payments`, `payment_events` | manual payments; reference unique; credited once | read own payments |
| `settings`, `admin_audit`, `login_events`, `fraud_flags` | config, audit, fair-play | none |

## Phases and status

| # | Phase | Status |
|---|---|---|
| 1 | Foundation: schema, design tokens, PWA shell, e-mail auth, 18+ | done |
| 2 | Engine: TS reference + SQL port | done (24 TS tests; 80 full SQL matches in `game_test.sql`) |
| 3 | Real-time play: lobby, invite link, timer, reconnection, table screen | done (Realtime + game_tick) |
| 4 | Tokens: ledger, escrow, settlement, history | done (SQL tests + concurrent-join race) |
| 5 | Home, stats, Top 10, rules | done |
| 6 | Manual payments and admin panel (2FA) | done; provider APIs not implemented |
| 7 | Hardening and deployment | README guide; not yet run against the real Supabase project; no Playwright E2E yet |

## Deviations from the master prompt (owner decisions)

1. No Node/Socket.IO server: Supabase only (owner, 2026-12-13). Real-time via Supabase Realtime.
2. Sign-up and login with **e-mail + password**, no OTP / e-mail confirmation for now. Phone is asked only for payments.
   Passwords are hashed by Supabase Auth (bcrypt), not argon2id.
3. Password recovery = admin reset in `/admin`.
4. MonCash/NatCash API integration would need an Edge Function (still Supabase). Until then: manual confirmation.
5. Rate limiting relies on Supabase Auth limits plus per-function limits (payments, login events).

## Open decisions (§14) — defaults in use

| Question | Default in code | Where to change |
|---|---|---|
| Withdrawals (cash-out)? | Not built. Ledger kind `withdrawal` reserved | — |
| HTG price of 100 / 500 / 1 000 tokens | Not set; sales closed until admin sets prices and `sales_open` | Admin → Pakè ak pri |
| 2 players: draw or pass? | Draw | Admin → Paramèt `two_player_draw` |
| Same number on both ends + matching non-double last tile = 2 kabès? | Yes | Admin → Paramèt `kabes_same_ends` |
| Min / max stake | 1 / 1 000 000 | Admin → Paramèt |
| Phone verification / recovery | Admin reset only | — |
| Commission | 0 % | Admin → Paramèt `rake_percent` |
| MonCash / NatCash API | Manual confirmation (reference + admin approval) | needs merchant keys + an Edge Function |

## Payments

Manual flow, all in SQL: `payment_create` (pack, provider, phone) → player pays the merchant number shown →
`payment_submit_ref` → admin checks the merchant account and calls `admin_payment_confirm` (credits once) or
`admin_payment_reject`. Prices and merchant numbers are admin settings; nothing is hard-coded.

## Launch checklist (owner)
- Confirm with the Loterie de l'État Haïtien (LEH) or a lawyer whether selling tokens for real-money play needs authorization.
- Publish terms of use and a privacy policy in Creole; 18+ only.
- Self-exclusion and daily stake limit are available in Pwofil → "Jwe ak responsablite".
- Keep `demo_mode` false in production. Enable Supabase daily backups (PITR on paid plans).
