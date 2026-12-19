# Tize Domino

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
psql tize_test -f supabase/tests/bazik_test.sql      # Bazik payments and withdrawals
psql tize_test -f supabase/tests/demo_test.sql       # demo wallet and demo tables
psql tize_test -f supabase/tests/friends_test.sql    # friends, online, table invitations
psql tize_test -f supabase/tests/profile_test.sql    # profile: photo path, name change, phone
psql tize_test -f supabase/tests/admin_send_test.sql # admin sends real or demo tokens
psql tize_test -f supabase/tests/online_test.sql     # everyone online, invite anyone, table emoji
psql tize_test -f supabase/tests/badge_test.sql      # Pro badge bought with Bazik, exactly once
psql tize_test -f supabase/tests/limits_bots_test.sql # daily demo limits, monthly badge, bots
psql tize_test -f supabase/tests/signup_webhook_test.sql # sign-up phone + webhook (pg_net stub)
psql tize_test -f supabase/tests/championship_test.sql # championships: entries, bracket, no-show, payouts, champion badge
```

## 4. Deploy

- **Web app**: any static host (Vercel, Netlify, Cloudflare Pages). Build: `npm run build`,
  output `apps/web/dist`. Set the two `VITE_` variables. Add a SPA fallback to `index.html`.
- Backups: Supabase takes daily backups on paid plans; enable Point-in-Time Recovery for real money.

## 5. MonCash otomatik ak retrè (Bazik)

Tout bagay sa yo FÈMEN pa defo. Pa louvri yo anvan ou teste nan sandbox.

1. **SQL**: kouri `supabase/patch-02-bazik.sql` nan SQL Editor (yon sèl fwa; li ka kouri ankò san danje).
2. **Edge Functions** (Supabase Dashboard → Edge Functions → Deploy a new function → Via Editor). Kreye 3 fonksyon, kole kòd chak `index.ts`:
   - `bazik-pay` ← `supabase/functions/bazik-pay/index.ts` (Verify JWT: ON)
   - `bazik-withdraw` ← `supabase/functions/bazik-withdraw/index.ts` (Verify JWT: ON)
   - `bazik-webhook` ← `supabase/functions/bazik-webhook/index.ts` (**Verify JWT: OFF**, Bazik pa gen kle Supabase; se siyati HMAC la ki pwoteje l)
3. **Secrets** (Edge Functions → Secrets). Pa janm mete kle sa yo nan app la, nan `.env`, ni nan chat:
   - `BAZIK_USER_ID`, `BAZIK_SECRET_KEY` (dashboard Bazik)
   - `BAZIK_WEBHOOK_SECRET` (whsec_…)
   - `BAZIK_ENV` = `sandbox` pou teste, `live` apre
   - `APP_URL` = adrès app la, egz `https://tize-pari.vercel.app` (san `/` nan fen)
4. **Webhook nan Bazik**: mete URL `https://<PROJECT>.supabase.co/functions/v1/bazik-webhook` pou evènman payment.* ak transfer.*.
5. **Louvri** (Admin → Paramèt):
   - `bazik_payments` = true → bouton "Peye ak MonCash" otomatik (NatCash rete manyèl).
   - `token_htg_rate` (HTG pou 1 token lè w ap retire), `withdraw_min_tokens`, `withdraw_max_tokens`, `withdraw_fee_percent`,
     `withdraw_auto_daily_htg` (retrè otomatik si total 24 è jwè a ≤ montan sa a; 0 = admin apwouve tout), epi `withdrawals_open` = true.
6. Admin → **Retrè**: apwouve/voye, refize (token yo retounen), Tcheke yon retrè "sending", fèmen l alamen apre ou verifye nan Bazik.

Garanti: token yo kredite yon sèl fwa pou chak peman (webhook la verifye siyati a epi re-tcheke lòd la nan Bazik); token yo bloke lè jwè a mande retrè, epi yo retounen yon sèl fwa si li pa pase; yon retrè pa ka voye 2 fwa.
Tès: `supabase/tests/bazik_test.sql` (menm jan ak game_test.sql).

## 6. Panèl admin (nouvo)

Kouri `supabase/patch-03-admin-stats.sql` nan SQL Editor pou chif ak grafik Apèsi yo parèt. Fonksyon sa yo LI done sèlman. San li, panèl la mache, men chif yo montre "—".

## 7. Paramèt admin (patch-04)

Kouri `supabase/patch-04-settings.sql` nan SQL Editor (apre patch-02 ak patch-03). Li fè chak paramèt aksepte "5%", "2,5", elatriye, li bay mesaj erè klè, epi yon move valè pa janm ka bloke jwèt la. Chanjman yo aplike touswit sou sèvè a. turn_seconds, reveal_seconds, two_player_draw ak kabes_same_ends aplike sou nouvo tab yo; rake_percent aplike sou match ki kòmanse apre.

## 8. Token demo ak token reyèl (patch-06)

Kouri `supabase/patch-06-demo.sql` nan SQL Editor (apre patch-05). Chak jwè gen 2 bous apa: **token reyèl** (`balance`, sa li achte, mize, genyen, retire) ak **token demo** (`demo_balance`, pou pratike). Yon tab demo (`game_tables.is_demo`) pran ak peye token demo sèlman: pa gen komisyon, match yo pa konte nan estatistik ak Top 10, epi token demo pa janm ka retire, achte, ajiste oswa melanje ak token reyèl. Chak nouvo kont resevwa `demo_bonus` token demo; jwè yo ka rechaje jiska kantite sa a yon fwa chak èdtan (`demo_refill`). Jwè ki te deja la yo resevwa token demo yo lè patch la kouri. Paramèt `demo_mode` pa sèvi ankò.

## 9. Zanmi, online ak envitasyon (patch-07)

Kouri `supabase/patch-07-friends.sql` nan SQL Editor (apre patch-06). Jwè yo ka chèche yon lòt jwè pa non, voye demand ami, aksepte oswa refize. Yon zanmi wè lè w online (app la di "m la" chak 45 segonn; ou online pandan 90 segonn apre sa), si w ap jwe, oswa si w ap tann sou yon tab. Moun ki pa zanmi w pa wè anyen. Lè w chita sou yon tab k ap tann, ou ka envite zanmi w; yo resevwa yon notifikasyon sou nenpòt paj, epi "Antre" chita yo sou tab la ak menm règ miz ak lobi a. Patch sa a pa touche token yo.

## 10. Pwofil jwè (patch-08)

Kouri `supabase/patch-08-profile.sql` nan SQL Editor (apre patch-07). Li kreye depo foto "avatars" nan Supabase Storage (1 MB maks, JPG/PNG/WEBP; app la retresi foto a 320×320 anvan l voye l), ak règ pou chak jwè ka ekri sèlman nan pwòp dosye pa l. Sou paj Pwofil la, jwè a ka mete yon foto, chanje non itilizatè l (yon fwa chak 30 jou, pa pandan l sou yon tab), vil li, yon ti mesaj (120 karaktè) ak nimewo telefòn li. Admin ka efase foto ak mesaj yon jwè nan Jwè yo ("Efase foto"). Foto yo piblik pou moun ki gen lyen an.

## 11. Admin voye token (patch-09)

Kouri `supabase/patch-09-admin-send.sql` nan SQL Editor (apre patch-08). Nan panèl admin lan, "Voye token": chèche jwè a pa non, imèl oswa telefòn, chwazi token reyèl oswa token demo, kantite a (1 a 1 000 000) ak yon rezon, epi konfime. Ou ka retire token reyèl tou. Bouton "Voye token" la sou chak liy nan paj Jwè yo tou. Chak voye ale nan ledger a ak nan odit la ak non admin lan.

## 12. Règ 2 kabès korije (patch-10)

Kouri `supabase/patch-10-kabes.sql` nan SQL Editor (apre patch-09). 2 kabès = dènye domino a pa yon doub, epi chak mwatye ale nan yon bout diferan (6/2 sou bout 6 ak 2). Si se yon sèl mwatye ki ka ale nan tou 2 bout yo (6/2 sou bout 2 ak 2), se yon tonbe. Paramèt `kabes_same_ends` la pa sèvi ankò.

## 13. Tout jwè online + emoji sou tab (patch-11)

Kouri `supabase/patch-11-online-emoji.sql` nan SQL Editor (apre patch-10). Sou paj Zanmi, onglè "Online" montre tout jwè ki online (menm si yo pa zanmi), ak bouton Envite / Antre sou tab li / Jwe ak li / + Zanmi. Nan sal datant tab la, ou ka envite zanmi oswa nenpòt jwè online. Yon jwè ka kache tèt li nan Pwofil ("Lòt jwè ka wè lè m online"). Moun ki pa zanmi w ka envite w sèlman lè w online. Pandan match la, bouton 😊 a voye youn nan 16 emoji; lòt jwè yo wè l bò plas ou pandan 3 segonn (1 chak 1,5 segonn, 15 pa minit maks).

## 14. Badj Jwè pwofesyonèl + valè HTG (patch-12)

1. Kouri `supabase/patch-12-badge.sql` nan SQL Editor (apre patch-11).
2. Re-deplwaye Edge Function `bazik-pay` (kòd nouvo a nan `supabase/functions/bazik-pay/index.ts`). `bazik-webhook` pa chanje.
3. Pri a: Admin → Pakè ak pri (oswa Paramèt) → "Pri badj Jwè pwofesyonèl" (500 HTG pa defo, 0 = pa an vant). Fòk "MonCash otomatik (Bazik)" limen.

Jwè a ale sou Pwofil (oswa Achte token) → "Vin Jwè pwofesyonèl" → paj `/badj` → "Achte badj la" → paj MonCash Bazik la. Lè webhook Bazik la konfime peman an, sèvè a mete badj la (yon sèl fwa, pa gen token ki bouje). Badj PRO a parèt bò non jwè a: pwofil, akèy, tab yo (sal datant ak match), lis tab yo, Zanmi/Online, Top 10, admin. Nan sal datant lan, tout jwè wè "Felisitasyon X!" pou chak Jwè pwofesyonèl, epi lè match la kòmanse yon fenèt felisitasyon parèt 4 segonn pou tout moun. Admin ka bay oswa retire badj la (Jwè yo → Bay badj / Retire badj, ak yon rezon, nan jounal admin lan).

Valè HTG: anba token reyèl yo (Akèy, ba anlè sou laptop, Istwa) gen "≈ X HTG". Li sèvi ak "HTG pou 1 token" (token_htg_rate, valè retrè a); si sa a se 0, li sèvi ak "Pri 1 token" (buy_htg_per_token). Si toude se 0, anyen pa parèt.

## 15. Verifikasyon imèl + efase kont tès (patch-13)

1. Supabase > Authentication > Sign In / Providers > Email: mete **Confirm email** ON. Mete modèl `supabase/email/confirm-signup.html` nan Authentication > Emails > Confirm signup.
2. Authentication > URL Configuration: Site URL = adrès Vercel ou a, epi ajoute `https://<adrès-vercel>/**` nan Redirect URLs.
3. Apre "Kreye kont la", jwè a wè paj "Verifye imèl ou" (ak bouton pou voye imèl la ankò). Li konekte sèlman apre li klike lyen an.
4. Kouri `supabase/patch-13-delete-user.sql` nan SQL Editor. Pou efase yon kont tès: `select public.delete_test_user('imel@egzanp.com');`
   Li refize admin yo ak nenpòt kont ki gen istwa lajan reyèl (sispann kont sa yo pito).

## 16. Limit demo, badj chak mwa, jwe kont bot (patch-14)

1. Kouri `supabase/patch-14-limits-bots.sql` nan SQL Editor (apre patch-13). Li kreye 3 bot (Bot Jak, Bot Mari, Bot Tidjo).
2. San badj: 5 pati demo ak moun + 5 pati kont bot pa jou (jou Ayiti, li rekòmanse a minwi). Yon pati konte lè l kòmanse; yon tab ou kite anvan l kòmanse pa konte. Tab ak token reyèl pa gen limit sa a.
3. Badj Jwè pwofesyonèl = chak mwa: yon peman bay 30 jou. Ou ka renouvle 7 jou anvan li fini; nouvo jou yo ajoute apre dat la. Moun ki te deja gen badj la jwenn 30 jou apati jou patch la kouri.
4. Jwè pwofesyonèl yo jwe san limit. Admin > Jwè > "Bay badj" = 1 mwa gratis.
5. Admin > Paramèt: `demo_daily_games`, `bot_daily_games` (0 = san limit), `badge_pro_days`, `bot_seconds`.
6. Lobby > Demo > "Jwe kont bot": match la kòmanse touswit, ak token demo sèlman. Bot yo pa parèt nan rechèch, zanmi, online ni Top 10.

## 17. Webhook nouvo kont + nimewo telefòn (patch-15)

1. Supabase > Database > Extensions: aktive **pg_net** (patch la eseye aktive l tou).
2. Kouri `supabase/patch-15-signup-webhook.sql` nan SQL Editor (apre patch-14).
3. Fòm "Kreye kont" la mande nimewo telefòn (+509 ak 8 chif). Li sere nan pwofil la; yon nimewo pa ka sou 2 kont.
4. Chak nouvo kont: baz done a voye yon POST JSON sou `signup_webhook_url` (Admin > Paramèt > Enskripsyon; vid = fèmen):
   `{ "event": "signup", "id", "name", "email", "phone": "+50937123456", "phone_local": "37123456", "created_at", "email_confirmed": false, "source": "Tize Domino" }`.
   Modpas la pa janm voye. Bot yo pa voye. Si webhook la pa reponn, kont lan kreye kanmenm.

## 18. Rechaj demo 1 fwa pa mwa + bouton "Envite moun" (patch-16)

1. Kouri `supabase/patch-16-demo-refill-month.sql` nan SQL Editor (apre patch-15).
2. "Rechaje token demo" mache yon sèl fwa chak mwa (mwa kalandriye, lè Ayiti). Token enskripsyon yo ak token admin voye pa konte. Apre rechaj la, bouton an montre dat pwochen rechaj la.
3. "Envite moun" (Akèy ak paj Zanmi): sou telefòn, meni pataje telefòn nan louvri touswit (WhatsApp, Facebook, Messenger, SMS…). Gen tou yon panèl ak lyen an pou kopye ak bouton pou rezo sosyal yo. Lyen an: `https://<adrès-app>/kont?envite=<non jwè a>`; paj "Kreye kont" la montre "X envite w". Anyen pa sere nan baz done a.

## 19. Chanpyona (patch-17)

1. Kouri `supabase/patch-17-championships.sql` nan SQL Editor (apre patch-16). Li mande pg_cron (deja aktive pou tab yo).
2. Admin > Chanpyona: non, 8 oswa 16 jwè, antre (token reyèl), pwen (oswa pati) pou genyen yon match, minit pou parèt, % platfòm (10 pa defo), dat limit enskripsyon (opsyonèl).
3. Jwè yo enskri nan paj /chanpyona: antre a soti nan kont reyèl yo touswit. Yo ka kite epi jwenn li tounen toutotan chanpyona a pa kòmanse.
4. Lè tout plas yo plen, admin nan peze **Start**: app la tire pè yo osaza epi louvri yon tab 2 jwè pou chak match. Ganyan an pase; tou pwochen an louvri otomatikman lè 2 match ki anvan l yo fini.
5. Sou tab la, chak jwè peze "Mwen la". Si youn pa parèt anvan tan an fini, li diskalifye epi lòt la pase. Si okenn pa parèt, app la tire youn osaza.
6. Lajan: pòt = tout antre yo. Platfòm lan kenbe % la, 2èm nan jwenn antre l tounen, ganyan an pran rès la (8 × 100 = 800: platfòm 80, 2èm 100, ganyan 620). Pa gen token ki bouje sou tab chanpyona yo menm.
7. Pa ranpli: admin peze **Anile** (oswa dat limit la rive) epi tout moun ranbouse. Admin ka anile yon chanpyona k ap jwe tou: tout moun jwenn antre yo tounen.
8. Nenpòt jwè ki konekte ka gade tab chanpyona yo (bouton "Gade" nan tablo a). Spektatè yo pa wè domino nan men jwè yo.

## 20. Badj Chanpyon (patch-18)

1. Kouri `supabase/patch-18-champion-badge.sql` nan SQL Editor (apre patch-17).
2. Ganyan yon chanpyona jwenn badj **CHANPYON** la otomatikman lè final la fini, pou 1 mwa (`champ_badge_days`, 30 jou). Si l genyen ankò pandan badj la aktif, yon lòt mwa ajoute sou dat la.
3. Badj la parèt bò non jwè a toupatou badj PRO a parèt (tab, Top 10, zanmi, admin), epi nan pwofil li ("Chanpyon jiska…").
4. Chanpyona ki te deja fini anvan patch la: ganyan an jwenn badj la pou 30 jou apre dat final la.

## 21. Sekirite: dwa tab chanpyona + header Vercel (patch-19)

1. Kouri `supabase/patch-19-champ-grants.sql` nan SQL Editor (apre patch-18). Jwè yo ka li tab `championships` sèlman; enskripsyon ak match yo pase sèlman nan fonksyon `champ_*` yo. Anyen pa chanje nan fason chanpyona a mache.
2. `vercel.json` (rasin ak `apps/web`) voye header sekirite yo: Content-Security-Policy, X-Frame-Options, X-Content-Type-Options, Referrer-Policy. Pèsonn pa ka mete sit la nan yon iframe.
3. CSP a pèmèt sèlman sit la menm ak pwojè Supabase `eejqmflureucewcmpqqg.supabase.co`. **Si ou chanje pwojè Supabase oswa ou ajoute yon sèvis deyò** (Google Analytics, Facebook Pixel, chat…), ajoute domèn li nan `Content-Security-Policy` nan de `vercel.json` yo, sinon li bloke.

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
group by p.id, p.balance, p.demo_balance
having p.balance <> coalesce(sum(l.delta) filter (where l.wallet = 'real'), 0)
    or p.demo_balance <> coalesce(sum(l.delta) filter (where l.wallet = 'demo'), 0);
```
