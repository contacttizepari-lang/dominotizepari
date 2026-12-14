# Tize Pari

Haitian domino PWA with token stakes: create an account, get tokens, play 2 or 4 players,
the winner takes the pot. **Supabase is the only backend**: no Node server. See `PLAN.md`.

```
packages/engine   rules engine + board layout (shared with the web app, tested)
apps/web          React + Vite PWA (all screens + /admin), talks to Supabase only
supabase/         schema.sql (run once) and SQL tests
```

All game rules, money moves and checks run inside Postgres functions (`SECURITY DEFINER`,
using `auth.uid()`). The app only calls those functions (`rpc`) and listens with Realtime.

## 1. Set up Supabase (once)

1. **Database → Extensions**: enable **pg_cron** (it ends turns when a player's time runs out,
   even if everybody closed the app). Without it the app still ends turns while someone is watching.
2. **SQL Editor** → New query → paste all of `supabase/schema.sql` → **Run**. Safe to run again.
3. **Authentication → Providers → Email**: enabled, **"Confirm email" OFF** (no OTP / no code for now).
   Sign-ups stay open: the database trigger checks the name and the 18+ box on every new account.
4. **Authentication → Multi-Factor**: enable **TOTP** (required for the admin panel).
5. **Project Settings → API**: copy the Project URL and the `anon` (public) key.
   Never put the `service_role` key in the app.

## 2. Run locally

Node 22+.

```bash
npm install
cp .env.example apps/web/.env      # VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY
npm run dev                        # http://localhost:5173
```

Create your account in the app, then make yourself admin in the SQL Editor:

```sql
update public.profiles set role = 'admin' where name = 'YourName';
```

Open `/admin`, scan the QR code with an authenticator app, then set the MonCash/NatCash numbers,
the pack prices, and open sales.

Demo tokens for testing (never in production): `update settings set value = 'true' where key = 'demo_mode';`
Each new account then receives `demo_bonus` tokens. Use a separate Supabase project for testing.

## 3. Tests

```bash
npm test             # engine: 24 tests incl. 3 000 random matches
npm run typecheck
```

SQL tests run against a throwaway Postgres 15+ (never production):

```bash
createdb tize_test
psql tize_test -f supabase/tests/supabase_stub.sql   # fake auth schema + roles (test only)
psql tize_test -f supabase/schema.sql
psql tize_test -f supabase/tests/game_test.sql       # 80 matches, timer, money, admin, RLS
```

## 4. Deploy

- **Web app**: any static host (Vercel, Netlify, Cloudflare Pages). Build: `npm run build`,
  output `apps/web/dist`. Set the two `VITE_` variables. Add a SPA fallback to `index.html`.
- Backups: Supabase takes daily backups on paid plans; enable Point-in-Time Recovery for real money.

## Security model

- Players cannot write any table directly; RLS lets them read only their own profile, ledger,
  payments and hand. The stock and other players' hands are never readable.
- Balances change only through `_ledger_move` (row lock + guard trigger). Ledger, payment events
  and admin audit are append-only.
- Every move is checked in the database: right player, right turn, legal tile, version number.
  Settlement happens in the same transaction as the winning move, exactly once.
- One active seat per account (unique index); payment references are unique and confirmed once.
- Admin functions require `role = admin` **and** a TOTP-verified session (aal2).
- Internal functions (`_...`) cannot be called by players.

## Integrity check (run any time, must return 0 rows)

```sql
select p.id from public.profiles p left join public.ledger l on l.user_id = p.id
group by p.id, p.balance having p.balance <> coalesce(sum(l.delta), 0);
```
