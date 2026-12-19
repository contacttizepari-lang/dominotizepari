-- =============================================================================
-- Tize Pari: full Supabase backend (no other server)
-- Run once in Supabase Dashboard → SQL Editor (paste everything, click Run).
-- Safe to run again (idempotent).
--
-- Everything runs inside Postgres:
--   * Accounts: Supabase Auth, e-mail + password.
--   * Game rules: SECURITY DEFINER functions (server-authoritative).
--   * Hidden hands: each hand is a row readable only by its owner (RLS);
--     the stock is in a table no client can read.
--   * Live updates: Supabase Realtime on game_tables and game_hands.
--   * 45 s turn timer: any player's app calls game_tick() when the time is up,
--     and pg_cron calls game_tick_all() every 5 seconds as a safety net.
--   * Money: append-only ledger, row locks, balance can never go negative,
--     balance can only change through _ledger_move. Players never write tables
--     directly: they can only call the public functions granted at the bottom.
-- =============================================================================

create extension if not exists citext;
create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- Types
-- ---------------------------------------------------------------------------
do $$ begin create type public.ledger_kind as enum ('purchase','stake','refund','win','adjust','demo','withdrawal');
exception when duplicate_object then null; end $$;
do $$ begin create type public.table_status as enum ('waiting','playing','finished','cancelled');
exception when duplicate_object then null; end $$;
do $$ begin create type public.match_mode as enum ('pati','pwen');
exception when duplicate_object then null; end $$;
do $$ begin create type public.finish_kind as enum ('tonbe','doub','kabes','bloke');
exception when duplicate_object then null; end $$;
do $$ begin create type public.seat_status as enum ('held','refunded','settled');
exception when duplicate_object then null; end $$;
do $$ begin create type public.payment_status as enum ('pending','submitted','confirmed','rejected','failed');
exception when duplicate_object then null; end $$;
do $$ begin create type public.payment_provider as enum ('moncash','natcash');
exception when duplicate_object then null; end $$;
do $$ begin create type public.user_role as enum ('player','admin');
exception when duplicate_object then null; end $$;

-- ---------------------------------------------------------------------------
-- Settings (admin-configurable, not readable by players)
-- ---------------------------------------------------------------------------
create table if not exists public.settings (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);
insert into public.settings(key, value) values
  ('rake_percent',      '0'),        -- platform commission %, 0 = winner takes all
  ('demo_mode',         'false'),    -- MUST stay false in production
  ('demo_bonus',        '1000'),     -- free test tokens per new account when demo_mode = true
  ('min_stake',         '1'),
  ('max_stake',         '1000000'),
  ('sales_open',        'false'),    -- open once pack prices are set
  ('turn_seconds',      '45'),
  ('reveal_seconds',    '8'),        -- hands shown at round end
  ('two_player_draw',   'true'),     -- 2 players: draw from the stock when stuck
  ('kabes_same_ends',   'true'),     -- no longer used (patch-10: each half must fit a different end)
  ('admin_require_mfa', 'true'),     -- admin functions require a TOTP-verified session
  ('moncash_number',    '""'),       -- merchant numbers shown to players (manual payments)
  ('natcash_number',    '""'),
  ('hash_salt',         to_jsonb(gen_random_uuid()::text))
on conflict (key) do nothing;

create or replace function public.setting_int(p_key text, p_default bigint)
returns bigint language sql stable security definer set search_path = public as $$
  select coalesce((select (value #>> '{}')::bigint from public.settings where key = p_key), p_default);
$$;
create or replace function public.setting_bool(p_key text, p_default boolean)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select (value #>> '{}')::boolean from public.settings where key = p_key), p_default);
$$;
create or replace function public.setting_text(p_key text, p_default text)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select value #>> '{}' from public.settings where key = p_key), p_default);
$$;

-- ---------------------------------------------------------------------------
-- Profiles
-- ---------------------------------------------------------------------------
create table if not exists public.profiles (
  id                   uuid primary key references auth.users(id) on delete cascade,
  name                 citext not null unique check (char_length(name) between 3 and 16 and name ~ '^[[:alnum:]_ ]+$'),
  phone                text unique check (phone is null or phone ~ '^\+509[0-9]{8}$'),
  is_adult             boolean not null check (is_adult),
  role                 public.user_role not null default 'player',
  balance              bigint not null default 0 check (balance >= 0),
  suspended            boolean not null default false,
  self_excluded_until  timestamptz,
  daily_stake_limit    bigint check (daily_stake_limit is null or daily_stake_limit > 0),
  matches_played       integer not null default 0,
  matches_won          integer not null default 0,
  kabes_count          integer not null default 0,
  tokens_staked        bigint  not null default 0,
  tokens_won           bigint  not null default 0,
  wins_reached_at      timestamptz,
  created_at           timestamptz not null default now()
);
create index if not exists profiles_leaderboard_idx on public.profiles (matches_won desc, wins_reached_at asc) where not suspended;

-- Profile created from sign-up metadata: { name, adult }.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_name  text := trim(coalesce(new.raw_user_meta_data->>'name', ''));
  v_adult boolean := coalesce((new.raw_user_meta_data->>'adult')::boolean, false);
begin
  if not v_adult then raise exception 'adult_required'; end if;
  if v_name !~ '^[[:alnum:]_ ]{3,16}$' then raise exception 'invalid_name'; end if;
  if exists (select 1 from public.profiles where name = v_name::citext) then raise exception 'name_taken'; end if;
  insert into public.profiles(id, name, is_adult) values (new.id, v_name, true);
  if public.setting_bool('demo_mode', false) and public.setting_int('demo_bonus', 0) > 0 then
    perform public._ledger_move(new.id, public.setting_int('demo_bonus', 0), 'demo', 'enskripsyon', null, null, 'Demo tokens', null);
  end if;
  return new;
end $$;

-- Lets the sign-up form check a name before creating the account.
create or replace function public.name_available(p_name text)
returns boolean language sql stable security definer set search_path = public as $$
  select trim(p_name) ~ '^[[:alnum:]_ ]{3,16}$' and not exists (select 1 from public.profiles where name = trim(p_name)::citext);
$$;

-- ---------------------------------------------------------------------------
-- Ledger (append-only) and the only way to move tokens
-- ---------------------------------------------------------------------------
create table if not exists public.ledger (
  id            bigint generated always as identity primary key,
  user_id       uuid not null references public.profiles(id),
  delta         bigint not null check (delta <> 0),
  balance_after bigint not null check (balance_after >= 0),
  kind          public.ledger_kind not null,
  ref           text,
  table_id      uuid,
  payment_id    uuid,
  note          text,
  actor_id      uuid,
  created_at    timestamptz not null default now()
);
create index if not exists ledger_user_idx on public.ledger (user_id, id desc);
create index if not exists ledger_table_idx on public.ledger (table_id);
create unique index if not exists ledger_purchase_once on public.ledger (payment_id) where kind = 'purchase';

create or replace function public.forbid_change()
returns trigger language plpgsql as $$
begin raise exception '% is append-only', tg_table_name; end $$;
drop trigger if exists ledger_no_update on public.ledger;
create trigger ledger_no_update before update or delete on public.ledger for each row execute function public.forbid_change();
drop trigger if exists ledger_no_truncate on public.ledger;
create trigger ledger_no_truncate before truncate on public.ledger for each statement execute function public.forbid_change();

create or replace function public._ledger_move(
  p_user uuid, p_delta bigint, p_kind public.ledger_kind, p_ref text,
  p_table uuid, p_payment uuid, p_note text, p_actor uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_bal bigint;
begin
  if p_delta = 0 then return (select balance from public.profiles where id = p_user); end if;
  select balance into v_bal from public.profiles where id = p_user for update;
  if not found then raise exception 'user_not_found'; end if;
  if v_bal + p_delta < 0 then raise exception 'insufficient_tokens'; end if;
  perform set_config('tize.ledger_ok', 'on', true);
  update public.profiles set balance = v_bal + p_delta where id = p_user;
  perform set_config('tize.ledger_ok', 'off', true);
  insert into public.ledger(user_id, delta, balance_after, kind, ref, table_id, payment_id, note, actor_id)
    values (p_user, p_delta, v_bal + p_delta, p_kind, p_ref, p_table, p_payment, p_note, p_actor);
  return v_bal + p_delta;
end $$;

-- A balance can only change inside _ledger_move.
create or replace function public.guard_balance()
returns trigger language plpgsql as $$
begin
  if new.balance is distinct from old.balance and coalesce(current_setting('tize.ledger_ok', true), '') <> 'on' then
    raise exception 'balance can only change through the ledger';
  end if;
  return new;
end $$;
drop trigger if exists profiles_guard_balance on public.profiles;
create trigger profiles_guard_balance before update on public.profiles for each row execute function public.guard_balance();
create or replace function public.guard_balance_insert()
returns trigger language plpgsql as $$ begin new.balance := 0; return new; end $$;
drop trigger if exists profiles_guard_balance_insert on public.profiles;
create trigger profiles_guard_balance_insert before insert on public.profiles for each row execute function public.guard_balance_insert();

-- ---------------------------------------------------------------------------
-- Game tables. Public state only: no hand and no stock here.
-- ---------------------------------------------------------------------------
create table if not exists public.game_tables (
  id              uuid primary key default gen_random_uuid(),
  created_by      uuid not null references public.profiles(id),
  size            smallint not null check (size in (2,4)),
  mode            public.match_mode not null,
  target          smallint not null,
  stake           bigint not null check (stake > 0),
  status          public.table_status not null default 'waiting',
  names           text[] not null default '{}',     -- player names by seat (null = free seat)
  pot             bigint not null default 0,
  prize           bigint,
  rake            bigint,
  -- live game state
  round           integer not null default 0,
  chain           jsonb not null default '[]',      -- [[a,b],...] oriented left to right
  first_idx       integer not null default 0,       -- index of the first tile placed (layout origin)
  turn            smallint,
  scores          integer[],
  kabes           integer[],
  counts          integer[],                         -- tiles in each hand
  stock_count     integer not null default 0,
  passes          integer not null default 0,
  passed          integer[] not null default '{}',  -- seats that passed since the last tile
  starter         smallint,
  opening         jsonb,                             -- tile that must open (first round / after tied block)
  deadline        timestamptz,                       -- turn timer
  result          jsonb,                             -- round result incl. revealed hands
  reveal_until    timestamptz,
  winner_seat     smallint,
  winner_id       uuid references public.profiles(id),
  finish          public.finish_kind,
  rematch_votes   integer[] not null default '{}',
  rematch_id      uuid,
  rematch_of      uuid references public.game_tables(id),
  -- rules snapshot (taken from settings at creation)
  two_player_draw boolean not null default true,
  kabes_same_ends boolean not null default true,
  turn_seconds    integer not null default 45,
  reveal_seconds  integer not null default 8,
  version         integer not null default 0,
  created_at      timestamptz not null default now(),
  started_at      timestamptz,
  ended_at        timestamptz,
  constraint game_tables_target_check check ((mode = 'pati' and target between 1 and 15) or (mode = 'pwen' and target between 5 and 200))
);
-- Custom targets (pati 1-15, pwen 5-200). Replaces the old fixed list on databases created before.
alter table public.game_tables drop constraint if exists game_tables_check;
alter table public.game_tables drop constraint if exists game_tables_target_check;
alter table public.game_tables add constraint game_tables_target_check
  check ((mode = 'pati' and target between 1 and 15) or (mode = 'pwen' and target between 5 and 200));
create index if not exists game_tables_status_idx on public.game_tables (status, created_at desc);

create table if not exists public.table_seats (
  table_id   uuid not null references public.game_tables(id),
  user_id    uuid not null references public.profiles(id),
  seat       smallint not null check (seat between 0 and 3),
  escrow     bigint not null check (escrow > 0),
  status     public.seat_status not null default 'held',
  kabes      integer not null default 0,
  joined_at  timestamptz not null default now(),
  primary key (table_id, user_id),
  unique (table_id, seat)
);
create unique index if not exists one_active_seat on public.table_seats (user_id) where status = 'held';
create index if not exists table_seats_user_idx on public.table_seats (user_id, joined_at desc);

-- Each hand is its own row: RLS lets only its owner read it.
create table if not exists public.game_hands (
  table_id uuid not null references public.game_tables(id) on delete cascade,
  seat     smallint not null,
  user_id  uuid not null references public.profiles(id),
  tiles    jsonb not null default '[]',
  primary key (table_id, seat)
);
create index if not exists game_hands_user_idx on public.game_hands (user_id);

-- The stock: no client can ever read it.
create table if not exists public.game_stock (
  table_id uuid primary key references public.game_tables(id) on delete cascade,
  tiles    jsonb not null default '[]'
);

-- ---------------------------------------------------------------------------
-- Rules engine (port of packages/engine, which has the reference tests)
-- ---------------------------------------------------------------------------
create or replace function public._legal(p_hand jsonb, p_chain jsonb, p_opening jsonb)
returns jsonb language plpgsql immutable as $$
declare v jsonb := '[]'; i int; a int; b int; e0 int; e1 int; n int := jsonb_array_length(p_chain);
begin
  if n > 0 then e0 := (p_chain->0->>0)::int; e1 := (p_chain->(n-1)->>1)::int; end if;
  for i in 0 .. jsonb_array_length(p_hand) - 1 loop
    a := (p_hand->i->>0)::int; b := (p_hand->i->>1)::int;
    if n = 0 then
      if p_opening is null or (a = (p_opening->>0)::int and b = (p_opening->>1)::int) then
        v := v || jsonb_build_array(jsonb_build_object('i', i, 'side', 'R'));
      end if;
    else
      if a = e0 or b = e0 then v := v || jsonb_build_array(jsonb_build_object('i', i, 'side', 'L')); end if;
      if a = e1 or b = e1 then v := v || jsonb_build_array(jsonb_build_object('i', i, 'side', 'R')); end if;
    end if;
  end loop;
  return v;
end $$;

create or replace function public._pips(p_hand jsonb)
returns int language sql immutable as $$
  select coalesce(sum((t->>0)::int + (t->>1)::int), 0)::int from jsonb_array_elements(p_hand) t;
$$;

create or replace function public._hand(p_table uuid, p_seat int)
returns jsonb language sql stable security definer set search_path = public as $$
  select tiles from public.game_hands where table_id = p_table and seat = p_seat;
$$;

-- Shuffle (crypto-random via gen_random_uuid) and deal a new round.
create or replace function public._deal(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; deck jsonb; s int; best int := -1; r int; h jsonb; k int; x jsonb;
begin
  select * into t from public.game_tables where id = p_table for update;
  if t.winner_seat is not null then raise exception 'match_over'; end if;
  select jsonb_agg(jsonb_build_array(a, b) order by gen_random_uuid()) into deck
    from generate_series(0, 6) a, generate_series(0, 6) b where b >= a;
  for s in 0 .. t.size - 1 loop
    select coalesce(jsonb_agg(e order by o), '[]') into h
      from jsonb_array_elements(deck) with ordinality as z(e, o) where o > s * 7 and o <= s * 7 + 7;
    update public.game_hands set tiles = h where table_id = p_table and seat = s;
  end loop;
  select coalesce(jsonb_agg(e order by o), '[]') into h
    from jsonb_array_elements(deck) with ordinality as z(e, o) where o > t.size * 7;
  if not (t.size = 2 and t.two_player_draw) then h := '[]'; end if;
  insert into public.game_stock(table_id, tiles) values (p_table, h)
    on conflict (table_id) do update set tiles = excluded.tiles;

  t.opening := null;
  if t.starter is null then
    -- highest double starts and must play it; otherwise the highest-pip tile
    for s in 0 .. t.size - 1 loop
      x := public._hand(p_table, s);
      for k in 0 .. jsonb_array_length(x) - 1 loop
        r := (case when x->k->>0 = x->k->>1 then 100 else 0 end) + (x->k->>0)::int + (x->k->>1)::int;
        if r > best then best := r; t.turn := s; t.opening := x->k; end if;
      end loop;
    end loop;
  else
    t.turn := t.starter;
  end if;

  update public.game_tables set
    round = round + 1, chain = '[]', first_idx = 0, passes = 0, passed = '{}', result = null, reveal_until = null,
    opening = t.opening, turn = t.turn, counts = array_fill(7, array[t.size]),
    stock_count = jsonb_array_length(h), deadline = now() + make_interval(secs => t.turn_seconds),
    version = version + 1
  where id = p_table;
end $$;

create or replace function public._settle(p_table uuid, p_winner_seat int, p_finish public.finish_kind)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_winner uuid; s record;
begin
  select * into t from public.game_tables where id = p_table for update;
  if t.status <> 'playing' then return; end if;                     -- exactly once
  select user_id into v_winner from public.table_seats where table_id = p_table and seat = p_winner_seat and status = 'held';
  update public.table_seats set status = 'settled' where table_id = p_table and status = 'held';
  if t.prize > 0 then perform public._ledger_move(v_winner, t.prize, 'win', 'match', p_table, null, null, null); end if;
  update public.game_tables set status = 'finished', ended_at = now(), winner_seat = p_winner_seat, winner_id = v_winner,
    finish = p_finish, deadline = null, reveal_until = null, version = version + 1 where id = p_table;
  update public.profiles set matches_won = matches_won + 1, tokens_won = tokens_won + t.prize, wins_reached_at = now()
    where id = v_winner;
  for s in select ts.user_id, ts.seat from public.table_seats ts where ts.table_id = p_table loop
    if coalesce(t.kabes[s.seat + 1], 0) > 0 then
      update public.profiles set kabes_count = kabes_count + t.kabes[s.seat + 1] where id = s.user_id;
      update public.table_seats set kabes = t.kabes[s.seat + 1] where table_id = p_table and user_id = s.user_id;
    end if;
  end loop;
  perform public._flag_repeat_winner(p_table, v_winner);
end $$;

create or replace function public._end_round(p_table uuid, p_winner int, p_reason public.finish_kind)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_gained int := 0; v_hands jsonb := '[]'; v_totals jsonb := '[]'; s int;
  v_top int; v_second int; v_played int; v_match_winner int;
begin
  select * into t from public.game_tables where id = p_table for update;
  for s in 0 .. t.size - 1 loop
    v_hands := v_hands || jsonb_build_array(public._hand(p_table, s));
    v_totals := v_totals || to_jsonb(public._pips(public._hand(p_table, s)));
  end loop;
  if p_winner is not null then
    v_gained := case when t.mode = 'pwen' then
      case p_reason when 'tonbe' then 2 when 'doub' then 4 when 'kabes' then 8 else 4 end else 1 end;
    t.scores[p_winner + 1] := t.scores[p_winner + 1] + v_gained;
    if p_reason = 'kabes' then t.kabes[p_winner + 1] := t.kabes[p_winner + 1] + 1; end if;
    if t.mode = 'pwen' then
      if t.scores[p_winner + 1] >= t.target then v_match_winner := p_winner; end if;
    else
      select max(v) into v_top from unnest(t.scores) v;
      select v into v_second from unnest(t.scores) v order by v desc offset 1 limit 1;
      select sum(v) into v_played from unnest(t.scores) v;
      if v_top > v_second + greatest(0, t.target - v_played) then
        v_match_winner := array_position(t.scores, v_top) - 1;
      end if;
    end if;
  end if;
  update public.game_tables set scores = t.scores, kabes = t.kabes, starter = p_winner, deadline = null,
    result = jsonb_build_object('winner', p_winner, 'reason', p_reason, 'gained', v_gained, 'hands', v_hands, 'totals', v_totals),
    reveal_until = now() + make_interval(secs => t.reveal_seconds), version = version + 1
  where id = p_table;
  if v_match_winner is not null then perform public._settle(p_table, v_match_winner, p_reason); end if;
end $$;

create or replace function public._blocked(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; s int; v int; v_low int := 1000; v_win int; v_ties int := 0;
begin
  select * into t from public.game_tables where id = p_table;
  for s in 0 .. t.size - 1 loop
    v := public._pips(public._hand(p_table, s));
    if v < v_low then v_low := v; v_win := s; v_ties := 1; elsif v = v_low then v_ties := v_ties + 1; end if;
  end loop;
  perform public._end_round(p_table, case when v_ties = 1 then v_win else null end, 'bloke');
end $$;

-- Next seat; auto-pass anyone who can neither play nor draw.
create or replace function public._advance(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables;
begin
  loop
    select * into t from public.game_tables where id = p_table;
    if t.passes >= t.size then perform public._blocked(p_table); return; end if;
    t.turn := (t.turn + 1) % t.size;
    if jsonb_array_length(public._legal(public._hand(p_table, t.turn), t.chain, t.opening)) > 0 or t.stock_count > 0 then
      update public.game_tables set turn = t.turn, deadline = now() + make_interval(secs => t.turn_seconds), version = version + 1
        where id = p_table;
      return;
    end if;
    update public.game_tables set turn = t.turn, passes = passes + 1, passed = passed || t.turn::int where id = p_table;
  end loop;
end $$;

create or replace function public._play(p_table uuid, p_seat int, p_i int, p_side text)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; h jsonb; tile jsonb; a int; b int; n int; e0 int; e1 int; v_kabes boolean := false; nt jsonb;
begin
  select * into t from public.game_tables where id = p_table for update;
  if t.status <> 'playing' or t.result is not null or t.turn <> p_seat then raise exception 'not_your_turn'; end if;
  h := public._hand(p_table, p_seat);
  if not exists (select 1 from jsonb_array_elements(public._legal(h, t.chain, t.opening)) m
                 where (m->>'i')::int = p_i and m->>'side' = p_side) then
    raise exception 'illegal_move';
  end if;
  tile := h->p_i; a := (tile->>0)::int; b := (tile->>1)::int;
  n := jsonb_array_length(t.chain);
  if n > 0 then e0 := (t.chain->0->>0)::int; e1 := (t.chain->(n-1)->>1)::int; end if;
  -- 2 kabès is decided BEFORE the tile leaves the hand and the ends change.
  -- Each half must fit a DIFFERENT end: 6/2 on ends 6 and 2 is 2 kabès. If only one half
  -- fits both ends (6/2 on ends 2 and 2), it is a plain tonbe. A double is never 2 kabès.
  if jsonb_array_length(h) = 1 and a <> b and n > 0 then
    v_kabes := (a = e0 and b = e1) or (a = e1 and b = e0);
  end if;
  h := h - p_i;
  if n = 0 then
    t.chain := jsonb_build_array(jsonb_build_array(a, b));
  elsif p_side = 'L' then
    nt := case when b = e0 then jsonb_build_array(a, b) else jsonb_build_array(b, a) end;
    t.chain := jsonb_build_array(nt) || t.chain; t.first_idx := t.first_idx + 1;
  else
    nt := case when a = e1 then jsonb_build_array(a, b) else jsonb_build_array(b, a) end;
    t.chain := t.chain || jsonb_build_array(nt);
  end if;
  t.counts[p_seat + 1] := jsonb_array_length(h);
  update public.game_hands set tiles = h where table_id = p_table and seat = p_seat;
  update public.game_tables set chain = t.chain, first_idx = t.first_idx, counts = t.counts, opening = null,
    passes = 0, passed = '{}', version = version + 1 where id = p_table;
  if jsonb_array_length(h) = 0 then
    perform public._end_round(p_table, p_seat, case when v_kabes then 'kabes' when a = b then 'doub' else 'tonbe' end::public.finish_kind);
  else
    perform public._advance(p_table);
  end if;
end $$;

create or replace function public._draw(p_table uuid, p_seat int)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; h jsonb; st jsonb;
begin
  select * into t from public.game_tables where id = p_table for update;
  h := public._hand(p_table, p_seat);
  if t.status <> 'playing' or t.result is not null or t.turn <> p_seat or t.stock_count = 0
     or jsonb_array_length(public._legal(h, t.chain, t.opening)) > 0 then
    raise exception 'cannot_draw';
  end if;
  select tiles into st from public.game_stock where table_id = p_table for update;
  h := h || jsonb_build_array(st->-1);
  st := st - (-1);
  update public.game_stock set tiles = st where table_id = p_table;
  update public.game_hands set tiles = h where table_id = p_table and seat = p_seat;
  t.counts[p_seat + 1] := jsonb_array_length(h);
  update public.game_tables set counts = t.counts, stock_count = jsonb_array_length(st), version = version + 1 where id = p_table;
  if jsonb_array_length(public._legal(h, t.chain, t.opening)) = 0 and jsonb_array_length(st) = 0 then
    update public.game_tables set passes = passes + 1, passed = passed || p_seat::int where id = p_table;
    perform public._advance(p_table);
  end if;
end $$;

-- Timer: auto-play an expired turn, or deal the next round after the reveal pause.
create or replace function public._tick(p_table uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare t public.game_tables; m jsonb; v_seat int;
begin
  select * into t from public.game_tables where id = p_table for update skip locked;
  if not found or t.status <> 'playing' then return false; end if;
  if t.result is not null then
    if t.reveal_until <= now() then perform public._deal(p_table); return true; end if;
    return false;
  end if;
  if t.deadline is null or t.deadline > now() then return false; end if;
  v_seat := t.turn;
  loop  -- draw until a tile fits or the stock is empty
    select * into t from public.game_tables where id = p_table;
    exit when t.result is not null or t.turn <> v_seat or t.stock_count = 0
      or jsonb_array_length(public._legal(public._hand(p_table, v_seat), t.chain, t.opening)) > 0;
    perform public._draw(p_table, v_seat);
  end loop;
  select * into t from public.game_tables where id = p_table;
  if t.result is null and t.turn = v_seat then
    m := public._legal(public._hand(p_table, v_seat), t.chain, t.opening)->0;
    if m is not null then perform public._play(p_table, v_seat, (m->>'i')::int, m->>'side'); end if;
  end if;
  return true;
end $$;

create or replace function public._seat_of(p_table uuid)
returns int language plpgsql stable security definer set search_path = public as $$
declare v int;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select seat into v from public.table_seats where table_id = p_table and user_id = auth.uid();
  if v is null then raise exception 'not_seated'; end if;
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- Public game API (called by the app with supabase.rpc)
-- ---------------------------------------------------------------------------
create or replace function public.game_play(p_table uuid, p_i int, p_side text)
returns void language plpgsql security definer set search_path = public as $$
begin perform public._play(p_table, public._seat_of(p_table), p_i, p_side); end $$;

create or replace function public.game_draw(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
begin perform public._draw(p_table, public._seat_of(p_table)); end $$;

-- Any app may call this when the countdown hits 0. The database checks the time itself.
create or replace function public.game_tick(p_table uuid)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return public._tick(p_table);
end $$;

-- Safety net run by pg_cron (players all offline).
create or replace function public.game_tick_all()
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select id from public.game_tables where status = 'playing'
             and ((result is null and deadline <= now()) or (result is not null and reveal_until <= now())) loop
    begin
      if public._tick(r.id) then n := n + 1; end if;
    exception when others then null;  -- one bad table must not stop the others
    end;
  end loop;
  return n;
end $$;

create or replace function public._check_can_stake(p_user uuid, p_stake bigint)
returns void language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_today bigint;
begin
  select * into p from public.profiles where id = p_user;
  if not found then raise exception 'user_not_found'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if p.self_excluded_until is not null and p.self_excluded_until > now() then raise exception 'self_excluded'; end if;
  if p_stake < public.setting_int('min_stake', 1) or p_stake > public.setting_int('max_stake', 1000000) then
    raise exception 'invalid_stake';
  end if;
  if p.daily_stake_limit is not null then
    select coalesce(-sum(delta) filter (where kind = 'stake'), 0) - coalesce(sum(delta) filter (where kind = 'refund'), 0)
      into v_today from public.ledger where user_id = p_user and created_at > now() - interval '24 hours';
    if v_today + p_stake > p.daily_stake_limit then raise exception 'daily_limit'; end if;
  end if;
end $$;

create or replace function public._seat_user(p_table uuid, p_user uuid, p_seat int)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_name text;
begin
  select * into t from public.game_tables where id = p_table for update;
  perform public._check_can_stake(p_user, t.stake);
  select name into v_name from public.profiles where id = p_user;
  perform public._ledger_move(p_user, -t.stake, 'stake', 'tab', p_table, null, null, null);
  insert into public.table_seats(table_id, user_id, seat, escrow) values (p_table, p_user, p_seat, t.stake);
  insert into public.game_hands(table_id, seat, user_id) values (p_table, p_seat, p_user)
    on conflict (table_id, seat) do update set user_id = excluded.user_id, tiles = '[]';
  t.names[p_seat + 1] := v_name;
  update public.game_tables set pot = pot + t.stake, names = t.names, version = version + 1 where id = p_table;
end $$;

create or replace function public._start(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_rake bigint;
begin
  select * into t from public.game_tables where id = p_table for update;
  v_rake := floor(t.pot * public.setting_int('rake_percent', 0) / 100.0);
  update public.game_tables set status = 'playing', started_at = now(), rake = v_rake, prize = t.pot - v_rake,
    scores = array_fill(0, array[t.size]), kabes = array_fill(0, array[t.size]), starter = null
  where id = p_table;
  update public.profiles p set matches_played = matches_played + 1, tokens_staked = tokens_staked + s.escrow
    from public.table_seats s where s.table_id = p_table and s.user_id = p.id;
  perform public._flag_shared_network(p_table);
  perform public._deal(p_table);
end $$;

create or replace function public._create_table(p_user uuid, p_size int, p_mode public.match_mode, p_target int, p_stake bigint, p_rematch_of uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if p_size not in (2, 4) then raise exception 'invalid_size'; end if;
  if p_target is null or not ((p_mode = 'pati' and p_target between 1 and 15) or (p_mode = 'pwen' and p_target between 5 and 200)) then
    raise exception 'invalid_target';
  end if;
  insert into public.game_tables(created_by, size, mode, target, stake, rematch_of, names,
      two_player_draw, kabes_same_ends, turn_seconds, reveal_seconds)
    values (p_user, p_size, p_mode, p_target, p_stake, p_rematch_of, array_fill(null::text, array[p_size]),
      public.setting_bool('two_player_draw', true), public.setting_bool('kabes_same_ends', true),
      public.setting_int('turn_seconds', 45), public.setting_int('reveal_seconds', 8))
    returning id into v_id;
  perform public._seat_user(v_id, p_user, 0);
  return v_id;
end $$;

create or replace function public.table_create(p_size int, p_mode public.match_mode, p_target int, p_stake bigint)
returns uuid language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return public._create_table(auth.uid(), p_size, p_mode, p_target, p_stake, null);
exception when unique_violation then raise exception 'one_active_seat';
end $$;

create or replace function public._join(p_table uuid, p_user uuid)
returns int language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_seat int; v_taken int;
begin
  select * into t from public.game_tables where id = p_table for update;
  if not found or t.status <> 'waiting' then raise exception 'table_unavailable'; end if;
  if exists (select 1 from public.table_seats where table_id = p_table and user_id = p_user) then raise exception 'already_seated'; end if;
  select min(s) into v_seat from generate_series(0, t.size - 1) s
    where s not in (select seat from public.table_seats where table_id = p_table);
  if v_seat is null then raise exception 'table_full'; end if;
  perform public._seat_user(p_table, p_user, v_seat);
  select count(*) into v_taken from public.table_seats where table_id = p_table and status = 'held';
  if v_taken = t.size then perform public._start(p_table); end if;
  return v_seat;
end $$;

create or replace function public.table_join(p_table uuid)
returns int language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return public._join(p_table, auth.uid());
exception when unique_violation then raise exception 'one_active_seat';
end $$;

-- Leave before the match starts: full refund.
create or replace function public.table_leave(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; s public.table_seats;
begin
  select * into t from public.game_tables where id = p_table for update;
  if not found then raise exception 'table_unavailable'; end if;
  if t.status <> 'waiting' then raise exception 'match_started'; end if;
  select * into s from public.table_seats where table_id = p_table and user_id = auth.uid() and status = 'held' for update;
  if not found then raise exception 'not_seated'; end if;
  perform public._ledger_move(s.user_id, s.escrow, 'refund', 'kite tab', p_table, null, null, null);
  delete from public.table_seats where table_id = p_table and user_id = s.user_id;
  delete from public.game_hands where table_id = p_table and seat = s.seat;
  t.names[s.seat + 1] := null;
  update public.game_tables set pot = pot - s.escrow, names = t.names, version = version + 1 where id = p_table;
  if not exists (select 1 from public.table_seats where table_id = p_table) then
    update public.game_tables set status = 'cancelled', ended_at = now() where id = p_table;
  end if;
end $$;

-- "Revanj": same settings, everyone must accept. The last "yes" creates the table and seats everybody.
create or replace function public.game_rematch(p_table uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_seat int; v_new uuid; s record;
begin
  v_seat := public._seat_of(p_table);
  select * into t from public.game_tables where id = p_table for update;
  if t.status <> 'finished' then raise exception 'table_unavailable'; end if;
  if t.rematch_id is not null then return t.rematch_id; end if;
  if not (v_seat = any(t.rematch_votes)) then t.rematch_votes := t.rematch_votes || v_seat; end if;
  update public.game_tables set rematch_votes = t.rematch_votes, version = version + 1 where id = p_table;
  if cardinality(t.rematch_votes) < t.size then return null; end if;
  for s in select user_id, seat from public.table_seats where table_id = p_table order by seat loop
    if v_new is null then
      v_new := public._create_table(s.user_id, t.size, t.mode, t.target, t.stake, p_table);
    else
      perform public._join(v_new, s.user_id);
    end if;
  end loop;
  update public.game_tables set rematch_id = v_new, version = version + 1 where id = p_table;
  return v_new;
exception when unique_violation then raise exception 'one_active_seat';
end $$;

-- Refund every held stake (admin cancel of a stuck table).
create or replace function public._refund_all(p_table uuid, p_reason text)
returns int language plpgsql security definer set search_path = public as $$
declare t public.game_tables; s record; v_n int := 0;
begin
  select * into t from public.game_tables where id = p_table for update;
  if not found or t.status in ('finished','cancelled') then return 0; end if;
  for s in select * from public.table_seats where table_id = p_table and status = 'held' for update loop
    perform public._ledger_move(s.user_id, s.escrow, 'refund', p_reason, p_table, null, null, null);
    update public.table_seats set status = 'refunded' where table_id = p_table and user_id = s.user_id;
    v_n := v_n + 1;
  end loop;
  if t.status = 'playing' then
    update public.profiles p set matches_played = greatest(matches_played - 1, 0), tokens_staked = greatest(tokens_staked - s2.escrow, 0)
      from public.table_seats s2 where s2.table_id = p_table and s2.user_id = p.id;
  end if;
  update public.game_tables set status = 'cancelled', ended_at = now(), deadline = null, version = version + 1 where id = p_table;
  return v_n;
end $$;

-- The table the current player sits at (or null).
create or replace function public.my_table()
returns uuid language sql stable security definer set search_path = public as $$
  select table_id from public.table_seats where user_id = auth.uid() and status = 'held' limit 1;
$$;

-- ---------------------------------------------------------------------------
-- Payments (manual confirmation: reference + admin approval)
-- ---------------------------------------------------------------------------
create table if not exists public.token_packs (
  id         smallint generated always as identity primary key,
  tokens     bigint not null check (tokens > 0),
  price_htg  numeric(12,2) check (price_htg is null or price_htg > 0),
  active     boolean not null default true,
  sort       smallint not null default 0
);
insert into public.token_packs(tokens, sort)
  select v, v from (values (100),(500),(1000)) x(v) where not exists (select 1 from public.token_packs);

create table if not exists public.payments (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.profiles(id),
  pack_id       smallint references public.token_packs(id),
  tokens        bigint not null check (tokens > 0),
  price_htg     numeric(12,2) not null,
  provider      public.payment_provider not null,
  payer_phone   text not null,
  provider_ref  text,
  status        public.payment_status not null default 'pending',
  raw           jsonb,
  decided_by    uuid references public.profiles(id),
  decided_at    timestamptz,
  reject_reason text,
  created_at    timestamptz not null default now()
);
create unique index if not exists payments_provider_ref_once on public.payments (provider, provider_ref) where provider_ref is not null;
create index if not exists payments_status_idx on public.payments (status, created_at);
create index if not exists payments_user_idx on public.payments (user_id, created_at desc);

create table if not exists public.payment_events (
  id          bigint generated always as identity primary key,
  payment_id  uuid references public.payments(id),
  kind        text not null,
  data        jsonb,
  created_at  timestamptz not null default now()
);
drop trigger if exists payment_events_append_only on public.payment_events;
create trigger payment_events_append_only before update or delete on public.payment_events for each row execute function public.forbid_change();

create or replace function public.payment_create(p_pack smallint, p_provider public.payment_provider, p_phone text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k public.token_packs; v_id uuid; p public.profiles; v_phone text; v_number text;
begin
  select * into p from public.profiles where id = auth.uid();
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if not public.setting_bool('sales_open', false) then raise exception 'sales_closed'; end if;
  select * into k from public.token_packs where id = p_pack and active;
  if not found or k.price_htg is null then raise exception 'pack_unavailable'; end if;
  v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  if length(v_phone) = 11 and v_phone like '509%' then v_phone := substr(v_phone, 4); end if;
  if v_phone !~ '^[0-9]{8}$' then raise exception 'invalid_phone'; end if;
  v_phone := '+509' || v_phone;
  if (select count(*) from public.payments where user_id = p.id and status = 'pending' and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'too_many_payments';
  end if;
  insert into public.payments(user_id, pack_id, tokens, price_htg, provider, payer_phone)
    values (p.id, k.id, k.tokens, k.price_htg, p_provider, v_phone) returning id into v_id;
  insert into public.payment_events(payment_id, kind) values (v_id, 'created');
  v_number := public.setting_text(p_provider::text || '_number', '');
  return jsonb_build_object('id', v_id, 'price_htg', k.price_htg, 'tokens', k.tokens, 'merchant_number', v_number,
    'provider', p_provider, 'phone', v_phone);
end $$;

create or replace function public.payment_submit_ref(p_payment uuid, p_ref text)
returns void language plpgsql security definer set search_path = public as $$
declare pay public.payments; v_ref text := upper(trim(coalesce(p_ref, '')));
begin
  select * into pay from public.payments where id = p_payment and user_id = auth.uid() for update;
  if not found then raise exception 'payment_not_found'; end if;
  if pay.status not in ('pending','submitted') then raise exception 'payment_closed'; end if;
  if v_ref !~ '^[A-Z0-9-]{4,64}$' then raise exception 'invalid_ref'; end if;
  update public.payments set provider_ref = v_ref, status = 'submitted' where id = p_payment;
  insert into public.payment_events(payment_id, kind, data) values (p_payment, 'ref_submitted', jsonb_build_object('ref', v_ref));
exception when unique_violation then raise exception 'ref_already_used';
end $$;

-- ---------------------------------------------------------------------------
-- Admin (role = admin AND a TOTP-verified session, aal2)
-- ---------------------------------------------------------------------------
create table if not exists public.admin_audit (
  id          bigint generated always as identity primary key,
  admin_id    uuid not null references public.profiles(id),
  action      text not null,
  target      text,
  details     jsonb,
  created_at  timestamptz not null default now()
);
drop trigger if exists admin_audit_append_only on public.admin_audit;
create trigger admin_audit_append_only before update or delete on public.admin_audit for each row execute function public.forbid_change();

create or replace function public._require_admin()
returns uuid language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'admin' and not suspended) then
    raise exception 'not_admin';
  end if;
  if public.setting_bool('admin_require_mfa', true) and coalesce(auth.jwt()->>'aal', '') <> 'aal2' then
    raise exception 'mfa_required';
  end if;
  return auth.uid();
end $$;

create or replace function public._audit(p_action text, p_target text, p_details jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.admin_audit(admin_id, action, target, details) values (auth.uid(), p_action, p_target, p_details);
$$;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'admin' and not suspended);
$$;

create or replace function public.admin_users(p_q text default '', p_page int default 0)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select to_jsonb(x) from (
    select p.id, p.name, u.email, p.phone, p.balance, p.role, p.suspended, p.matches_played, p.matches_won, p.created_at
    from public.profiles p join auth.users u on u.id = p.id
    where coalesce(p_q, '') = '' or p.name ilike '%' || p_q || '%' or u.email ilike '%' || p_q || '%' or p.phone ilike '%' || p_q || '%'
    order by p.created_at desc limit 50 offset greatest(p_page, 0) * 50) x;
end $$;

create or replace function public.admin_set_suspended(p_user uuid, p_suspended boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  update public.profiles set suspended = p_suspended where id = p_user;
  perform public._audit(case when p_suspended then 'suspend' else 'unsuspend' end, p_user::text, '{}');
end $$;

-- Password recovery = admin reset (no e-mail / OTP for now).
create or replace function public.admin_reset_password(p_user uuid, p_password text)
returns void language plpgsql security definer set search_path = public, extensions, auth as $$
begin
  perform public._require_admin();
  if char_length(coalesce(p_password, '')) < 6 then raise exception 'password_too_short'; end if;
  update auth.users set encrypted_password = crypt(p_password, gen_salt('bf')), updated_at = now() where id = p_user;
  perform public._audit('password_reset', p_user::text, '{}');
end $$;

create or replace function public.admin_adjust(p_user uuid, p_delta bigint, p_reason text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_bal bigint; v_admin uuid := public._require_admin();
begin
  if char_length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'reason_required'; end if;
  v_bal := public._ledger_move(p_user, p_delta, 'adjust', 'admin', null, null, trim(p_reason), v_admin);
  perform public._audit('adjust', p_user::text, jsonb_build_object('delta', p_delta, 'reason', trim(p_reason)));
  return v_bal;
end $$;

create or replace function public.admin_ledger(p_user uuid default null, p_page int default 0)
returns setof public.ledger language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select * from public.ledger where p_user is null or user_id = p_user
    order by id desc limit 50 offset greatest(p_page, 0) * 50;
end $$;

create or replace function public.admin_payments(p_status public.payment_status default 'submitted')
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select to_jsonb(x) from (
    select pay.*, p.name from public.payments pay join public.profiles p on p.id = pay.user_id
    where pay.status = p_status order by pay.created_at limit 200) x;
end $$;

create or replace function public.admin_payment_confirm(p_payment uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare pay public.payments; v_admin uuid := public._require_admin();
begin
  select * into pay from public.payments where id = p_payment for update;
  if not found then raise exception 'payment_not_found'; end if;
  if pay.status = 'confirmed' then return false; end if;           -- exactly once
  if pay.status not in ('pending','submitted') then raise exception 'payment_closed'; end if;
  if pay.provider_ref is null then raise exception 'ref_required'; end if;
  update public.payments set status = 'confirmed', decided_by = v_admin, decided_at = now() where id = p_payment;
  perform public._ledger_move(pay.user_id, pay.tokens, 'purchase', pay.provider_ref, null, p_payment, pay.provider::text, v_admin);
  insert into public.payment_events(payment_id, kind, data) values (p_payment, 'confirmed', jsonb_build_object('by', v_admin));
  perform public._audit('payment_confirm', p_payment::text, jsonb_build_object('tokens', pay.tokens, 'user', pay.user_id));
  return true;
end $$;

create or replace function public.admin_payment_reject(p_payment uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  if char_length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'reason_required'; end if;
  update public.payments set status = 'rejected', decided_by = auth.uid(), decided_at = now(), reject_reason = trim(p_reason)
    where id = p_payment and status in ('pending','submitted');
  if not found then raise exception 'payment_closed'; end if;
  insert into public.payment_events(payment_id, kind, data) values (p_payment, 'rejected', jsonb_build_object('reason', p_reason));
  perform public._audit('payment_reject', p_payment::text, jsonb_build_object('reason', p_reason));
end $$;

create or replace function public.admin_packs()
returns setof public.token_packs language plpgsql stable security definer set search_path = public as $$
begin perform public._require_admin(); return query select * from public.token_packs order by sort; end $$;

create or replace function public.admin_set_pack(p_id smallint, p_price numeric, p_active boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  if p_price is not null and p_price <= 0 then raise exception 'invalid_price'; end if;
  update public.token_packs set price_htg = p_price, active = p_active where id = p_id;
  perform public._audit('pack_update', p_id::text, jsonb_build_object('price_htg', p_price, 'active', p_active));
end $$;

create or replace function public.admin_settings()
returns setof public.settings language plpgsql stable security definer set search_path = public as $$
begin perform public._require_admin(); return query select * from public.settings where key <> 'hash_salt' order by key; end $$;

create or replace function public.admin_set_setting(p_key text, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  if p_key not in ('rake_percent','demo_mode','demo_bonus','min_stake','max_stake','sales_open','turn_seconds',
                   'reveal_seconds','two_player_draw','kabes_same_ends','admin_require_mfa','moncash_number','natcash_number') then
    raise exception 'invalid_setting';
  end if;
  if p_key = 'rake_percent' and ((p_value #>> '{}')::int not between 0 and 50) then raise exception 'invalid_setting'; end if;
  if p_key in ('turn_seconds') and ((p_value #>> '{}')::int not between 15 and 120) then raise exception 'invalid_setting'; end if;
  update public.settings set value = p_value, updated_at = now() where key = p_key;
  perform public._audit('setting', p_key, jsonb_build_object('value', p_value));
end $$;

create or replace function public.admin_live_tables()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select to_jsonb(x) from (
    select id, status, size, mode, target, stake, pot, names, round, scores, created_at, started_at
    from public.game_tables where status in ('waiting','playing') order by created_at desc) x;
end $$;

create or replace function public.admin_cancel_table(p_table uuid)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform public._require_admin();
  n := public._refund_all(p_table, 'admin anile');
  perform public._audit('cancel_table', p_table::text, jsonb_build_object('refunded', n));
  return n;
end $$;

create or replace function public.admin_audit_log(p_page int default 0)
returns setof public.admin_audit language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select * from public.admin_audit order by id desc limit 50 offset greatest(p_page, 0) * 50;
end $$;

-- ---------------------------------------------------------------------------
-- Fair play
-- ---------------------------------------------------------------------------
create table if not exists public.login_events (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references public.profiles(id),
  ip_hash     text not null,
  device_hash text,
  created_at  timestamptz not null default now()
);
create index if not exists login_events_user_idx on public.login_events (user_id, created_at desc);
create index if not exists login_events_ip_idx on public.login_events (ip_hash, created_at desc);

create table if not exists public.fraud_flags (
  id          bigint generated always as identity primary key,
  kind        text not null,
  user_ids    uuid[] not null,
  table_id    uuid,
  details     jsonb,
  reviewed    boolean not null default false,
  created_at  timestamptz not null default now()
);

-- Called by the app after sign-in. IP comes from the request headers Supabase forwards; only a salted hash is kept.
create or replace function public.record_login(p_device text default null)
returns void language plpgsql security definer set search_path = public as $$
declare h jsonb; v_ip text; v_salt text := public.setting_text('hash_salt', '');
begin
  if auth.uid() is null then return; end if;
  begin h := current_setting('request.headers', true)::jsonb; exception when others then h := '{}'; end;
  v_ip := coalesce(h->>'cf-connecting-ip', nullif(split_part(coalesce(h->>'x-forwarded-for', ''), ',', 1), ''), 'unknown');
  if (select count(*) from public.login_events where user_id = auth.uid() and created_at > now() - interval '1 hour') >= 20 then return; end if;
  insert into public.login_events(user_id, ip_hash, device_hash)
    values (auth.uid(), md5(v_salt || ':' || v_ip), case when p_device is null then null else md5(v_salt || ':' || left(p_device, 64)) end);
end $$;

create or replace function public._flag_shared_network(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_users uuid[];
begin
  select array_agg(distinct e.user_id) into v_users
  from public.login_events e join public.table_seats s on s.user_id = e.user_id and s.table_id = p_table
  where e.created_at > now() - interval '30 days' and e.ip_hash <> md5(public.setting_text('hash_salt', '') || ':unknown')
    and exists (select 1 from public.login_events e2 join public.table_seats s2 on s2.user_id = e2.user_id and s2.table_id = p_table
                where e2.user_id <> e.user_id and e2.created_at > now() - interval '30 days'
                  and (e2.ip_hash = e.ip_hash or (e.device_hash is not null and e2.device_hash = e.device_hash)));
  if v_users is not null and array_length(v_users, 1) > 1 then
    insert into public.fraud_flags(kind, user_ids, table_id, details)
      values ('shared_network', v_users, p_table, jsonb_build_object('note', 'Same IP or device in the last 30 days'));
  end if;
end $$;

create or replace function public._flag_repeat_winner(p_table uuid, p_winner uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_players uuid[]; v_count int;
begin
  select array_agg(user_id order by user_id) into v_players from public.table_seats where table_id = p_table;
  select count(*) into v_count from public.game_tables g
  where g.status = 'finished' and g.winner_id = p_winner and g.ended_at > now() - interval '7 days'
    and (select array_agg(user_id order by user_id) from public.table_seats where table_id = g.id) = v_players;
  if v_count >= 5 and v_count % 5 = 0 then
    insert into public.fraud_flags(kind, user_ids, table_id, details)
      values ('repeat_winner', v_players, p_table, jsonb_build_object('wins_in_7_days', v_count, 'winner', p_winner));
  end if;
end $$;

create or replace function public.admin_flags()
returns setof public.fraud_flags language plpgsql stable security definer set search_path = public as $$
begin perform public._require_admin(); return query select * from public.fraud_flags where not reviewed order by id desc limit 200; end $$;

create or replace function public.admin_flag_review(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  update public.fraud_flags set reviewed = true where id = p_id;
  perform public._audit('flag_review', p_id::text, '{}');
end $$;

-- ---------------------------------------------------------------------------
-- Player self-service: responsible gaming
-- ---------------------------------------------------------------------------
create or replace function public.set_limits(p_daily_limit bigint default null, p_clear_limit boolean default false, p_pause_days int default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_until timestamptz;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_clear_limit then update public.profiles set daily_stake_limit = null where id = auth.uid();
  elsif p_daily_limit is not null then
    if p_daily_limit <= 0 then raise exception 'invalid_limit'; end if;
    update public.profiles set daily_stake_limit = p_daily_limit where id = auth.uid();
  end if;
  if p_pause_days is not null then
    if p_pause_days not between 1 and 3650 then raise exception 'invalid_limit'; end if;
    select greatest(coalesce(self_excluded_until, now()), now() + make_interval(days => p_pause_days)) into v_until
      from public.profiles where id = auth.uid();
    update public.profiles set self_excluded_until = v_until where id = auth.uid();   -- can only be extended
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Leaderboard (names only, never phone or e-mail)
-- ---------------------------------------------------------------------------
create or replace function public.leaderboard_top(p_limit int default 10)
returns table(rank bigint, name text, matches_won int, win_rate numeric)
language sql stable security definer set search_path = public as $$
  select row_number() over w, p.name::text, p.matches_won, round(100.0 * p.matches_won / nullif(p.matches_played, 0), 1)
  from public.profiles p where not p.suspended and p.matches_won > 0
  window w as (order by p.matches_won desc, (p.matches_won::numeric / nullif(p.matches_played, 0)) desc nulls last,
               p.wins_reached_at asc nulls last, p.id)
  order by 1 limit least(greatest(p_limit, 1), 50);
$$;

create or replace function public.my_rank()
returns table(rank bigint, name text, matches_won int)
language sql stable security definer set search_path = public as $$
  with ranked as (
    select p.id, p.name::text as name, p.matches_won,
      row_number() over (order by p.matches_won desc, (p.matches_won::numeric / nullif(p.matches_played, 0)) desc nulls last,
                         p.wins_reached_at asc nulls last, p.id) as rank
    from public.profiles p where not p.suspended)
  select rank, name, matches_won from ranked where id = auth.uid();
$$;

-- ---------------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------------
alter table public.settings       enable row level security;
alter table public.profiles       enable row level security;
alter table public.ledger         enable row level security;
alter table public.game_tables    enable row level security;
alter table public.table_seats    enable row level security;
alter table public.game_hands     enable row level security;
alter table public.game_stock     enable row level security;
alter table public.token_packs    enable row level security;
alter table public.payments       enable row level security;
alter table public.payment_events enable row level security;
alter table public.admin_audit    enable row level security;
alter table public.login_events   enable row level security;
alter table public.fraud_flags    enable row level security;

drop policy if exists profiles_select_own on public.profiles;
create policy profiles_select_own on public.profiles for select to authenticated using (id = auth.uid());
drop policy if exists ledger_select_own on public.ledger;
create policy ledger_select_own on public.ledger for select to authenticated using (user_id = auth.uid());
drop policy if exists payments_select_own on public.payments;
create policy payments_select_own on public.payments for select to authenticated using (user_id = auth.uid());
drop policy if exists seats_select_own on public.table_seats;
create policy seats_select_own on public.table_seats for select to authenticated using (user_id = auth.uid());
-- Public table state (lobby + live board). Holds no hand and no stock.
drop policy if exists tables_select_all on public.game_tables;
create policy tables_select_all on public.game_tables for select to authenticated using (true);
-- Only your own hand.
drop policy if exists hands_select_own on public.game_hands;
create policy hands_select_own on public.game_hands for select to authenticated using (user_id = auth.uid());
drop policy if exists packs_select_active on public.token_packs;
create policy packs_select_active on public.token_packs for select to anon, authenticated using (active);
-- settings, game_stock, payment_events, admin_audit, login_events, fraud_flags: no policy = no client access.

revoke all on all tables in schema public from anon, authenticated;
grant select on public.profiles, public.ledger, public.payments, public.table_seats, public.game_tables,
                public.game_hands, public.token_packs to authenticated;
grant select on public.token_packs to anon;

revoke execute on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;
-- What the app may call:
grant execute on function public.name_available(text) to anon, authenticated;
grant execute on function public.leaderboard_top(int) to anon, authenticated;
grant execute on function
  public.my_rank(), public.my_table(), public.record_login(text), public.is_admin(),
  public.table_create(int, public.match_mode, int, bigint), public.table_join(uuid), public.table_leave(uuid),
  public.game_play(uuid, int, text), public.game_draw(uuid), public.game_tick(uuid), public.game_rematch(uuid),
  public.payment_create(smallint, public.payment_provider, text), public.payment_submit_ref(uuid, text),
  public.set_limits(bigint, boolean, int),
  public.admin_users(text, int), public.admin_set_suspended(uuid, boolean), public.admin_reset_password(uuid, text),
  public.admin_adjust(uuid, bigint, text), public.admin_ledger(uuid, int), public.admin_payments(public.payment_status),
  public.admin_payment_confirm(uuid), public.admin_payment_reject(uuid, text), public.admin_packs(),
  public.admin_set_pack(smallint, numeric, boolean), public.admin_settings(), public.admin_set_setting(text, jsonb),
  public.admin_live_tables(), public.admin_cancel_table(uuid), public.admin_audit_log(int), public.admin_flags(),
  public.admin_flag_review(bigint)
to authenticated;

-- Realtime: live board and your own hand (RLS applies to Realtime too).
do $$ begin
  alter publication supabase_realtime add table public.game_tables;
exception when duplicate_object then null; when undefined_object then raise notice 'supabase_realtime publication not found';
end $$;
do $$ begin
  alter publication supabase_realtime add table public.game_hands;
exception when duplicate_object then null; when undefined_object then null;
end $$;
do $$ begin
  alter publication supabase_realtime add table public.profiles;   -- live balance for the owner only (RLS)
exception when duplicate_object then null; when undefined_object then null;
end $$;

-- pg_cron safety net: plays expired turns every 5 seconds even if every player is offline.
do $$ begin
  create extension if not exists pg_cron;
  perform cron.unschedule(jobid) from cron.job where jobname = 'tize-pari-tick';
  perform cron.schedule('tize-pari-tick', '5 seconds', 'select public.game_tick_all()');
exception when others then
  raise notice 'pg_cron not available (%). Enable it in Database → Extensions, then run this block again.', sqlerrm;
end $$;

-- Auth trigger last (it calls functions above).
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- After running:
--   1. Authentication → Sign In / Providers → Email: enabled, "Confirm email" OFF (no OTP/e-mails for now).
--   2. Authentication → Multi-Factor: enable TOTP (admin panel).
--   3. Create your account in the app, then:
--        update public.profiles set role = 'admin' where name = 'YourName';
--   4. In /admin: set pack prices and merchant numbers, then set sales_open = true.
-- Integrity check (must return 0 rows):
--   select p.id from public.profiles p left join public.ledger l on l.user_id = p.id
--   group by p.id, p.balance having p.balance <> coalesce(sum(l.delta), 0);
-- ---------------------------------------------------------------------------

-- =============================================================================
-- Included from patch-02-bazik.sql (fresh installs get everything from this file).
-- =============================================================================
-- =============================================================================
-- Tize Pari patch 02: Bazik (MonCash / NatCash) for token purchases and withdrawals.
-- Run once in the Supabase SQL Editor AFTER schema.sql (and patch 01). Safe to run again.
-- Changes no existing data. Everything stays OFF until an admin turns it on in /admin.
--
-- Money rules:
--   * Tokens are credited only when the Edge Function "bazik-webhook" receives a payment
--     webhook with a valid HMAC signature, and only once per payment (row lock + unique index).
--   * A withdrawal debits the tokens first (hold). If Bazik refuses or the admin rejects it,
--     the tokens go back exactly once. A withdrawal is never sent twice (status claim).
--   * The bz_* functions can only be called with the service_role key, i.e. from Edge Functions.
-- =============================================================================

-- Settings (all OFF / empty by default)
insert into public.settings(key, value) values
  ('bazik_payments',         'false'),  -- "Peye ak MonCash" through Bazik
  ('withdrawals_open',       'false'),  -- players may request withdrawals
  ('token_htg_rate',         '0'),      -- HTG paid per token on withdrawal; 0 = withdrawals closed
  ('withdraw_min_tokens',    '100'),
  ('withdraw_max_tokens',    '20000'),
  ('withdraw_fee_percent',   '0'),      -- fee kept by the platform on each withdrawal
  ('withdraw_auto_daily_htg','5000')    -- per player per day: up to this amount goes out without an admin; 0 = admin approves all
on conflict (key) do nothing;

-- Payments: Bazik columns
alter table public.payments add column if not exists gateway text not null default 'manual';
alter table public.payments add column if not exists provider_order text;
alter table public.payments add column if not exists checkout_url text;
create unique index if not exists payments_provider_order_once on public.payments (provider_order) where provider_order is not null;

-- Withdrawals
do $$ begin create type public.withdrawal_status as enum ('review','approved','sending','sent','failed','rejected');
exception when duplicate_object then null; end $$;

create table if not exists public.withdrawals (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null references public.profiles(id),
  tokens         bigint not null check (tokens > 0),
  amount_htg     numeric(12,2) not null check (amount_htg > 0 and amount_htg <= 75000),
  fee_htg        numeric(12,2) not null default 0 check (fee_htg >= 0),
  provider       public.payment_provider not null,
  phone          text not null,
  first_name     text not null,
  last_name      text not null,
  status         public.withdrawal_status not null,
  reference      text not null unique,
  provider_txn   text unique,
  failure_reason text,
  decided_by     uuid references public.profiles(id),
  decided_at     timestamptz,
  sent_at        timestamptz,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index if not exists withdrawals_user_idx on public.withdrawals (user_id, created_at desc);
create index if not exists withdrawals_status_idx on public.withdrawals (status, created_at);
-- A withdrawal refund can be written only once.
create unique index if not exists ledger_withdrawal_refund_once on public.ledger (ref) where kind = 'refund' and note = 'withdrawal_refund';

create table if not exists public.withdrawal_events (
  id            bigint generated always as identity primary key,
  withdrawal_id uuid references public.withdrawals(id),
  kind          text not null,
  data          jsonb,
  created_at    timestamptz not null default now()
);
drop trigger if exists withdrawal_events_append_only on public.withdrawal_events;
create trigger withdrawal_events_append_only before update or delete on public.withdrawal_events for each row execute function public.forbid_change();

-- Every webhook received (idempotency + audit). Service role only.
create table if not exists public.webhook_events (
  event_id    text primary key,
  env         text,
  type        text,
  payload     jsonb not null,
  outcome     text,
  received_at timestamptz not null default now()
);

alter table public.withdrawals enable row level security;
alter table public.withdrawal_events enable row level security;
alter table public.webhook_events enable row level security;
drop policy if exists withdrawals_select_own on public.withdrawals;
create policy withdrawals_select_own on public.withdrawals for select to authenticated using (user_id = auth.uid());
revoke all on public.withdrawals, public.withdrawal_events, public.webhook_events from anon, authenticated;
grant select on public.withdrawals to authenticated;

-- ---------------------------------------------------------------------------
-- Player side
-- ---------------------------------------------------------------------------
create or replace function public.shop_info()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'bazik_payments', public.setting_bool('bazik_payments', false),
    'withdrawals_open', public.setting_bool('withdrawals_open', false) and coalesce((select (value #>> '{}')::numeric from public.settings where key = 'token_htg_rate'), 0) > 0,
    'token_htg_rate', coalesce((select (value #>> '{}')::numeric from public.settings where key = 'token_htg_rate'), 0),
    'withdraw_min_tokens', public.setting_int('withdraw_min_tokens', 100),
    'withdraw_max_tokens', public.setting_int('withdraw_max_tokens', 20000),
    'withdraw_fee_percent', coalesce((select (value #>> '{}')::numeric from public.settings where key = 'withdraw_fee_percent'), 0));
$$;

create or replace function public._norm_phone(p text)
returns text language plpgsql immutable as $$
declare v text := regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g');
begin
  if length(v) = 11 and v like '509%' then v := substr(v, 4); end if;
  if v !~ '^[0-9]{8}$' then raise exception 'invalid_phone'; end if;
  return v;   -- 8 digits
end $$;

create or replace function public.withdrawal_request(p_tokens bigint, p_provider public.payment_provider, p_phone text, p_first text, p_last text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p public.profiles; v_rate numeric; v_fee_pct numeric; v_gross numeric; v_fee numeric; v_amount numeric;
  v_phone text; v_first text := trim(coalesce(p_first, '')); v_last text := trim(coalesce(p_last, ''));
  v_today numeric; v_auto numeric; v_status public.withdrawal_status; v_id uuid := gen_random_uuid(); v_ref text;
begin
  select * into p from public.profiles where id = auth.uid() for update;
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  v_rate := coalesce((select (value #>> '{}')::numeric from public.settings where key = 'token_htg_rate'), 0);
  if not public.setting_bool('withdrawals_open', false) or v_rate <= 0 then raise exception 'withdrawals_closed'; end if;
  if p_tokens is null or p_tokens < public.setting_int('withdraw_min_tokens', 100) then raise exception 'withdraw_too_small'; end if;
  if p_tokens > public.setting_int('withdraw_max_tokens', 20000) then raise exception 'withdraw_too_big'; end if;
  if char_length(v_first) not between 1 and 40 or char_length(v_last) not between 1 and 40 then raise exception 'name_required'; end if;
  v_phone := public._norm_phone(p_phone);
  if exists (select 1 from public.withdrawals where user_id = p.id and status in ('review','approved','sending')) then
    raise exception 'withdrawal_pending';
  end if;
  v_fee_pct := coalesce((select (value #>> '{}')::numeric from public.settings where key = 'withdraw_fee_percent'), 0);
  v_gross := round(p_tokens * v_rate, 2);
  v_fee := round(v_gross * greatest(0, least(v_fee_pct, 50)) / 100, 2);
  v_amount := v_gross - v_fee;
  if v_amount <= 0 then raise exception 'withdraw_too_small'; end if;
  if v_amount > 75000 then raise exception 'withdraw_too_big'; end if;   -- MonCash limit per transaction
  -- Auto-send if today's total (with this one) stays under the daily auto limit.
  v_auto := public.setting_int('withdraw_auto_daily_htg', 0);
  select coalesce(sum(amount_htg), 0) into v_today from public.withdrawals
    where user_id = p.id and created_at > now() - interval '24 hours' and status not in ('failed','rejected');
  v_status := case when v_auto > 0 and v_today + v_amount <= v_auto then 'approved' else 'review' end;
  v_ref := 'TZW-' || upper(substr(replace(v_id::text, '-', ''), 1, 16));
  -- Hold the tokens now (fails with insufficient_tokens if the balance is too low).
  perform public._ledger_move(p.id, -p_tokens, 'withdrawal', v_ref, null, null, 'withdrawal', p.id);
  insert into public.withdrawals(id, user_id, tokens, amount_htg, fee_htg, provider, phone, first_name, last_name, status, reference)
    values (v_id, p.id, p_tokens, v_amount, v_fee, p_provider, v_phone, v_first, v_last, v_status, v_ref);
  insert into public.withdrawal_events(withdrawal_id, kind, data) values (v_id, 'requested', jsonb_build_object('status', v_status));
  return jsonb_build_object('id', v_id, 'status', v_status, 'amount_htg', v_amount, 'fee_htg', v_fee, 'reference', v_ref);
end $$;

-- Ends a withdrawal that did not go out: gives the tokens back exactly once.
create or replace function public._withdrawal_fail(p_id uuid, p_status public.withdrawal_status, p_reason text, p_actor uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare w public.withdrawals;
begin
  select * into w from public.withdrawals where id = p_id for update;
  if not found then raise exception 'withdrawal_not_found'; end if;
  if w.status not in ('review','approved','sending') then return false; end if;   -- already final
  update public.withdrawals set status = p_status, failure_reason = left(p_reason, 300), decided_by = coalesce(p_actor, decided_by),
    decided_at = now(), updated_at = now() where id = p_id;
  perform public._ledger_move(w.user_id, w.tokens, 'refund', w.reference, null, null, 'withdrawal_refund', p_actor);
  insert into public.withdrawal_events(withdrawal_id, kind, data) values (p_id, p_status::text, jsonb_build_object('reason', p_reason));
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- Admin side (role admin + aal2)
-- ---------------------------------------------------------------------------
create or replace function public.admin_withdrawals(p_status public.withdrawal_status default null)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select to_jsonb(x) from (
    select w.*, p.name, p.balance from public.withdrawals w join public.profiles p on p.id = w.user_id
    where (p_status is null and w.status in ('review','approved','sending')) or w.status = p_status
    order by w.created_at limit 200) x;
end $$;

create or replace function public.admin_withdrawal_approve(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_admin uuid := public._require_admin();
begin
  update public.withdrawals set status = 'approved', decided_by = v_admin, decided_at = now(), updated_at = now()
    where id = p_id and status = 'review';
  if not found then raise exception 'withdrawal_closed'; end if;
  insert into public.withdrawal_events(withdrawal_id, kind, data) values (p_id, 'approved', jsonb_build_object('by', v_admin));
  perform public._audit('withdrawal_approve', p_id::text, null);
end $$;

create or replace function public.admin_withdrawal_reject(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_admin uuid := public._require_admin();
begin
  if char_length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'reason_required'; end if;
  if (select status from public.withdrawals where id = p_id) not in ('review','approved') then raise exception 'withdrawal_closed'; end if;
  perform public._withdrawal_fail(p_id, 'rejected', trim(p_reason), v_admin);
  perform public._audit('withdrawal_reject', p_id::text, jsonb_build_object('reason', p_reason));
end $$;

-- For a transfer stuck in "sending" (no webhook): after checking the Bazik dashboard,
-- the admin marks it sent or failed (failed gives the tokens back).
create or replace function public.admin_withdrawal_resolve(p_id uuid, p_sent boolean, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare v_admin uuid := public._require_admin(); w public.withdrawals;
begin
  if char_length(trim(coalesce(p_note, ''))) < 3 then raise exception 'reason_required'; end if;
  select * into w from public.withdrawals where id = p_id for update;
  if not found or w.status <> 'sending' then raise exception 'withdrawal_closed'; end if;
  if w.updated_at > now() - interval '10 minutes' then raise exception 'withdrawal_too_recent'; end if;
  if p_sent then
    update public.withdrawals set status = 'sent', sent_at = now(), decided_by = v_admin, decided_at = now(), updated_at = now() where id = p_id;
    insert into public.withdrawal_events(withdrawal_id, kind, data) values (p_id, 'sent_manual', jsonb_build_object('by', v_admin, 'note', p_note));
  else
    perform public._withdrawal_fail(p_id, 'failed', 'Admin: ' || trim(p_note), v_admin);
  end if;
  perform public._audit('withdrawal_resolve', p_id::text, jsonb_build_object('sent', p_sent, 'note', p_note));
end $$;

-- Settings: same as before plus the Bazik / withdrawal keys.
create or replace function public.admin_set_setting(p_key text, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v numeric;
begin
  perform public._require_admin();
  if p_key not in ('rake_percent','demo_mode','demo_bonus','min_stake','max_stake','sales_open','turn_seconds',
                   'reveal_seconds','two_player_draw','kabes_same_ends','admin_require_mfa','moncash_number','natcash_number',
                   'bazik_payments','withdrawals_open','token_htg_rate','withdraw_min_tokens','withdraw_max_tokens',
                   'withdraw_fee_percent','withdraw_auto_daily_htg') then
    raise exception 'invalid_setting';
  end if;
  if p_key = 'rake_percent' and ((p_value #>> '{}')::int not between 0 and 50) then raise exception 'invalid_setting'; end if;
  if p_key in ('turn_seconds') and ((p_value #>> '{}')::int not between 15 and 120) then raise exception 'invalid_setting'; end if;
  if p_key in ('bazik_payments','withdrawals_open') and jsonb_typeof(p_value) <> 'boolean' then raise exception 'invalid_setting'; end if;
  if p_key in ('token_htg_rate','withdraw_min_tokens','withdraw_max_tokens','withdraw_fee_percent','withdraw_auto_daily_htg') then
    v := (p_value #>> '{}')::numeric;
    if v is null or v < 0 then raise exception 'invalid_setting'; end if;
    if p_key = 'withdraw_fee_percent' and v > 50 then raise exception 'invalid_setting'; end if;
    if p_key in ('withdraw_min_tokens','withdraw_max_tokens') and v < 1 then raise exception 'invalid_setting'; end if;
  end if;
  update public.settings set value = p_value, updated_at = now() where key = p_key;
  perform public._audit('setting', p_key, jsonb_build_object('value', p_value));
end $$;

-- ---------------------------------------------------------------------------
-- Edge Functions only (service_role)
-- ---------------------------------------------------------------------------
create or replace function public.bz_config()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('bazik_payments', public.setting_bool('bazik_payments', false));
$$;

-- Records the Bazik order of a payment the player just created with payment_create.
create or replace function public.bz_payment_attach(p_payment uuid, p_user uuid, p_order text, p_url text, p_raw jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.payments set gateway = 'bazik', provider_order = p_order, checkout_url = p_url, raw = p_raw
    where id = p_payment and user_id = p_user and status = 'pending' and provider_order is null;
  if not found then raise exception 'payment_not_found'; end if;
  insert into public.payment_events(payment_id, kind, data) values (p_payment, 'bazik_order', jsonb_build_object('order', p_order));
end $$;

-- Webhook result for a payment. Credits the tokens once. Returns what happened.
create or replace function public.bz_payment_settle(p_payment uuid, p_order text, p_txn text, p_amount numeric, p_success boolean, p_raw jsonb)
returns text language plpgsql security definer set search_path = public as $$
declare pay public.payments;
begin
  select * into pay from public.payments where id = p_payment for update;
  if not found then return 'unknown_payment'; end if;
  if pay.gateway <> 'bazik' then return 'not_bazik'; end if;
  if pay.status = 'confirmed' then return 'already_confirmed'; end if;
  if pay.status not in ('pending','submitted','failed') then return 'closed'; end if;
  if pay.provider_order is not null and p_order is not null and pay.provider_order <> p_order then
    insert into public.payment_events(payment_id, kind, data) values (p_payment, 'order_mismatch', p_raw);
    return 'order_mismatch';
  end if;
  if not p_success then
    update public.payments set status = 'failed', raw = p_raw where id = p_payment;
    insert into public.payment_events(payment_id, kind, data) values (p_payment, 'bazik_failed', p_raw);
    return 'failed';
  end if;
  if p_amount is null or p_amount < pay.price_htg then
    insert into public.payment_events(payment_id, kind, data) values (p_payment, 'amount_mismatch', p_raw);
    return 'amount_mismatch';
  end if;
  update public.payments set status = 'confirmed', provider_ref = coalesce(p_txn, p_order), decided_at = now(), raw = p_raw
    where id = p_payment;
  perform public._ledger_move(pay.user_id, pay.tokens, 'purchase', coalesce(p_txn, p_order), null, p_payment, 'moncash', null);
  insert into public.payment_events(payment_id, kind, data) values (p_payment, 'bazik_confirmed', p_raw);
  return 'confirmed';
end $$;

-- Takes an approved withdrawal for sending (only one caller can win). Returns the row, or null.
create or replace function public.bz_withdrawal_claim(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare w public.withdrawals;
begin
  update public.withdrawals set status = 'sending', updated_at = now() where id = p_id and status = 'approved' returning * into w;
  if not found then return null; end if;
  insert into public.withdrawal_events(withdrawal_id, kind) values (p_id, 'sending');
  return to_jsonb(w);
end $$;

create or replace function public.bz_withdrawal_txn(p_id uuid, p_txn text, p_raw jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.withdrawals set provider_txn = coalesce(provider_txn, p_txn), updated_at = now() where id = p_id;
  insert into public.withdrawal_events(withdrawal_id, kind, data) values (p_id, 'bazik_accepted', p_raw);
end $$;

-- Final result from Bazik (webhook, status check, or a clear refusal when sending).
create or replace function public.bz_withdrawal_result(p_reference text, p_txn text, p_success boolean, p_reason text, p_raw jsonb)
returns text language plpgsql security definer set search_path = public as $$
declare w public.withdrawals;
begin
  select * into w from public.withdrawals where reference = p_reference for update;
  if not found then return 'unknown_withdrawal'; end if;
  if w.status in ('sent','failed','rejected') then return 'already_final'; end if;
  if w.status <> 'sending' then return 'not_sending'; end if;
  if p_success then
    update public.withdrawals set status = 'sent', sent_at = now(), provider_txn = coalesce(provider_txn, p_txn), updated_at = now()
      where id = w.id;
    insert into public.withdrawal_events(withdrawal_id, kind, data) values (w.id, 'sent', p_raw);
    return 'sent';
  end if;
  perform public._withdrawal_fail(w.id, 'failed', coalesce(p_reason, 'Bazik refused the transfer'), null);
  return 'failed';
end $$;

create or replace function public.bz_webhook_log(p_event text, p_env text, p_type text, p_payload jsonb)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  insert into public.webhook_events(event_id, env, type, payload) values (p_event, p_env, p_type, p_payload);
  return true;
exception when unique_violation then return false;   -- duplicate delivery
end $$;

create or replace function public.bz_webhook_outcome(p_event text, p_outcome text)
returns void language sql security definer set search_path = public as $$
  update public.webhook_events set outcome = p_outcome where event_id = p_event;
$$;

-- Who may call what
revoke execute on function
  public.shop_info(), public._norm_phone(text),
  public.withdrawal_request(bigint, public.payment_provider, text, text, text),
  public._withdrawal_fail(uuid, public.withdrawal_status, text, uuid),
  public.admin_withdrawals(public.withdrawal_status), public.admin_withdrawal_approve(uuid),
  public.admin_withdrawal_reject(uuid, text), public.admin_withdrawal_resolve(uuid, boolean, text),
  public.admin_set_setting(text, jsonb),
  public.bz_config(), public.bz_payment_attach(uuid, uuid, text, text, jsonb),
  public.bz_payment_settle(uuid, text, text, numeric, boolean, jsonb), public.bz_withdrawal_claim(uuid),
  public.bz_withdrawal_txn(uuid, text, jsonb), public.bz_withdrawal_result(text, text, boolean, text, jsonb),
  public.bz_webhook_log(text, text, text, jsonb), public.bz_webhook_outcome(text, text)
from public, anon, authenticated;
grant execute on function
  public.shop_info(), public.withdrawal_request(bigint, public.payment_provider, text, text, text),
  public.admin_withdrawals(public.withdrawal_status), public.admin_withdrawal_approve(uuid),
  public.admin_withdrawal_reject(uuid, text), public.admin_withdrawal_resolve(uuid, boolean, text),
  public.admin_set_setting(text, jsonb)
to authenticated;
grant execute on function
  public.bz_config(), public.bz_payment_attach(uuid, uuid, text, text, jsonb),
  public.bz_payment_settle(uuid, text, text, numeric, boolean, jsonb), public.bz_withdrawal_claim(uuid),
  public.bz_withdrawal_txn(uuid, text, jsonb), public.bz_withdrawal_result(text, text, boolean, text, jsonb),
  public.bz_webhook_log(text, text, text, jsonb), public.bz_webhook_outcome(text, text)
to service_role;

-- Live status of your own withdrawals.
do $$ begin
  alter publication supabase_realtime add table public.withdrawals;
exception when duplicate_object then null; when undefined_object then null;
end $$;

-- ===== patch-03-admin-stats.sql (included here for fresh installs) =====
-- Patch 03: numbers for the new admin dashboard (Apèsi + Retrè screens).
-- READ ONLY: these two functions only read data. They change no table, balance, game or payment rule.
-- Run once in the Supabase SQL Editor after patch-02. Safe to run again.

-- Totals and a day-by-day series of deposits (confirmed payments) and withdrawals (sent), in HTG.
create or replace function public.admin_overview(p_days int default 14)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  d int := greatest(1, least(coalesce(p_days, 14), 90));
  t0 timestamptz := date_trunc('day', now());
  r jsonb;
begin
  perform public._require_admin();
  select jsonb_build_object(
    'days', d,
    'deposits', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed' and coalesce(decided_at, created_at) >= t0 - (d - 1) * interval '1 day'),
    'deposits_prev', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed'
                        and coalesce(decided_at, created_at) >= t0 - (2 * d - 1) * interval '1 day' and coalesce(decided_at, created_at) < t0 - (d - 1) * interval '1 day'),
    'deposits_today', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed' and coalesce(decided_at, created_at) >= t0),
    'deposits_yesterday', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed'
                        and coalesce(decided_at, created_at) >= t0 - interval '1 day' and coalesce(decided_at, created_at) < t0),
    'withdrawals', (select coalesce(sum(amount_htg), 0) from public.withdrawals where status = 'sent' and coalesce(sent_at, updated_at) >= t0 - (d - 1) * interval '1 day'),
    'wd_open', (select count(*) from public.withdrawals where status in ('review','approved','sending')),
    'wd_open_htg', (select coalesce(sum(amount_htg), 0) from public.withdrawals where status in ('review','approved','sending')),
    'wd_review', (select count(*) from public.withdrawals where status = 'review'),
    'tokens', (select coalesce(sum(balance), 0) from public.profiles),
    'accounts', (select count(*) from public.profiles),
    'new_today', (select count(*) from public.profiles where created_at >= t0),
    'new_yesterday', (select count(*) from public.profiles where created_at >= t0 - interval '1 day' and created_at < t0),
    'live_tables', (select count(*) from public.game_tables where status in ('waiting','playing')),
    'live_pot', (select coalesce(sum(pot), 0) from public.game_tables where status in ('waiting','playing')),
    'payments_waiting', (select count(*) from public.payments where status = 'submitted'),
    'flags', (select count(*) from public.fraud_flags where not reviewed),
    'series', (
      select coalesce(jsonb_agg(jsonb_build_object('day', g.day::date,
        'dep', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed'
                  and coalesce(decided_at, created_at) >= g.day and coalesce(decided_at, created_at) < g.day + interval '1 day'),
        'wd', (select coalesce(sum(amount_htg), 0) from public.withdrawals where status = 'sent'
                  and coalesce(sent_at, updated_at) >= g.day and coalesce(sent_at, updated_at) < g.day + interval '1 day'),
        'new', (select count(*) from public.profiles where created_at >= g.day and created_at < g.day + interval '1 day')
      ) order by g.day), '[]'::jsonb)
      from generate_series(t0 - (d - 1) * interval '1 day', t0, interval '1 day') as g(day))
  ) into r;
  return r;
end $$;

-- History of one withdrawal (requested, approved, sent, failed...), for the detail panel.
create or replace function public.admin_withdrawal_events(p_id uuid)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select to_jsonb(e) from public.withdrawal_events e where e.withdrawal_id = p_id order by e.id;
end $$;

revoke execute on function public.admin_overview(int), public.admin_withdrawal_events(uuid) from public, anon;
grant execute on function public.admin_overview(int), public.admin_withdrawal_events(uuid) to authenticated;

-- ===== patch-04-settings.sql (included here for fresh installs) =====
-- Patch 04: admin settings that always work and apply at once.
-- * Every setting is checked by type (on/off, whole number, decimal, text) and stored clean,
--   so "5%", " 10 ", "2,5" or "true" typed by an admin are understood.
-- * Setting readers are tolerant: a badly typed value can never crash a game or a payment;
--   the safe default is used instead.
-- * Adds any missing setting rows so every setting shows in Admin -> Paramèt.
-- No game rule, balance or payment logic changes. Run once in SQL Editor after patch-02 and patch-03. Safe to run again.

insert into public.settings(key, value) values
  ('rake_percent', '0'), ('demo_mode', 'false'), ('demo_bonus', '1000'), ('min_stake', '1'), ('max_stake', '1000000'),
  ('sales_open', 'false'), ('turn_seconds', '45'), ('reveal_seconds', '8'), ('two_player_draw', 'true'),
  ('kabes_same_ends', 'true'), ('admin_require_mfa', 'true'), ('moncash_number', '""'), ('natcash_number', '""'),
  ('bazik_payments', 'false'), ('withdrawals_open', 'false'), ('token_htg_rate', '0'), ('withdraw_min_tokens', '100'),
  ('withdraw_max_tokens', '20000'), ('withdraw_fee_percent', '0'), ('withdraw_auto_daily_htg', '5000')
on conflict (key) do nothing;

-- "5%", " 10 ", "2,5", "1 000" -> number; anything else -> null.
create or replace function public._to_num(p text)
returns numeric language plpgsql immutable as $$
declare v text := regexp_replace(lower(coalesce(p, '')), '[\s%]|htg|tk|token', '', 'g');
begin
  v := replace(v, ',', '.');
  if v ~ '^-?[0-9]+(\.[0-9]+)?$' then return v::numeric; end if;
  return null;
end $$;

create or replace function public._to_bool(p text)
returns boolean language sql immutable as $$
  select case when lower(trim(coalesce(p, ''))) in ('true','t','1','yes','on','wi') then true
              when lower(trim(coalesce(p, ''))) in ('false','f','0','no','off','non') then false end;
$$;

create or replace function public.setting_int(p_key text, p_default bigint)
returns bigint language sql stable security definer set search_path = public as $$
  select coalesce((select trunc(public._to_num(value #>> '{}'))::bigint from public.settings where key = p_key), p_default);
$$;
create or replace function public.setting_bool(p_key text, p_default boolean)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select public._to_bool(value #>> '{}') from public.settings where key = p_key), p_default);
$$;
create or replace function public.setting_num(p_key text, p_default numeric)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce((select public._to_num(value #>> '{}') from public.settings where key = p_key), p_default);
$$;

-- Withdrawal / shop values read through the tolerant reader too.
create or replace function public.shop_info()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'sales_open', public.setting_bool('sales_open', false),
    'bazik_payments', public.setting_bool('bazik_payments', false),
    'withdrawals_open', public.setting_bool('withdrawals_open', false) and public.setting_num('token_htg_rate', 0) > 0,
    'token_htg_rate', public.setting_num('token_htg_rate', 0),
    'withdraw_min_tokens', public.setting_int('withdraw_min_tokens', 100),
    'withdraw_max_tokens', public.setting_int('withdraw_max_tokens', 20000),
    'withdraw_fee_percent', public.setting_num('withdraw_fee_percent', 0));
$$;

create or replace function public.admin_set_setting(p_key text, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  raw text := p_value #>> '{}';
  n numeric; b boolean; v jsonb;
  bools text[] := array['sales_open','demo_mode','two_player_draw','kabes_same_ends','admin_require_mfa','bazik_payments','withdrawals_open'];
  -- key -> [min, max, whole number?]
  lim jsonb := '{
    "rake_percent": [0, 50, true], "demo_bonus": [0, 1000000, true], "min_stake": [1, 10000000, true], "max_stake": [1, 1000000000, true],
    "turn_seconds": [15, 120, true], "reveal_seconds": [2, 30, true], "token_htg_rate": [0, 1000, false],
    "withdraw_min_tokens": [1, 10000000, true], "withdraw_max_tokens": [1, 10000000, true], "withdraw_fee_percent": [0, 50, false],
    "withdraw_auto_daily_htg": [0, 1000000, true]}';
begin
  perform public._require_admin();
  if p_key = any(bools) then
    b := public._to_bool(raw);
    if b is null then raise exception 'setting_bool_expected'; end if;
    v := to_jsonb(b);
  elsif lim ? p_key then
    n := public._to_num(raw);
    if n is null then raise exception 'setting_number_expected'; end if;
    if (lim -> p_key ->> 2)::boolean and n <> trunc(n) then raise exception 'setting_whole_number'; end if;
    if n < (lim -> p_key ->> 0)::numeric or n > (lim -> p_key ->> 1)::numeric then raise exception 'setting_out_of_range'; end if;
    if p_key = 'max_stake' and n < public.setting_int('min_stake', 1) then raise exception 'setting_min_max'; end if;
    if p_key = 'min_stake' and n > public.setting_int('max_stake', 1000000) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_max_tokens' and n < public.setting_int('withdraw_min_tokens', 100) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_min_tokens' and n > public.setting_int('withdraw_max_tokens', 20000) then raise exception 'setting_min_max'; end if;
    v := to_jsonb(n);
  elsif p_key in ('moncash_number','natcash_number') then
    if char_length(trim(coalesce(raw, ''))) > 40 then raise exception 'setting_out_of_range'; end if;
    v := to_jsonb(trim(coalesce(raw, '')));
  else
    raise exception 'invalid_setting';
  end if;
  insert into public.settings(key, value, updated_at) values (p_key, v, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  perform public._audit('setting', p_key, jsonb_build_object('value', v));
end $$;

revoke execute on function public._to_num(text), public._to_bool(text), public.setting_num(text, numeric) from public, anon, authenticated;
grant execute on function public.shop_info(), public.admin_set_setting(text, jsonb) to authenticated;

-- ===== patch-05-custom-buy.sql (included here for fresh installs) =====
-- Patch 05: buy any number of tokens, and no phone number when paying through Bazik (the MonCash page asks for it).
-- Adds 3 settings (Admin -> Paramèt): buy_htg_per_token (0 = custom amount off), buy_min_tokens, buy_max_tokens.
-- Same checks and same crediting as the packs: tokens are credited only by a confirmed payment.
-- Run once in SQL Editor after patch-04. Safe to run again.

insert into public.settings(key, value) values
  ('buy_htg_per_token', '0'), ('buy_min_tokens', '10'), ('buy_max_tokens', '30000')
on conflict (key) do nothing;

-- Creates a payment for p_tokens tokens at buy_htg_per_token HTG each.
-- The phone is optional only for MonCash through Bazik (the MonCash page asks for it); manual payments still need it.
create or replace function public.payment_create_custom(p_tokens bigint, p_provider public.payment_provider, p_phone text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_rate numeric; v_price numeric; v_id uuid; v_phone text := ''; v_bazik boolean;
begin
  select * into p from public.profiles where id = auth.uid();
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if not public.setting_bool('sales_open', false) then raise exception 'sales_closed'; end if;
  v_rate := public.setting_num('buy_htg_per_token', 0);
  if v_rate <= 0 then raise exception 'custom_amount_off'; end if;
  if p_tokens is null or p_tokens < public.setting_int('buy_min_tokens', 10) then raise exception 'buy_too_small'; end if;
  if p_tokens > public.setting_int('buy_max_tokens', 30000) then raise exception 'buy_too_big'; end if;
  v_price := round(p_tokens * v_rate, 2);
  if v_price < 1 then raise exception 'buy_too_small'; end if;
  if v_price > 75000 then raise exception 'buy_too_big'; end if;          -- MonCash limit per transaction
  v_bazik := p_provider = 'moncash' and public.setting_bool('bazik_payments', false);
  if not v_bazik or coalesce(p_phone, '') <> '' then
    v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
    if length(v_phone) = 11 and v_phone like '509%' then v_phone := substr(v_phone, 4); end if;
    if v_phone !~ '^[0-9]{8}$' then raise exception 'invalid_phone'; end if;
    v_phone := '+509' || v_phone;
  end if;
  if (select count(*) from public.payments where user_id = p.id and status = 'pending' and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'too_many_payments';
  end if;
  insert into public.payments(user_id, pack_id, tokens, price_htg, provider, payer_phone)
    values (p.id, null, p_tokens, v_price, p_provider, v_phone) returning id into v_id;
  insert into public.payment_events(payment_id, kind, data) values (v_id, 'created', jsonb_build_object('custom', true));
  return jsonb_build_object('id', v_id, 'price_htg', v_price, 'tokens', p_tokens,
    'merchant_number', public.setting_text(p_provider::text || '_number', ''), 'provider', p_provider, 'phone', v_phone);
end $$;

-- Packs: same as before, but the phone is optional for MonCash through Bazik.
create or replace function public.payment_create(p_pack smallint, p_provider public.payment_provider, p_phone text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare k public.token_packs; v_id uuid; p public.profiles; v_phone text := ''; v_number text; v_bazik boolean;
begin
  select * into p from public.profiles where id = auth.uid();
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if not public.setting_bool('sales_open', false) then raise exception 'sales_closed'; end if;
  select * into k from public.token_packs where id = p_pack and active;
  if not found or k.price_htg is null then raise exception 'pack_unavailable'; end if;
  v_bazik := p_provider = 'moncash' and public.setting_bool('bazik_payments', false);
  if not v_bazik or coalesce(p_phone, '') <> '' then
    v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
    if length(v_phone) = 11 and v_phone like '509%' then v_phone := substr(v_phone, 4); end if;
    if v_phone !~ '^[0-9]{8}$' then raise exception 'invalid_phone'; end if;
    v_phone := '+509' || v_phone;
  end if;
  if (select count(*) from public.payments where user_id = p.id and status = 'pending' and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'too_many_payments';
  end if;
  insert into public.payments(user_id, pack_id, tokens, price_htg, provider, payer_phone)
    values (p.id, k.id, k.tokens, k.price_htg, p_provider, v_phone) returning id into v_id;
  insert into public.payment_events(payment_id, kind) values (v_id, 'created');
  v_number := public.setting_text(p_provider::text || '_number', '');
  return jsonb_build_object('id', v_id, 'price_htg', k.price_htg, 'tokens', k.tokens, 'merchant_number', v_number,
    'provider', p_provider, 'phone', v_phone);
end $$;

create or replace function public.shop_info()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'sales_open', public.setting_bool('sales_open', false),
    'bazik_payments', public.setting_bool('bazik_payments', false),
    'buy_htg_per_token', public.setting_num('buy_htg_per_token', 0),
    'buy_min_tokens', public.setting_int('buy_min_tokens', 10),
    'buy_max_tokens', public.setting_int('buy_max_tokens', 30000),
    'withdrawals_open', public.setting_bool('withdrawals_open', false) and public.setting_num('token_htg_rate', 0) > 0,
    'token_htg_rate', public.setting_num('token_htg_rate', 0),
    'withdraw_min_tokens', public.setting_int('withdraw_min_tokens', 100),
    'withdraw_max_tokens', public.setting_int('withdraw_max_tokens', 20000),
    'withdraw_fee_percent', public.setting_num('withdraw_fee_percent', 0));
$$;

create or replace function public.admin_set_setting(p_key text, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  raw text := p_value #>> '{}';
  n numeric; b boolean; v jsonb;
  bools text[] := array['sales_open','demo_mode','two_player_draw','kabes_same_ends','admin_require_mfa','bazik_payments','withdrawals_open'];
  -- key -> [min, max, whole number?]
  lim jsonb := '{
    "rake_percent": [0, 50, true], "demo_bonus": [0, 1000000, true], "min_stake": [1, 10000000, true], "max_stake": [1, 1000000000, true],
    "turn_seconds": [15, 120, true], "reveal_seconds": [2, 30, true], "token_htg_rate": [0, 1000, false],
    "withdraw_min_tokens": [1, 10000000, true], "withdraw_max_tokens": [1, 10000000, true], "withdraw_fee_percent": [0, 50, false],
    "withdraw_auto_daily_htg": [0, 1000000, true], "buy_htg_per_token": [0, 1000, false],
    "buy_min_tokens": [1, 10000000, true], "buy_max_tokens": [1, 10000000, true]}';
begin
  perform public._require_admin();
  if p_key = any(bools) then
    b := public._to_bool(raw);
    if b is null then raise exception 'setting_bool_expected'; end if;
    v := to_jsonb(b);
  elsif lim ? p_key then
    n := public._to_num(raw);
    if n is null then raise exception 'setting_number_expected'; end if;
    if (lim -> p_key ->> 2)::boolean and n <> trunc(n) then raise exception 'setting_whole_number'; end if;
    if n < (lim -> p_key ->> 0)::numeric or n > (lim -> p_key ->> 1)::numeric then raise exception 'setting_out_of_range'; end if;
    if p_key = 'max_stake' and n < public.setting_int('min_stake', 1) then raise exception 'setting_min_max'; end if;
    if p_key = 'min_stake' and n > public.setting_int('max_stake', 1000000) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_max_tokens' and n < public.setting_int('withdraw_min_tokens', 100) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_min_tokens' and n > public.setting_int('withdraw_max_tokens', 20000) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_max_tokens' and n < public.setting_int('buy_min_tokens', 10) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_min_tokens' and n > public.setting_int('buy_max_tokens', 30000) then raise exception 'setting_min_max'; end if;
    v := to_jsonb(n);
  elsif p_key in ('moncash_number','natcash_number') then
    if char_length(trim(coalesce(raw, ''))) > 40 then raise exception 'setting_out_of_range'; end if;
    v := to_jsonb(trim(coalesce(raw, '')));
  else
    raise exception 'invalid_setting';
  end if;
  insert into public.settings(key, value, updated_at) values (p_key, v, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  perform public._audit('setting', p_key, jsonb_build_object('value', v));
end $$;

revoke execute on function public.payment_create_custom(bigint, public.payment_provider, text) from public, anon;
grant execute on function public.payment_create_custom(bigint, public.payment_provider, text), public.payment_create(smallint, public.payment_provider, text),
  public.shop_info(), public.admin_set_setting(text, jsonb) to authenticated;

-- ===== patch-06-demo.sql (included here for fresh installs) =====
-- Patch 06: demo tokens separate from real tokens.
-- * profiles.demo_balance: a second wallet, for demo tables only. Demo tokens can never be bought, withdrawn,
--   staked on a real table or turned into real tokens.
-- * game_tables.is_demo: a demo table takes and pays demo tokens; no commission; real stats/ranking unchanged.
-- * ledger.wallet ('real' | 'demo'): every movement says which wallet it touched.
-- * New players get demo_bonus demo tokens; demo_refill() tops a player back up (once an hour).
-- Real-token logic (purchases, withdrawals, real tables) is unchanged. Run once in SQL Editor after patch-05. Safe to run again.

alter table public.profiles add column if not exists demo_balance bigint not null default 0;
do $$ begin
  alter table public.profiles add constraint profiles_demo_balance_check check (demo_balance >= 0);
exception when duplicate_object then null; end $$;
alter table public.ledger add column if not exists wallet text not null default 'real';
do $$ begin
  alter table public.ledger add constraint ledger_wallet_check check (wallet in ('real','demo'));
exception when duplicate_object then null; end $$;
alter table public.game_tables add column if not exists is_demo boolean not null default false;
create index if not exists ledger_user_wallet_idx on public.ledger (user_id, wallet, id desc);

-- Both balances can only change through the ledger.
create or replace function public.guard_balance()
returns trigger language plpgsql as $$
begin
  if (new.balance is distinct from old.balance or new.demo_balance is distinct from old.demo_balance)
     and coalesce(current_setting('tize.ledger_ok', true), '') <> 'on' then
    raise exception 'balance can only change through the ledger';
  end if;
  return new;
end $$;
create or replace function public.guard_balance_insert()
returns trigger language plpgsql as $$ begin new.balance := 0; new.demo_balance := 0; return new; end $$;

-- The only way to move tokens. The wallet is chosen here, never by the caller:
-- demo wallet for 'demo' credits and for anything on a demo table, real wallet for everything else.
create or replace function public._ledger_move(
  p_user uuid, p_delta bigint, p_kind public.ledger_kind, p_ref text,
  p_table uuid, p_payment uuid, p_note text, p_actor uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_bal bigint; v_demo boolean;
begin
  v_demo := p_kind = 'demo' or (p_table is not null and coalesce((select is_demo from public.game_tables where id = p_table), false));
  if v_demo and p_kind not in ('demo','stake','win','refund') then raise exception 'demo_wallet_only_for_games'; end if;
  if p_delta = 0 then
    return (select case when v_demo then demo_balance else balance end from public.profiles where id = p_user);
  end if;
  select case when v_demo then demo_balance else balance end into v_bal from public.profiles where id = p_user for update;
  if not found then raise exception 'user_not_found'; end if;
  if v_bal + p_delta < 0 then raise exception '%', case when v_demo then 'insufficient_demo_tokens' else 'insufficient_tokens' end; end if;
  perform set_config('tize.ledger_ok', 'on', true);
  if v_demo then update public.profiles set demo_balance = v_bal + p_delta where id = p_user;
  else update public.profiles set balance = v_bal + p_delta where id = p_user; end if;
  perform set_config('tize.ledger_ok', 'off', true);
  insert into public.ledger(user_id, delta, balance_after, kind, ref, table_id, payment_id, note, actor_id, wallet)
    values (p_user, p_delta, v_bal + p_delta, p_kind, p_ref, p_table, p_payment, p_note, p_actor, case when v_demo then 'demo' else 'real' end);
  return v_bal + p_delta;
end $$;

drop function if exists public._check_can_stake(uuid, bigint);
create or replace function public._check_can_stake(p_user uuid, p_stake bigint, p_demo boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_today bigint;
begin
  select * into p from public.profiles where id = p_user;
  if not found then raise exception 'user_not_found'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if p.self_excluded_until is not null and p.self_excluded_until > now() then raise exception 'self_excluded'; end if;
  if p_stake < public.setting_int('min_stake', 1) or p_stake > public.setting_int('max_stake', 1000000) then
    raise exception 'invalid_stake';
  end if;
  if p.daily_stake_limit is not null and not p_demo then   -- the daily limit counts real tokens only
    select coalesce(-sum(delta) filter (where kind = 'stake'), 0) - coalesce(sum(delta) filter (where kind = 'refund'), 0)
      into v_today from public.ledger where user_id = p_user and wallet = 'real' and created_at > now() - interval '24 hours';
    if v_today + p_stake > p.daily_stake_limit then raise exception 'daily_limit'; end if;
  end if;
end $$;

create or replace function public._seat_user(p_table uuid, p_user uuid, p_seat int)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_name text;
begin
  select * into t from public.game_tables where id = p_table for update;
  perform public._check_can_stake(p_user, t.stake, t.is_demo);
  select name into v_name from public.profiles where id = p_user;
  perform public._ledger_move(p_user, -t.stake, 'stake', 'tab', p_table, null, null, null);
  insert into public.table_seats(table_id, user_id, seat, escrow) values (p_table, p_user, p_seat, t.stake);
  insert into public.game_hands(table_id, seat, user_id) values (p_table, p_seat, p_user)
    on conflict (table_id, seat) do update set user_id = excluded.user_id, tiles = '[]';
  t.names[p_seat + 1] := v_name;
  update public.game_tables set pot = pot + t.stake, names = t.names, version = version + 1 where id = p_table;
end $$;

create or replace function public._start(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_rake bigint;
begin
  select * into t from public.game_tables where id = p_table for update;
  v_rake := case when t.is_demo then 0 else floor(t.pot * public.setting_int('rake_percent', 0) / 100.0) end;   -- no commission on demo tables
  update public.game_tables set status = 'playing', started_at = now(), rake = v_rake, prize = t.pot - v_rake,
    scores = array_fill(0, array[t.size]), kabes = array_fill(0, array[t.size]), starter = null
  where id = p_table;
  update public.profiles p set matches_played = matches_played + 1, tokens_staked = tokens_staked + s.escrow
    from public.table_seats s where s.table_id = p_table and s.user_id = p.id and not t.is_demo;   -- stats count real matches only
  perform public._flag_shared_network(p_table);
  perform public._deal(p_table);
end $$;

create or replace function public._settle(p_table uuid, p_winner_seat int, p_finish public.finish_kind)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_winner uuid; s record;
begin
  select * into t from public.game_tables where id = p_table for update;
  if t.status <> 'playing' then return; end if;                     -- exactly once
  select user_id into v_winner from public.table_seats where table_id = p_table and seat = p_winner_seat and status = 'held';
  update public.table_seats set status = 'settled' where table_id = p_table and status = 'held';
  if t.prize > 0 then perform public._ledger_move(v_winner, t.prize, 'win', 'match', p_table, null, null, null); end if;
  update public.game_tables set status = 'finished', ended_at = now(), winner_seat = p_winner_seat, winner_id = v_winner,
    finish = p_finish, deadline = null, reveal_until = null, version = version + 1 where id = p_table;
  if not t.is_demo then   -- stats and ranking count real matches only
    update public.profiles set matches_won = matches_won + 1, tokens_won = tokens_won + t.prize, wins_reached_at = now()
      where id = v_winner;
  end if;
  for s in select ts.user_id, ts.seat from public.table_seats ts where ts.table_id = p_table loop
    if coalesce(t.kabes[s.seat + 1], 0) > 0 and not t.is_demo then
      update public.profiles set kabes_count = kabes_count + t.kabes[s.seat + 1] where id = s.user_id;
      update public.table_seats set kabes = t.kabes[s.seat + 1] where table_id = p_table and user_id = s.user_id;
    end if;
  end loop;
  perform public._flag_repeat_winner(p_table, v_winner);
end $$;

create or replace function public._refund_all(p_table uuid, p_reason text)
returns int language plpgsql security definer set search_path = public as $$
declare t public.game_tables; s record; v_n int := 0;
begin
  select * into t from public.game_tables where id = p_table for update;
  if not found or t.status in ('finished','cancelled') then return 0; end if;
  for s in select * from public.table_seats where table_id = p_table and status = 'held' for update loop
    perform public._ledger_move(s.user_id, s.escrow, 'refund', p_reason, p_table, null, null, null);
    update public.table_seats set status = 'refunded' where table_id = p_table and user_id = s.user_id;
    v_n := v_n + 1;
  end loop;
  if t.status = 'playing' and not t.is_demo then
    update public.profiles p set matches_played = greatest(matches_played - 1, 0), tokens_staked = greatest(tokens_staked - s2.escrow, 0)
      from public.table_seats s2 where s2.table_id = p_table and s2.user_id = p.id;
  end if;
  update public.game_tables set status = 'cancelled', ended_at = now(), deadline = null, version = version + 1 where id = p_table;
  return v_n;
end $$;

drop function if exists public._create_table(uuid, int, public.match_mode, int, bigint, uuid);
create or replace function public._create_table(p_user uuid, p_size int, p_mode public.match_mode, p_target int, p_stake bigint, p_rematch_of uuid, p_demo boolean default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
  -- a rematch stays demo (or real) like the table it comes from
  v_demo boolean := coalesce(p_demo, (select is_demo from public.game_tables where id = p_rematch_of), false);
begin
  if p_size not in (2, 4) then raise exception 'invalid_size'; end if;
  if p_target is null or not ((p_mode = 'pati' and p_target between 1 and 15) or (p_mode = 'pwen' and p_target between 5 and 200)) then
    raise exception 'invalid_target';
  end if;
  insert into public.game_tables(created_by, size, mode, target, stake, rematch_of, names,
      two_player_draw, kabes_same_ends, turn_seconds, reveal_seconds, is_demo)
    values (p_user, p_size, p_mode, p_target, p_stake, p_rematch_of, array_fill(null::text, array[p_size]),
      public.setting_bool('two_player_draw', true), public.setting_bool('kabes_same_ends', true),
      public.setting_int('turn_seconds', 45), public.setting_int('reveal_seconds', 8), v_demo)
    returning id into v_id;
  perform public._seat_user(v_id, p_user, 0);
  return v_id;
end $$;

drop function if exists public.table_create(int, public.match_mode, int, bigint);
create or replace function public.table_create(p_size int, p_mode public.match_mode, p_target int, p_stake bigint, p_demo boolean default false)
returns uuid language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return public._create_table(auth.uid(), p_size, p_mode, p_target, p_stake, null, coalesce(p_demo, false));
exception when unique_violation then raise exception 'one_active_seat';
end $$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_name  text := trim(coalesce(new.raw_user_meta_data->>'name', ''));
  v_adult boolean := coalesce((new.raw_user_meta_data->>'adult')::boolean, false);
begin
  if not v_adult then raise exception 'adult_required'; end if;
  if v_name !~ '^[[:alnum:]_ ]{3,16}$' then raise exception 'invalid_name'; end if;
  if exists (select 1 from public.profiles where name = v_name::citext) then raise exception 'name_taken'; end if;
  insert into public.profiles(id, name, is_adult) values (new.id, v_name, true);
  -- Every new player gets demo tokens (demo wallet only: they can never be withdrawn or mixed with real tokens).
  if public.setting_int('demo_bonus', 0) > 0 then
    perform public._ledger_move(new.id, public.setting_int('demo_bonus', 0), 'demo', 'enskripsyon', null, null, 'Demo tokens', null);
  end if;
  return new;
end $$;

-- Tops the player's demo wallet back up to demo_bonus, at most once an hour.
create or replace function public.demo_refill()
returns bigint language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_bonus bigint := public.setting_int('demo_bonus', 0);
begin
  select * into p from public.profiles where id = auth.uid();
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if v_bonus <= 0 then raise exception 'demo_off'; end if;
  if p.demo_balance >= v_bonus then return p.demo_balance; end if;
  if exists (select 1 from public.ledger where user_id = p.id and kind = 'demo' and created_at > now() - interval '1 hour') then
    raise exception 'demo_refill_wait';
  end if;
  return public._ledger_move(p.id, v_bonus - p.demo_balance, 'demo', 'rechaj', null, null, 'Demo tokens', null);
end $$;

create or replace function public.admin_users(p_q text default '', p_page int default 0)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select to_jsonb(x) from (
    select p.id, p.name, u.email, p.phone, p.balance, p.demo_balance, p.role, p.suspended, p.matches_played, p.matches_won, p.created_at
    from public.profiles p join auth.users u on u.id = p.id
    where coalesce(p_q, '') = '' or p.name ilike '%' || p_q || '%' or u.email ilike '%' || p_q || '%' or p.phone ilike '%' || p_q || '%'
    order by p.created_at desc limit 50 offset greatest(p_page, 0) * 50) x;
end $$;

-- Existing players: give them their demo tokens once.
do $$
declare r record; v_bonus bigint := public.setting_int('demo_bonus', 0);
begin
  if v_bonus <= 0 then return; end if;
  for r in select id from public.profiles p where demo_balance = 0
             and not exists (select 1 from public.ledger l where l.user_id = p.id and l.wallet = 'demo') loop
    perform public._ledger_move(r.id, v_bonus, 'demo', 'enskripsyon', null, null, 'Demo tokens', null);
  end loop;
end $$;

revoke execute on function public._check_can_stake(uuid, bigint, boolean), public._create_table(uuid, int, public.match_mode, int, bigint, uuid, boolean)
  from public, anon, authenticated;
revoke execute on function public.table_create(int, public.match_mode, int, bigint, boolean), public.demo_refill() from public, anon;
grant execute on function public.table_create(int, public.match_mode, int, bigint, boolean), public.demo_refill() to authenticated;

-- ===== patch-07-friends.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-07-friends.sql  (run AFTER patch-06-demo.sql, in the Supabase SQL Editor)
-- Friends, who is online, and table invitations.
--
-- * friendships: one row per pair of players (user_a < user_b). Status pending,
--   accepted, declined or removed. Rows are never deleted (Realtime would show the
--   deleted key to everyone), they only change status.
-- * presence: last time each player's app said "I'm here" (heartbeat every ~45 s).
--   A player is online if seen in the last 90 s. Only accepted friends see it.
-- * table_invites: a seated player invites a friend to a waiting table. The friend
--   accepts (joins the table, normal stake rules) or declines.
-- Nothing here moves tokens: joining goes through the same table_join as the lobby.
-- Safe to run more than once.
-- =============================================================================

create table if not exists public.friendships (
  user_a     uuid not null references public.profiles(id) on delete cascade,
  user_b     uuid not null references public.profiles(id) on delete cascade,
  requester  uuid not null references public.profiles(id) on delete cascade,
  status     text not null default 'pending' check (status in ('pending','accepted','declined','removed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_a, user_b),
  check (user_a < user_b),
  check (requester in (user_a, user_b))
);
create index if not exists friendships_b_idx on public.friendships (user_b);

create table if not exists public.presence (
  user_id   uuid primary key references public.profiles(id) on delete cascade,
  last_seen timestamptz not null default now()
);

create table if not exists public.table_invites (
  id         bigint generated always as identity primary key,
  table_id   uuid not null references public.game_tables(id) on delete cascade,
  from_user  uuid not null references public.profiles(id) on delete cascade,
  to_user    uuid not null references public.profiles(id) on delete cascade,
  status     text not null default 'pending' check (status in ('pending','accepted','declined')),
  created_at timestamptz not null default now(),
  check (from_user <> to_user)
);
create index if not exists table_invites_to_idx on public.table_invites (to_user, status, created_at desc);
create index if not exists table_invites_from_idx on public.table_invites (from_user, created_at desc);

alter table public.friendships   enable row level security;
alter table public.presence      enable row level security;
alter table public.table_invites enable row level security;
-- Players read only rows they are part of (needed for live updates). Writes go through the functions below.
drop policy if exists friendships_select_own on public.friendships;
create policy friendships_select_own on public.friendships for select to authenticated using (auth.uid() in (user_a, user_b));
drop policy if exists invites_select_own on public.table_invites;
create policy invites_select_own on public.table_invites for select to authenticated using (auth.uid() in (from_user, to_user));
-- presence: no policy, so nobody reads it directly. friends_list() shows it to friends only.
revoke all on public.friendships, public.presence, public.table_invites from anon, authenticated;
grant select on public.friendships, public.table_invites to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.friendships;
exception when duplicate_object then null; when undefined_object then raise notice 'supabase_realtime publication not found';
end $$;
do $$ begin
  alter publication supabase_realtime add table public.table_invites;
exception when duplicate_object then null; when undefined_object then raise notice 'supabase_realtime publication not found';
end $$;

-- ---------------------------------------------------------------------------
-- Presence
-- ---------------------------------------------------------------------------
create or replace function public.heartbeat()
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  insert into public.presence (user_id, last_seen) values (auth.uid(), now())
    on conflict (user_id) do update set last_seen = now();
end $$;

-- On log out: show offline right away.
create or replace function public.presence_off()
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.presence set last_seen = now() - interval '91 seconds' where user_id = auth.uid();
end $$;

create or replace function public._is_online(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select last_seen > now() - interval '90 seconds' from public.presence where user_id = p_user), false);
$$;

-- ---------------------------------------------------------------------------
-- Friends
-- ---------------------------------------------------------------------------
-- Find players by the start of their name (names only, 10 at most).
create or replace function public.player_search(p_q text)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); q text := btrim(coalesce(p_q, ''));
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if char_length(q) < 2 then return; end if;
  q := replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_');
  return query select jsonb_build_object('name', p.name,
      'relation', case when f.status = 'accepted' then 'friend'
                       when f.status = 'pending' and f.requester = me then 'outgoing'
                       when f.status = 'pending' then 'incoming' else 'none' end)
    from public.profiles p
    left join public.friendships f on f.user_a = least(me, p.id) and f.user_b = greatest(me, p.id)
    where p.id <> me and not p.suspended and p.name::text ilike q || '%'
    order by char_length(p.name), p.name limit 10;
end $$;

create or replace function public.friend_request(p_name text)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); other uuid; f public.friendships; a uuid; b uuid;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id = me and suspended) then raise exception 'account_suspended'; end if;
  select id into other from public.profiles where name = btrim(coalesce(p_name, ''))::citext and not suspended;
  if other is null then raise exception 'player_not_found'; end if;
  if other = me then raise exception 'cannot_friend_self'; end if;
  a := least(me, other); b := greatest(me, other);
  select * into f from public.friendships where user_a = a and user_b = b for update;
  if found then
    if f.status = 'accepted' then raise exception 'already_friends'; end if;
    if f.status = 'pending' and f.requester = me then raise exception 'friend_request_pending'; end if;
    if f.status = 'pending' then   -- they already asked me: accept
      update public.friendships set status = 'accepted', updated_at = now() where user_a = a and user_b = b;
      return 'accepted';
    end if;
    -- After a refusal, the same person waits 7 days before asking again.
    if f.status = 'declined' and f.requester = me and f.updated_at > now() - interval '7 days' then
      raise exception 'friend_request_wait';
    end if;
  end if;
  if (select count(*) from public.friendships where requester = me and status = 'pending') >= 30 then
    raise exception 'too_many_requests';
  end if;
  if (select count(*) from public.friendships where me in (user_a, user_b) and status = 'accepted') >= 500 then
    raise exception 'too_many_friends';
  end if;
  insert into public.friendships (user_a, user_b, requester, status)
    values (a, b, me, 'pending')
    on conflict (user_a, user_b) do update set requester = me, status = 'pending', created_at = now(), updated_at = now();
  return 'pending';
end $$;

create or replace function public.friend_respond(p_user uuid, p_accept boolean)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  update public.friendships set status = case when p_accept then 'accepted' else 'declined' end, updated_at = now()
    where user_a = least(me, p_user) and user_b = greatest(me, p_user) and status = 'pending' and requester <> me;
  if not found then raise exception 'friend_request_not_found'; end if;
end $$;

-- Remove a friend, or cancel a request I sent.
create or replace function public.friend_remove(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  update public.friendships set status = 'removed', updated_at = now()
    where user_a = least(me, p_user) and user_b = greatest(me, p_user)
      and (status = 'accepted' or (status = 'pending' and requester = me));
end $$;

-- My friends and requests. Online status and current table are shown to accepted friends only.
create or replace function public.friends_list()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  return query
  select jsonb_build_object(
      'id', p.id, 'name', p.name,
      'status', case when f.status = 'accepted' then 'friend' when f.requester = me then 'outgoing' else 'incoming' end,
      'online', f.status = 'accepted' and public._is_online(p.id),
      'last_seen', case when f.status = 'accepted' then (select last_seen from public.presence where user_id = p.id) end,
      'table', case when f.status = 'accepted' then (
        select jsonb_build_object('id', t.id, 'status', t.status, 'size', t.size, 'mode', t.mode, 'target', t.target,
                                  'stake', t.stake, 'is_demo', t.is_demo,
                                  'seated', (select count(*) from public.table_seats x where x.table_id = t.id))
        from public.table_seats s join public.game_tables t on t.id = s.table_id
        where s.user_id = p.id and s.status = 'held' and t.status in ('waiting','playing') limit 1) end,
      'since', f.updated_at)
  from public.friendships f
  join public.profiles p on p.id = case when f.user_a = me then f.user_b else f.user_a end
  where me in (f.user_a, f.user_b) and f.status in ('accepted','pending')
  order by (f.status = 'pending' and f.requester <> me) desc,
           (f.status = 'accepted' and public._is_online(p.id)) desc, p.name;
end $$;

-- ---------------------------------------------------------------------------
-- Table invitations
-- ---------------------------------------------------------------------------
create or replace function public.table_invite(p_table uuid, p_friend uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t public.game_tables; v_id bigint;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into t from public.game_tables where id = p_table;
  if not found or t.status <> 'waiting' then raise exception 'table_unavailable'; end if;
  if not exists (select 1 from public.table_seats where table_id = p_table and user_id = me and status = 'held') then
    raise exception 'not_seated';
  end if;
  if not exists (select 1 from public.friendships where user_a = least(me, p_friend) and user_b = greatest(me, p_friend) and status = 'accepted') then
    raise exception 'not_friends';
  end if;
  if exists (select 1 from public.table_seats where table_id = p_table and user_id = p_friend) then raise exception 'friend_already_at_table'; end if;
  select id into v_id from public.table_invites where table_id = p_table and to_user = p_friend and status = 'pending';
  if v_id is not null then return v_id; end if;
  if (select count(*) from public.table_invites where from_user = me and created_at > now() - interval '10 minutes') >= 20 then
    raise exception 'too_many_invites';
  end if;
  insert into public.table_invites (table_id, from_user, to_user) values (p_table, me, p_friend) returning id into v_id;
  return v_id;
end $$;

-- Invitations waiting for me (tables still open, last 15 minutes).
create or replace function public.my_invites()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return query
  select jsonb_build_object('id', i.id, 'table_id', t.id, 'from', p.name, 'size', t.size, 'mode', t.mode,
                            'target', t.target, 'stake', t.stake, 'is_demo', t.is_demo,
                            'seated', (select count(*) from public.table_seats x where x.table_id = t.id),
                            'created_at', i.created_at)
  from public.table_invites i
  join public.game_tables t on t.id = i.table_id
  join public.profiles p on p.id = i.from_user
  where i.to_user = auth.uid() and i.status = 'pending' and t.status = 'waiting'
    and i.created_at > now() - interval '15 minutes'
  order by i.created_at desc limit 10;
end $$;

-- Accept = join the table (same checks and stake as the lobby). Returns the table id.
create or replace function public.invite_respond(p_invite bigint, p_accept boolean)
returns uuid language plpgsql security definer set search_path = public as $$
declare i public.table_invites;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select * into i from public.table_invites where id = p_invite and to_user = auth.uid() for update;
  if not found or i.status <> 'pending' then raise exception 'invite_not_found'; end if;
  if not p_accept then
    update public.table_invites set status = 'declined' where id = p_invite;
    return null;
  end if;
  perform public.table_join(i.table_id);
  update public.table_invites set status = 'accepted' where id = p_invite;
  return i.table_id;
end $$;

revoke execute on function public._is_online(uuid) from public, anon, authenticated;
revoke execute on function public.heartbeat(), public.presence_off(), public.player_search(text), public.friend_request(text),
  public.friend_respond(uuid, boolean), public.friend_remove(uuid), public.friends_list(),
  public.table_invite(uuid, uuid), public.my_invites(), public.invite_respond(bigint, boolean) from public, anon;
grant execute on function public.heartbeat(), public.presence_off(), public.player_search(text), public.friend_request(text),
  public.friend_respond(uuid, boolean), public.friend_remove(uuid), public.friends_list(),
  public.table_invite(uuid, uuid), public.my_invites(), public.invite_respond(bigint, boolean) to authenticated;

-- ===== patch-08-profile.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-08-profile.sql  (run AFTER patch-07-friends.sql, in the Supabase SQL Editor)
-- Player profile: photo, change user name, city, short bio, phone.
--
-- * Photos go to the Storage bucket "avatars" (public read, 1 MB max, jpg/png/webp).
--   A player can only write inside the folder named with their own id.
-- * profile_update() checks every field on the server. The name can change once
--   every 30 days, and not while sitting at a table.
-- * admin_clear_profile() lets an admin remove a bad photo or bio (audited).
-- Nothing here moves tokens. Safe to run more than once.
-- =============================================================================

alter table public.profiles add column if not exists avatar_path text check (avatar_path is null or char_length(avatar_path) <= 120);
alter table public.profiles add column if not exists city text check (city is null or char_length(city) <= 40);
alter table public.profiles add column if not exists bio text check (bio is null or char_length(bio) <= 120);
alter table public.profiles add column if not exists name_changed_at timestamptz;

-- Storage bucket + rules (skipped on a plain Postgres test database without Supabase Storage).
do $$
begin
  if to_regclass('storage.buckets') is null then raise notice 'storage not found: avatars bucket skipped'; return; end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('avatars', 'avatars', true, 1048576, array['image/jpeg','image/png','image/webp'])
    on conflict (id) do update set public = true, file_size_limit = 1048576, allowed_mime_types = array['image/jpeg','image/png','image/webp'];
  drop policy if exists avatars_select_own on storage.objects;
  drop policy if exists avatars_insert_own on storage.objects;
  drop policy if exists avatars_update_own on storage.objects;
  drop policy if exists avatars_delete_own on storage.objects;
  create policy avatars_select_own on storage.objects for select to authenticated
    using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
  create policy avatars_insert_own on storage.objects for insert to authenticated
    with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
  create policy avatars_update_own on storage.objects for update to authenticated
    using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
  create policy avatars_delete_own on storage.objects for delete to authenticated
    using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
end $$;

-- Phone: "3712 3456", "509-3712-3456" or "+50937123456" -> "+50937123456". Empty -> null.
create or replace function public._normalize_phone(p text)
returns text language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(p, ''), '[^0-9+]', '', 'g');
begin
  if d = '' then return null; end if;
  if d ~ '^[0-9]{8}$' then d := '+509' || d;
  elsif d ~ '^509[0-9]{8}$' then d := '+' || d;
  end if;
  if d !~ '^\+509[0-9]{8}$' then raise exception 'invalid_phone'; end if;
  return d;
end $$;

-- Clean free text: trim, no control characters, collapse spaces.
create or replace function public._clean_text(p text, p_max int)
returns text language sql immutable as $$
  select nullif(left(btrim(regexp_replace(regexp_replace(coalesce(p, ''), '[[:cntrl:]]', ' ', 'g'), '\s+', ' ', 'g')), p_max), '');
$$;

create or replace function public.profile_update(p_name text, p_city text default null, p_bio text default null, p_phone text default null)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles; v_name text := btrim(coalesce(p_name, '')); v_phone text;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into p from public.profiles where id = me for update;
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if v_name is distinct from p.name::text then
    if v_name !~ '^[[:alnum:]_ ]{3,16}$' then raise exception 'invalid_name'; end if;
    if exists (select 1 from public.profiles where name = v_name::citext and id <> me) then raise exception 'name_taken'; end if;
    if p.name_changed_at is not null and p.name_changed_at > now() - interval '30 days' then raise exception 'name_change_wait'; end if;
    if exists (select 1 from public.table_seats where user_id = me and status = 'held') then raise exception 'name_change_at_table'; end if;
  end if;
  v_phone := public._normalize_phone(p_phone);
  if v_phone is not null and exists (select 1 from public.profiles where phone = v_phone and id <> me) then raise exception 'phone_taken'; end if;
  update public.profiles set
    name = case when v_name is distinct from p.name::text then v_name else name end,
    name_changed_at = case when v_name is distinct from p.name::text then now() else name_changed_at end,
    city = public._clean_text(p_city, 40),
    bio = public._clean_text(p_bio, 120),
    phone = v_phone
  where id = me;
end $$;

-- Photo: the app uploads to avatars/<my id>/<file>, then saves the path here. null = remove.
create or replace function public.profile_set_avatar(p_path text)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if p_path is not null and p_path !~ ('^' || me::text || '/[A-Za-z0-9_-]{1,40}\.(jpg|jpeg|png|webp)$') then
    raise exception 'invalid_avatar';
  end if;
  update public.profiles set avatar_path = p_path where id = me;
end $$;

-- Admin: remove a player's photo and bio (for bad content). Audited.
create or replace function public.admin_clear_profile(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  update public.profiles set avatar_path = null, bio = null where id = p_user;
  perform public._audit('clear_profile', p_user::text, '{}');
end $$;

-- My friends and requests. Online status and current table are shown to accepted friends only.
create or replace function public.friends_list()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  return query
  select jsonb_build_object(
      'id', p.id, 'name', p.name, 'avatar', p.avatar_path,
      'status', case when f.status = 'accepted' then 'friend' when f.requester = me then 'outgoing' else 'incoming' end,
      'online', f.status = 'accepted' and public._is_online(p.id),
      'last_seen', case when f.status = 'accepted' then (select last_seen from public.presence where user_id = p.id) end,
      'table', case when f.status = 'accepted' then (
        select jsonb_build_object('id', t.id, 'status', t.status, 'size', t.size, 'mode', t.mode, 'target', t.target,
                                  'stake', t.stake, 'is_demo', t.is_demo,
                                  'seated', (select count(*) from public.table_seats x where x.table_id = t.id))
        from public.table_seats s join public.game_tables t on t.id = s.table_id
        where s.user_id = p.id and s.status = 'held' and t.status in ('waiting','playing') limit 1) end,
      'since', f.updated_at)
  from public.friendships f
  join public.profiles p on p.id = case when f.user_a = me then f.user_b else f.user_a end
  where me in (f.user_a, f.user_b) and f.status in ('accepted','pending')
  order by (f.status = 'pending' and f.requester <> me) desc,
           (f.status = 'accepted' and public._is_online(p.id)) desc, p.name;
end $$;


revoke execute on function public._normalize_phone(text), public._clean_text(text, int) from public, anon, authenticated;
revoke execute on function public.profile_update(text, text, text, text), public.profile_set_avatar(text),
  public.admin_clear_profile(uuid) from public, anon;
grant execute on function public.profile_update(text, text, text, text), public.profile_set_avatar(text),
  public.admin_clear_profile(uuid) to authenticated;

-- ===== patch-09-admin-send.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-09-admin-send.sql  (run AFTER patch-08-profile.sql, in the Supabase SQL Editor)
-- Admin sends tokens by hand to any player, real or demo.
--
-- * admin_send_tokens(player, amount, wallet, reason): amount 1..1 000 000 per send,
--   reason required (5+ characters). Real tokens go in the ledger as 'adjust' (with the
--   admin's id), demo tokens as 'demo'. Every send is written to the admin audit log.
-- * Same rules as the rest of the admin panel: role admin + 2-step code (aal2).
-- Nothing else changes. Safe to run more than once.
-- =============================================================================

create or replace function public.admin_send_tokens(p_user uuid, p_amount bigint, p_wallet text, p_reason text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_admin uuid := public._require_admin(); v_bal bigint; v_reason text := btrim(coalesce(p_reason, ''));
begin
  if p_amount is null or p_amount < 1 or p_amount > 1000000 then raise exception 'send_amount_invalid'; end if;
  if p_wallet not in ('real', 'demo') then raise exception 'send_wallet_invalid'; end if;
  if char_length(v_reason) < 5 then raise exception 'reason_required'; end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception 'player_not_found'; end if;
  v_bal := public._ledger_move(p_user, p_amount, case when p_wallet = 'demo' then 'demo' else 'adjust' end::public.ledger_kind,
                               'admin', null, null, v_reason, v_admin);
  perform public._audit('send_tokens', p_user::text, jsonb_build_object('amount', p_amount, 'wallet', p_wallet, 'reason', v_reason));
  return v_bal;
end $$;

revoke execute on function public.admin_send_tokens(uuid, bigint, text, text) from public, anon;
grant execute on function public.admin_send_tokens(uuid, bigint, text, text) to authenticated;

-- ===== patch-10-kabes.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-10-kabes.sql  (run AFTER patch-09-admin-send.sql, in the Supabase SQL Editor)
-- Fix the 2 kabès rule.
--
-- 2 kabès = the last tile is not a double and its two halves fit the two ends, ONE EACH.
--   6/2 on ends 6 and 2  -> 2 kabès (8 points)
--   6/2 on ends 2 and 2  -> NOT 2 kabès: only the 2 fits, it is a plain tonbe (2 points)
-- The old setting "kabes_same_ends" no longer changes anything.
-- Only _play() changes. Matches in progress use the new rule from their next move.
-- Safe to run more than once.
-- =============================================================================

create or replace function public._play(p_table uuid, p_seat int, p_i int, p_side text)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; h jsonb; tile jsonb; a int; b int; n int; e0 int; e1 int; v_kabes boolean := false; nt jsonb;
begin
  select * into t from public.game_tables where id = p_table for update;
  if t.status <> 'playing' or t.result is not null or t.turn <> p_seat then raise exception 'not_your_turn'; end if;
  h := public._hand(p_table, p_seat);
  if not exists (select 1 from jsonb_array_elements(public._legal(h, t.chain, t.opening)) m
                 where (m->>'i')::int = p_i and m->>'side' = p_side) then
    raise exception 'illegal_move';
  end if;
  tile := h->p_i; a := (tile->>0)::int; b := (tile->>1)::int;
  n := jsonb_array_length(t.chain);
  if n > 0 then e0 := (t.chain->0->>0)::int; e1 := (t.chain->(n-1)->>1)::int; end if;
  -- 2 kabès is decided BEFORE the tile leaves the hand and the ends change.
  -- Each half must fit a DIFFERENT end: 6/2 on ends 6 and 2 is 2 kabès. If only one half
  -- fits both ends (6/2 on ends 2 and 2), it is a plain tonbe. A double is never 2 kabès.
  if jsonb_array_length(h) = 1 and a <> b and n > 0 then
    v_kabes := (a = e0 and b = e1) or (a = e1 and b = e0);
  end if;
  h := h - p_i;
  if n = 0 then
    t.chain := jsonb_build_array(jsonb_build_array(a, b));
  elsif p_side = 'L' then
    nt := case when b = e0 then jsonb_build_array(a, b) else jsonb_build_array(b, a) end;
    t.chain := jsonb_build_array(nt) || t.chain; t.first_idx := t.first_idx + 1;
  else
    nt := case when a = e1 then jsonb_build_array(a, b) else jsonb_build_array(b, a) end;
    t.chain := t.chain || jsonb_build_array(nt);
  end if;
  t.counts[p_seat + 1] := jsonb_array_length(h);
  update public.game_hands set tiles = h where table_id = p_table and seat = p_seat;
  update public.game_tables set chain = t.chain, first_idx = t.first_idx, counts = t.counts, opening = null,
    passes = 0, passed = '{}', version = version + 1 where id = p_table;
  if jsonb_array_length(h) = 0 then
    perform public._end_round(p_table, p_seat, case when v_kabes then 'kabes' when a = b then 'doub' else 'tonbe' end::public.finish_kind);
  else
    perform public._advance(p_table);
  end if;
end $$;

revoke execute on function public._play(uuid, int, int, text) from public, anon, authenticated;

-- ===== patch-11-online-emoji.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-11-online-emoji.sql  (run AFTER patch-10-kabes.sql, in the Supabase SQL Editor)
-- 1. Everyone can see who is online (not only friends) and invite them to a table.
--    A player can hide themself (profiles.show_online = false, in their profile).
--    Non-friends can only be invited while they are online; the 20-invites-per-10-minutes limit stays.
-- 2. Emoji at the table: a seated player sends one of 16 fixed emoji; the others see it
--    next to that player's seat. Max 1 every 1.5 s and 15 per minute per player.
-- Nothing here moves tokens. Safe to run more than once.
-- =============================================================================

alter table public.profiles add column if not exists show_online boolean not null default true;

-- Players online now (seen in the last 90 s), visible ones only, friends first.
create or replace function public.online_players(p_q text default '')
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); q text := btrim(coalesce(p_q, ''));
begin
  if me is null then raise exception 'not_authenticated'; end if;
  q := replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_');
  return query
  select jsonb_build_object(
      'id', p.id, 'name', p.name, 'avatar', p.avatar_path, 'city', p.city,
      'relation', case when f.status = 'accepted' then 'friend'
                       when f.status = 'pending' and f.requester = me then 'outgoing'
                       when f.status = 'pending' then 'incoming' else 'none' end,
      'table', (select jsonb_build_object('id', t.id, 'status', t.status, 'size', t.size, 'mode', t.mode, 'target', t.target,
                                          'stake', t.stake, 'is_demo', t.is_demo,
                                          'seated', (select count(*) from public.table_seats x where x.table_id = t.id))
                from public.table_seats s join public.game_tables t on t.id = s.table_id
                where s.user_id = p.id and s.status = 'held' and t.status in ('waiting','playing') limit 1))
  from public.presence pr
  join public.profiles p on p.id = pr.user_id
  left join public.friendships f on f.user_a = least(me, p.id) and f.user_b = greatest(me, p.id)
  where pr.last_seen > now() - interval '90 seconds' and p.id <> me and p.show_online and not p.suspended
    and (q = '' or p.name::text ilike q || '%')
  order by (f.status = 'accepted') desc nulls last, p.name
  limit 100;
end $$;

create or replace function public.profile_set_show_online(p_show boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  update public.profiles set show_online = coalesce(p_show, true) where id = auth.uid();
end $$;

create or replace function public.table_invite(p_table uuid, p_friend uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t public.game_tables; v_id bigint;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into t from public.game_tables where id = p_table;
  if not found or t.status <> 'waiting' then raise exception 'table_unavailable'; end if;
  if not exists (select 1 from public.table_seats where table_id = p_table and user_id = me and status = 'held') then
    raise exception 'not_seated';
  end if;
  -- Friends: any time. Other players: only while they are online and visible (not hidden, not suspended).
  if not exists (select 1 from public.friendships where user_a = least(me, p_friend) and user_b = greatest(me, p_friend) and status = 'accepted')
     and not exists (select 1 from public.profiles where id = p_friend and show_online and not suspended and public._is_online(id)) then
    raise exception 'player_offline';
  end if;
  if exists (select 1 from public.table_seats where table_id = p_table and user_id = p_friend) then raise exception 'friend_already_at_table'; end if;
  select id into v_id from public.table_invites where table_id = p_table and to_user = p_friend and status = 'pending';
  if v_id is not null then return v_id; end if;
  if (select count(*) from public.table_invites where from_user = me and created_at > now() - interval '10 minutes') >= 20 then
    raise exception 'too_many_invites';
  end if;
  insert into public.table_invites (table_id, from_user, to_user) values (p_table, me, p_friend) returning id into v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------------------
-- Emoji at the table
-- ---------------------------------------------------------------------------
create table if not exists public.table_emotes (
  id         bigint generated always as identity primary key,
  table_id   uuid not null references public.game_tables(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  seat       int not null,
  emoji      text not null,
  created_at timestamptz not null default now()
);
create index if not exists table_emotes_table_idx on public.table_emotes (table_id, created_at desc);
create index if not exists table_emotes_user_idx on public.table_emotes (user_id, created_at desc);
create index if not exists table_emotes_created_idx on public.table_emotes (created_at);
alter table public.table_emotes enable row level security;
-- Only players seated at that table receive its emoji.
drop policy if exists emotes_select_seated on public.table_emotes;
create policy emotes_select_seated on public.table_emotes for select to authenticated
  using (exists (select 1 from public.table_seats s where s.table_id = table_emotes.table_id and s.user_id = auth.uid()));
revoke all on public.table_emotes from anon, authenticated;
grant select on public.table_emotes to authenticated;
do $$ begin
  alter publication supabase_realtime add table public.table_emotes;
exception when duplicate_object then null; when undefined_object then raise notice 'supabase_realtime publication not found';
end $$;

create or replace function public.table_emote(p_table uuid, p_emoji text)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_seat int;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if p_emoji is null or not (p_emoji = any (array['👍','👏','😂','😎','😮','😱','😡','😭','🤔','🙏','💪','🔥','🎉','💯','👋','🤝'])) then
    raise exception 'emoji_invalid';
  end if;
  select s.seat into v_seat from public.table_seats s join public.game_tables t on t.id = s.table_id
    where s.table_id = p_table and s.user_id = me and s.status = 'held' and t.status in ('waiting','playing');
  if v_seat is null then raise exception 'not_seated'; end if;
  if exists (select 1 from public.table_emotes where user_id = me and created_at > now() - interval '1.5 seconds')
     or (select count(*) from public.table_emotes where user_id = me and created_at > now() - interval '1 minute') >= 15 then
    raise exception 'emoji_too_fast';
  end if;
  insert into public.table_emotes (table_id, user_id, seat, emoji) values (p_table, me, v_seat, p_emoji);
  -- Emoji are only for the moment: keep the table small.
  delete from public.table_emotes where id in (select id from public.table_emotes where created_at < now() - interval '1 day' limit 200);
end $$;

revoke execute on function public.online_players(text), public.profile_set_show_online(boolean), public.table_emote(uuid, text),
  public.table_invite(uuid, uuid) from public, anon;
grant execute on function public.online_players(text), public.profile_set_show_online(boolean), public.table_emote(uuid, text),
  public.table_invite(uuid, uuid) to authenticated;

-- ===== patch-12-badge.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-12-badge.sql  (run AFTER patch-11-online-emoji.sql, in the Supabase SQL Editor)
-- "Jwè pwofesyonèl" (Pro) badge, sold for 500 HTG with MonCash through Bazik.
--
-- * payments.item: 'tokens' (as before) or 'badge_pro'. A badge payment carries 0 tokens.
-- * profiles.pro_since: set once, when the badge payment is confirmed (webhook or admin).
--   A badge payment never moves tokens: the ledger is not touched.
-- * Setting badge_pro_price_htg (default 500). 0 = badge not for sale.
-- * payment_create_badge(): used by the bazik-pay Edge Function ({ badge: 'pro' }).
-- * pro_lookup(ids, names): which of these players have the badge (the badge is public).
-- * admin_set_pro(user, on, reason): admin gives or removes the badge by hand (audited).
-- Token purchases, withdrawals and games are unchanged. Safe to run more than once.
-- =============================================================================

alter table public.payments add column if not exists item text not null default 'tokens';
do $$ begin
  alter table public.payments add constraint payments_item_check check (item in ('tokens','badge_pro'));
exception when duplicate_object then null; end $$;
-- Token payments still need tokens > 0; a badge payment has 0 tokens.
alter table public.payments drop constraint if exists payments_tokens_check;
do $$ begin
  alter table public.payments add constraint payments_tokens_item_check
    check ((item = 'tokens' and tokens > 0) or (item <> 'tokens' and tokens = 0));
exception when duplicate_object then null; end $$;

alter table public.profiles add column if not exists pro_since timestamptz;

insert into public.settings(key, value) values ('badge_pro_price_htg', '500'::jsonb) on conflict (key) do nothing;

-- The player asks to buy the Pro badge (MonCash through Bazik only).
create or replace function public.payment_create_badge()
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_price numeric; v_id uuid;
begin
  select * into p from public.profiles where id = auth.uid();
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if p.pro_since is not null then raise exception 'badge_already_owned'; end if;
  if not public.setting_bool('bazik_payments', false) then raise exception 'bazik_off'; end if;
  v_price := round(public.setting_num('badge_pro_price_htg', 0), 2);
  if v_price is null or v_price <= 0 then raise exception 'badge_unavailable'; end if;
  if (select count(*) from public.payments where user_id = p.id and status = 'pending' and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'too_many_payments';
  end if;
  insert into public.payments(user_id, pack_id, item, tokens, price_htg, provider, payer_phone)
    values (p.id, null, 'badge_pro', 0, v_price, 'moncash', '') returning id into v_id;
  insert into public.payment_events(payment_id, kind, data) values (v_id, 'created', jsonb_build_object('item', 'badge_pro'));
  return jsonb_build_object('id', v_id, 'price_htg', v_price, 'tokens', 0, 'item', 'badge_pro', 'provider', 'moncash', 'phone', '');
end $$;

-- Gives what was paid for: tokens (ledger, once per payment) or the badge (once per player).
create or replace function public._payment_deliver(pay public.payments, p_ref text, p_note text, p_actor uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if pay.item = 'badge_pro' then
    update public.profiles set pro_since = coalesce(pro_since, now()) where id = pay.user_id;
  else
    perform public._ledger_move(pay.user_id, pay.tokens, 'purchase', p_ref, null, pay.id, p_note, p_actor);
  end if;
end $$;

create or replace function public.bz_payment_settle(p_payment uuid, p_order text, p_txn text, p_amount numeric, p_success boolean, p_raw jsonb)
returns text language plpgsql security definer set search_path = public as $$
declare pay public.payments;
begin
  select * into pay from public.payments where id = p_payment for update;
  if not found then return 'unknown_payment'; end if;
  if pay.gateway <> 'bazik' then return 'not_bazik'; end if;
  if pay.status = 'confirmed' then return 'already_confirmed'; end if;
  if pay.status not in ('pending','submitted','failed') then return 'closed'; end if;
  if pay.provider_order is not null and p_order is not null and pay.provider_order <> p_order then
    insert into public.payment_events(payment_id, kind, data) values (p_payment, 'order_mismatch', p_raw);
    return 'order_mismatch';
  end if;
  if not p_success then
    update public.payments set status = 'failed', raw = p_raw where id = p_payment;
    insert into public.payment_events(payment_id, kind, data) values (p_payment, 'bazik_failed', p_raw);
    return 'failed';
  end if;
  if p_amount is null or p_amount < pay.price_htg then
    insert into public.payment_events(payment_id, kind, data) values (p_payment, 'amount_mismatch', p_raw);
    return 'amount_mismatch';
  end if;
  update public.payments set status = 'confirmed', provider_ref = coalesce(p_txn, p_order), decided_at = now(), raw = p_raw
    where id = p_payment;
  perform public._payment_deliver(pay, coalesce(p_txn, p_order), 'moncash', null);
  insert into public.payment_events(payment_id, kind, data) values (p_payment, 'bazik_confirmed', p_raw);
  return 'confirmed';
end $$;

create or replace function public.admin_payment_confirm(p_payment uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare pay public.payments; v_admin uuid := public._require_admin();
begin
  select * into pay from public.payments where id = p_payment for update;
  if not found then raise exception 'payment_not_found'; end if;
  if pay.status = 'confirmed' then return false; end if;           -- exactly once
  if pay.status not in ('pending','submitted') then raise exception 'payment_closed'; end if;
  if pay.provider_ref is null then raise exception 'ref_required'; end if;
  update public.payments set status = 'confirmed', decided_by = v_admin, decided_at = now() where id = p_payment;
  perform public._payment_deliver(pay, pay.provider_ref, pay.provider::text, v_admin);
  insert into public.payment_events(payment_id, kind, data) values (p_payment, 'confirmed', jsonb_build_object('by', v_admin));
  perform public._audit('payment_confirm', p_payment::text, jsonb_build_object('tokens', pay.tokens, 'item', pay.item, 'user', pay.user_id));
  return true;
end $$;

-- Which of these players have the Pro badge. Read-only; the badge is meant to be seen by everyone.
create or replace function public.pro_lookup(p_ids uuid[] default '{}', p_names text[] default '{}')
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if coalesce(array_length(p_ids, 1), 0) + coalesce(array_length(p_names, 1), 0) > 300 then raise exception 'too_many'; end if;
  return jsonb_build_object(
    'ids', coalesce((select jsonb_agg(p.id) from public.profiles p
                     where p.pro_since is not null and not p.suspended and p.id = any(coalesce(p_ids, '{}'))), '[]'::jsonb),
    'names', coalesce((select jsonb_agg(p.name::text) from public.profiles p
                       where p.pro_since is not null and not p.suspended and p.name = any(coalesce(p_names, '{}')::citext[])), '[]'::jsonb));
end $$;

create or replace function public.admin_set_pro(p_user uuid, p_on boolean, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  if char_length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'reason_required'; end if;
  update public.profiles set pro_since = case when p_on then coalesce(pro_since, now()) end where id = p_user;
  if not found then raise exception 'player_not_found'; end if;
  perform public._audit(case when p_on then 'badge_give' else 'badge_remove' end, p_user::text,
    jsonb_build_object('reason', trim(p_reason)));
end $$;

create or replace function public.shop_info()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'sales_open', public.setting_bool('sales_open', false),
    'bazik_payments', public.setting_bool('bazik_payments', false),
    'buy_htg_per_token', public.setting_num('buy_htg_per_token', 0),
    'buy_min_tokens', public.setting_int('buy_min_tokens', 10),
    'buy_max_tokens', public.setting_int('buy_max_tokens', 30000),
    'withdrawals_open', public.setting_bool('withdrawals_open', false) and public.setting_num('token_htg_rate', 0) > 0,
    'token_htg_rate', public.setting_num('token_htg_rate', 0),
    'withdraw_min_tokens', public.setting_int('withdraw_min_tokens', 100),
    'withdraw_max_tokens', public.setting_int('withdraw_max_tokens', 20000),
    'withdraw_fee_percent', public.setting_num('withdraw_fee_percent', 0),
    'badge_pro_price_htg', public.setting_num('badge_pro_price_htg', 0));
$$;

create or replace function public.admin_set_setting(p_key text, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  raw text := p_value #>> '{}';
  n numeric; b boolean; v jsonb;
  bools text[] := array['sales_open','demo_mode','two_player_draw','kabes_same_ends','admin_require_mfa','bazik_payments','withdrawals_open'];
  -- key -> [min, max, whole number?]
  lim jsonb := '{
    "rake_percent": [0, 50, true], "demo_bonus": [0, 1000000, true], "min_stake": [1, 10000000, true], "max_stake": [1, 1000000000, true],
    "turn_seconds": [15, 120, true], "reveal_seconds": [2, 30, true], "token_htg_rate": [0, 1000, false],
    "withdraw_min_tokens": [1, 10000000, true], "withdraw_max_tokens": [1, 10000000, true], "withdraw_fee_percent": [0, 50, false],
    "withdraw_auto_daily_htg": [0, 1000000, true], "buy_htg_per_token": [0, 1000, false],
    "buy_min_tokens": [1, 10000000, true], "buy_max_tokens": [1, 10000000, true], "badge_pro_price_htg": [0, 75000, true]}';
begin
  perform public._require_admin();
  if p_key = any(bools) then
    b := public._to_bool(raw);
    if b is null then raise exception 'setting_bool_expected'; end if;
    v := to_jsonb(b);
  elsif lim ? p_key then
    n := public._to_num(raw);
    if n is null then raise exception 'setting_number_expected'; end if;
    if (lim -> p_key ->> 2)::boolean and n <> trunc(n) then raise exception 'setting_whole_number'; end if;
    if n < (lim -> p_key ->> 0)::numeric or n > (lim -> p_key ->> 1)::numeric then raise exception 'setting_out_of_range'; end if;
    if p_key = 'max_stake' and n < public.setting_int('min_stake', 1) then raise exception 'setting_min_max'; end if;
    if p_key = 'min_stake' and n > public.setting_int('max_stake', 1000000) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_max_tokens' and n < public.setting_int('withdraw_min_tokens', 100) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_min_tokens' and n > public.setting_int('withdraw_max_tokens', 20000) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_max_tokens' and n < public.setting_int('buy_min_tokens', 10) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_min_tokens' and n > public.setting_int('buy_max_tokens', 30000) then raise exception 'setting_min_max'; end if;
    v := to_jsonb(n);
  elsif p_key in ('moncash_number','natcash_number') then
    if char_length(trim(coalesce(raw, ''))) > 40 then raise exception 'setting_out_of_range'; end if;
    v := to_jsonb(trim(coalesce(raw, '')));
  else
    raise exception 'invalid_setting';
  end if;
  insert into public.settings(key, value, updated_at) values (p_key, v, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  perform public._audit('setting', p_key, jsonb_build_object('value', v));
end $$;

revoke execute on function public._payment_deliver(public.payments, text, text, uuid) from public, anon, authenticated;
revoke execute on function public.payment_create_badge(), public.pro_lookup(uuid[], text[]),
  public.admin_set_pro(uuid, boolean, text) from public, anon;
grant execute on function public.payment_create_badge(), public.pro_lookup(uuid[], text[]),
  public.admin_set_pro(uuid, boolean, text), public.shop_info(), public.admin_set_setting(text, jsonb) to authenticated;
revoke execute on function public.bz_payment_settle(uuid, text, text, numeric, boolean, jsonb) from public, anon, authenticated;

-- ===== patch-13-delete-user.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-13-delete-user.sql  (run once in Supabase SQL Editor, after patch-12)
--
-- Why "Delete user" fails in the Supabase dashboard:
--   every account has token history in public.ledger (at least the demo signup
--   tokens), and the ledger is append-only on purpose, so money history can
--   never disappear. Postgres therefore refuses to delete the profile.
--
-- This patch adds delete_test_user(email) for the SQL Editor ONLY
-- (no player and no admin page can call it):
--     select public.delete_test_user('non@egzanp.com');
--
-- Safety rules:
--   * refuses admins;
--   * refuses any account with REAL money history (real ledger rows,
--     any payment, any withdrawal): those accounts must stay; suspend them;
--   * refuses an account sitting at a table or owning a table still open;
--   * removes only the account's demo history, demo tables it created
--     (finished/cancelled) and its personal rows, then the auth user.
-- Everything runs in one transaction: if any step fails, nothing is deleted.
-- =============================================================================

create or replace function public.delete_test_user(p_email text)
returns text language plpgsql security definer set search_path = public, auth as $$
declare
  v_id   uuid;
  v_name text;
  v_tbl  uuid[];
begin
  select u.id into v_id from auth.users u where lower(u.email) = lower(trim(p_email));
  if v_id is null then raise exception 'user_not_found: %', p_email; end if;
  select name into v_name from public.profiles where id = v_id;

  if exists (select 1 from public.profiles where id = v_id and role = 'admin') then
    raise exception 'cannot_delete_admin: remove the admin role first';
  end if;
  if exists (select 1 from public.ledger where user_id = v_id and wallet = 'real')
     or exists (select 1 from public.payments where user_id = v_id)
     or exists (select 1 from public.withdrawals where user_id = v_id) then
    raise exception 'has_real_money_history: this account must stay. Suspend it instead (Admin > Jwè).';
  end if;
  if exists (select 1 from public.table_seats where user_id = v_id and status = 'held') then
    raise exception 'user_at_table: wait until the match ends';
  end if;
  if exists (select 1 from public.game_tables where created_by = v_id and status in ('waiting','playing')) then
    raise exception 'user_has_open_table: wait until the table ends';
  end if;
  if exists (select 1 from public.game_tables where created_by = v_id and not is_demo) then
    raise exception 'has_real_money_history: this account created a real-money table. Suspend it instead.';
  end if;

  -- demo tables this account created (all finished or cancelled here)
  select coalesce(array_agg(id), '{}') into v_tbl from public.game_tables where created_by = v_id;
  update public.game_tables set rematch_of = null where rematch_of = any(v_tbl);
  delete from public.table_seats where table_id = any(v_tbl);
  delete from public.game_tables where id = any(v_tbl);          -- cascades hands, stock, invites, emotes

  -- its place in other (demo) tables
  delete from public.game_hands  where user_id = v_id;
  delete from public.table_seats where user_id = v_id;
  update public.game_tables set winner_id = null where winner_id = v_id;

  delete from public.login_events where user_id = v_id;

  -- demo-only ledger rows (real rows were refused above)
  alter table public.ledger disable trigger ledger_no_update;
  delete from public.ledger where user_id = v_id and wallet = 'demo';
  alter table public.ledger enable trigger ledger_no_update;

  delete from auth.users where id = v_id;                        -- cascades profile, friends, presence, invites, emotes
  return 'deleted ' || coalesce(v_name, '') || ' <' || p_email || '>';
end $$;

revoke all on function public.delete_test_user(text) from public;
do $$ begin
  execute 'revoke all on function public.delete_test_user(text) from anon, authenticated';
exception when undefined_object then null; end $$;

-- ===== patch-14-limits-bots.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-14-limits-bots.sql  (run AFTER patch-13-delete-user.sql, in the Supabase SQL Editor)
-- Brown's rules (2026-12-18):
--   * A player WITHOUT the Pro badge can play 5 demo matches a day with people,
--     and 5 matches a day against bots. A Pro player plays as many as they want.
--   * The Pro badge is now paid EVERY MONTH: one payment = 30 days. Paying again
--     while it is still active adds 30 days to the end date.
--   * New: play against bots (demo tokens only). The bots play on the server.
--
-- Details
--   * "A day" = calendar day in Haiti (America/Port-au-Prince), resets at midnight.
--   * A match counts when it STARTS. A table you leave before it starts does not count.
--   * Settings (Admin > Paramèt): demo_daily_games (5), bot_daily_games (5),
--     badge_pro_days (30), bot_seconds (1 = how long a bot "thinks"). 0 games = no limit.
--   * profiles.pro_until: end of the Pro month. pro_since stays = first time Pro.
--     Players who already have the badge get 30 days from today.
--   * Bots are 3 accounts (is_bot). They can't log in, are hidden from search,
--     friends, online list and Top 10, and only ever sit at demo bot tables.
--   * Real-money tables, purchases and withdrawals are NOT changed.
-- Safe to run more than once.
-- =============================================================================

-- ---------- columns & settings ----------
alter table public.profiles    add column if not exists pro_until timestamptz;
alter table public.profiles    add column if not exists is_bot boolean not null default false;
alter table public.game_tables add column if not exists has_bots boolean not null default false;
alter table public.table_seats add column if not exists is_bot boolean not null default false;

-- A bot can sit at many tables at once; a person still only at one.
drop index if exists public.one_active_seat;
create unique index if not exists one_active_seat on public.table_seats (user_id) where status = 'held' and not is_bot;

insert into public.settings(key, value) values
  ('demo_daily_games', '5'), ('bot_daily_games', '5'), ('badge_pro_days', '30'), ('bot_seconds', '1')
on conflict (key) do nothing;

-- Players who already have the badge: their first month starts today.
update public.profiles set pro_until = now() + make_interval(days => public.setting_int('badge_pro_days', 30)::int)
  where pro_since is not null and pro_until is null;

-- ---------- Pro (monthly) ----------
create or replace function public._is_pro(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select pro_until > now() from public.profiles where id = p_user), false);
$$;

-- Buy (or renew) the badge. Renewal opens 7 days before the end, so nobody pays twice by mistake.
create or replace function public.payment_create_badge()
returns jsonb language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_price numeric; v_id uuid;
begin
  select * into p from public.profiles where id = auth.uid();
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if p.pro_until is not null and p.pro_until > now() + interval '7 days' then raise exception 'badge_already_owned'; end if;
  if not public.setting_bool('bazik_payments', false) then raise exception 'bazik_off'; end if;
  v_price := round(public.setting_num('badge_pro_price_htg', 0), 2);
  if v_price is null or v_price <= 0 then raise exception 'badge_unavailable'; end if;
  if (select count(*) from public.payments where user_id = p.id and status = 'pending' and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'too_many_payments';
  end if;
  insert into public.payments(user_id, pack_id, item, tokens, price_htg, provider, payer_phone)
    values (p.id, null, 'badge_pro', 0, v_price, 'moncash', '') returning id into v_id;
  insert into public.payment_events(payment_id, kind, data) values (v_id, 'created', jsonb_build_object('item', 'badge_pro'));
  return jsonb_build_object('id', v_id, 'price_htg', v_price, 'tokens', 0, 'item', 'badge_pro', 'provider', 'moncash', 'phone', '');
end $$;

-- One confirmed badge payment = badge_pro_days more days (from today, or from the current end date).
create or replace function public._payment_deliver(pay public.payments, p_ref text, p_note text, p_actor uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if pay.item = 'badge_pro' then
    update public.profiles set pro_since = coalesce(pro_since, now()),
      pro_until = greatest(coalesce(pro_until, now()), now()) + make_interval(days => public.setting_int('badge_pro_days', 30)::int)
      where id = pay.user_id;
  else
    perform public._ledger_move(pay.user_id, pay.tokens, 'purchase', p_ref, null, pay.id, p_note, p_actor);
  end if;
end $$;

create or replace function public.pro_lookup(p_ids uuid[] default '{}', p_names text[] default '{}')
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if coalesce(array_length(p_ids, 1), 0) + coalesce(array_length(p_names, 1), 0) > 300 then raise exception 'too_many'; end if;
  return jsonb_build_object(
    'ids', coalesce((select jsonb_agg(p.id) from public.profiles p
                     where p.pro_until > now() and not p.suspended and p.id = any(coalesce(p_ids, '{}'))), '[]'::jsonb),
    'names', coalesce((select jsonb_agg(p.name::text) from public.profiles p
                       where p.pro_until > now() and not p.suspended and p.name = any(coalesce(p_names, '{}')::citext[])), '[]'::jsonb));
end $$;

-- Admin gives one month (added to the end date) or removes the badge.
create or replace function public.admin_set_pro(p_user uuid, p_on boolean, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  if char_length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'reason_required'; end if;
  if exists (select 1 from public.profiles where id = p_user and is_bot) then raise exception 'player_not_found'; end if;
  update public.profiles set
    pro_since = case when p_on then coalesce(pro_since, now()) else pro_since end,
    pro_until = case when p_on then greatest(coalesce(pro_until, now()), now()) + make_interval(days => public.setting_int('badge_pro_days', 30)::int) end
    where id = p_user;
  if not found then raise exception 'player_not_found'; end if;
  perform public._audit(case when p_on then 'badge_give' else 'badge_remove' end, p_user::text,
    jsonb_build_object('reason', trim(p_reason)));
end $$;

-- ---------- daily limits ----------
create or replace function public._day_start()
returns timestamptz language sql stable as $$
  select date_trunc('day', now() at time zone 'America/Port-au-Prince') at time zone 'America/Port-au-Prince';
$$;

-- Demo matches started today (with people, or against bots).
create or replace function public._games_today(p_user uuid, p_bots boolean)
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from public.table_seats s join public.game_tables t on t.id = s.table_id
  where s.user_id = p_user and t.is_demo and t.has_bots = p_bots
    and t.started_at >= public._day_start() and s.status <> 'refunded';
$$;

create or replace function public._check_daily_games(p_user uuid, p_bots boolean)
returns void language plpgsql stable security definer set search_path = public as $$
declare v_limit bigint := public.setting_int(case when p_bots then 'bot_daily_games' else 'demo_daily_games' end, 5);
begin
  if v_limit <= 0 or public._is_pro(p_user) then return; end if;
  if public._games_today(p_user, p_bots) >= v_limit then
    raise exception '%', case when p_bots then 'bot_daily_limit' else 'demo_daily_limit' end;
  end if;
end $$;

-- What the app shows: "2 / 5 pati demo jodi a", Pro end date.
create or replace function public.play_limits()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); v_pro boolean;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  v_pro := public._is_pro(me);
  return jsonb_build_object(
    'pro', v_pro,
    'pro_until', (select pro_until from public.profiles where id = me),
    'demo_used', public._games_today(me, false),
    'demo_limit', case when v_pro then 0 else greatest(public.setting_int('demo_daily_games', 5), 0) end,
    'bot_used', public._games_today(me, true),
    'bot_limit', case when v_pro then 0 else greatest(public.setting_int('bot_daily_games', 5), 0) end,
    'demo_limit_base', greatest(public.setting_int('demo_daily_games', 5), 0),
    'bot_limit_base', greatest(public.setting_int('bot_daily_games', 5), 0),
    'badge_days', public.setting_int('badge_pro_days', 30));
end $$;

-- Seating a person: same as before + the daily demo limit.
create or replace function public._seat_user(p_table uuid, p_user uuid, p_seat int)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_name text;
begin
  select * into t from public.game_tables where id = p_table for update;
  perform public._check_can_stake(p_user, t.stake, t.is_demo);
  if t.is_demo then perform public._check_daily_games(p_user, t.has_bots); end if;
  select name into v_name from public.profiles where id = p_user;
  perform public._ledger_move(p_user, -t.stake, 'stake', 'tab', p_table, null, null, null);
  insert into public.table_seats(table_id, user_id, seat, escrow) values (p_table, p_user, p_seat, t.stake);
  insert into public.game_hands(table_id, seat, user_id) values (p_table, p_seat, p_user)
    on conflict (table_id, seat) do update set user_id = excluded.user_id, tiles = '[]';
  t.names[p_seat + 1] := v_name;
  update public.game_tables set pot = pot + t.stake, names = t.names, version = version + 1 where id = p_table;
end $$;

-- ---------- bots ----------
-- 3 bot accounts. They have no password anyone knows and are marked suspended so they never
-- show up in search, friends, online players or Top 10 (only bot tables seat them).
do $$
declare names text[] := array['Bot Jak', 'Bot Mari', 'Bot Tidjo']; n text; v_id uuid; v_name text; i int; c text;
begin
  foreach n in array names loop
    if exists (select 1 from public.profiles where is_bot and name like n || '%') then continue; end if;
    v_name := n; i := 1;
    while exists (select 1 from public.profiles where name = v_name::citext) loop i := i + 1; v_name := n || i; end loop;
    v_id := gen_random_uuid();
    insert into auth.users(id, email, raw_user_meta_data)
      values (v_id, 'bot-' || replace(lower(v_name), ' ', '-') || '-' || left(v_id::text, 8) || '@bots.tize.invalid',
              jsonb_build_object('name', v_name, 'adult', true));
    -- Real Supabase: fill the auth columns the dashboard expects (skipped on test databases).
    for c in select column_name from information_schema.columns where table_schema = 'auth' and table_name = 'users'
               and column_name in ('confirmation_token','recovery_token','email_change_token_new','email_change',
                                   'email_change_token_current','phone_change','phone_change_token','reauthentication_token') loop
      execute format('update auth.users set %I = '''' where id = $1 and %I is null', c, c) using v_id;
    end loop;
    if exists (select 1 from information_schema.columns where table_schema = 'auth' and table_name = 'users' and column_name = 'aud') then
      execute 'update auth.users set aud = ''authenticated'', role = ''authenticated'',
                 instance_id = ''00000000-0000-0000-0000-000000000000'', email_confirmed_at = now(),
                 encrypted_password = md5(random()::text), created_at = now(), updated_at = now(),
                 raw_app_meta_data = ''{"provider":"bot","providers":["bot"]}''::jsonb where id = $1' using v_id;
    end if;
    update public.profiles set is_bot = true, suspended = true where id = v_id;
  end loop;
end $$;

-- A bot takes a seat (no limit, no suspended check). Its demo wallet is topped up first.
create or replace function public._seat_bot(p_table uuid, p_bot uuid, p_seat int)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; b public.profiles;
begin
  select * into t from public.game_tables where id = p_table for update;
  if not t.is_demo or not t.has_bots then raise exception 'bots_demo_only'; end if;
  select * into b from public.profiles where id = p_bot and is_bot;
  if not found then raise exception 'bot_not_found'; end if;
  if b.demo_balance < t.stake then
    perform public._ledger_move(p_bot, t.stake - b.demo_balance, 'demo', 'bot', null, null, 'Bot', null);
  end if;
  perform public._ledger_move(p_bot, -t.stake, 'stake', 'tab', p_table, null, null, null);
  insert into public.table_seats(table_id, user_id, seat, escrow, is_bot) values (p_table, p_bot, p_seat, t.stake, true);
  insert into public.game_hands(table_id, seat, user_id) values (p_table, p_seat, p_bot)
    on conflict (table_id, seat) do update set user_id = excluded.user_id, tiles = '[]';
  t.names[p_seat + 1] := b.name::text;
  update public.game_tables set pot = pot + t.stake, names = t.names, version = version + 1 where id = p_table;
end $$;

-- New bot match: you in seat 0, bots in the other seats, starts at once.
create or replace function public._create_bot_table(p_user uuid, p_size int, p_mode public.match_mode, p_target int, p_stake bigint, p_rematch_of uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_bots uuid[]; s int;
begin
  if p_size not in (2, 4) then raise exception 'invalid_size'; end if;
  if p_target is null or not ((p_mode = 'pati' and p_target between 1 and 15) or (p_mode = 'pwen' and p_target between 5 and 200)) then
    raise exception 'invalid_target';
  end if;
  select array_agg(id order by random()) into v_bots from public.profiles where is_bot;
  if coalesce(array_length(v_bots, 1), 0) < p_size - 1 then raise exception 'bots_unavailable'; end if;
  insert into public.game_tables(created_by, size, mode, target, stake, rematch_of, names,
      two_player_draw, kabes_same_ends, turn_seconds, reveal_seconds, is_demo, has_bots)
    values (p_user, p_size, p_mode, p_target, p_stake, p_rematch_of, array_fill(null::text, array[p_size]),
      public.setting_bool('two_player_draw', true), public.setting_bool('kabes_same_ends', true),
      public.setting_int('turn_seconds', 45), public.setting_int('reveal_seconds', 8), true, true)
    returning id into v_id;
  perform public._seat_user(v_id, p_user, 0);            -- checks tokens + the daily bot limit
  for s in 1 .. p_size - 1 loop perform public._seat_bot(v_id, v_bots[s], s); end loop;
  perform public._start(v_id);
  return v_id;
end $$;

create or replace function public.table_create_bot(p_size int, p_mode public.match_mode, p_target int, p_stake bigint)
returns uuid language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return public._create_bot_table(auth.uid(), p_size, p_mode, p_target, p_stake, null);
exception when unique_violation then raise exception 'one_active_seat';
end $$;

-- Nobody can join a bot table from the lobby.
create or replace function public._join(p_table uuid, p_user uuid)
returns int language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_seat int; v_taken int;
begin
  select * into t from public.game_tables where id = p_table for update;
  if not found or t.status <> 'waiting' or t.has_bots then raise exception 'table_unavailable'; end if;
  if exists (select 1 from public.table_seats where table_id = p_table and user_id = p_user) then raise exception 'already_seated'; end if;
  select min(s) into v_seat from generate_series(0, t.size - 1) s
    where s not in (select seat from public.table_seats where table_id = p_table);
  if v_seat is null then raise exception 'table_full'; end if;
  perform public._seat_user(p_table, p_user, v_seat);
  select count(*) into v_taken from public.table_seats where table_id = p_table and status = 'held';
  if v_taken = t.size then perform public._start(p_table); end if;
  return v_seat;
end $$;

-- Bot turn: short "thinking" time instead of the full turn timer.
create or replace function public._bot_deadline()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.has_bots and new.status = 'playing' and new.result is null and new.deadline is not null and new.turn is not null
     and (new.deadline is distinct from old.deadline or new.turn is distinct from old.turn)
     and new.deadline > now() + make_interval(secs => greatest(public.setting_int('bot_seconds', 1), 0) + 1)  -- only shortens a full turn timer
     and exists (select 1 from public.table_seats where table_id = new.id and seat = new.turn and is_bot) then
    new.deadline := now() + make_interval(secs => greatest(public.setting_int('bot_seconds', 1), 0) + random() * 0.8);
  end if;
  return new;
end $$;
drop trigger if exists game_tables_bot_deadline on public.game_tables;
create trigger game_tables_bot_deadline before update on public.game_tables
  for each row when (new.has_bots) execute function public._bot_deadline();

-- The bot's choice: a double first, then the heaviest tile (gets rid of points).
create or replace function public._bot_move(p_table uuid, p_seat int)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t public.game_tables; h jsonb;
begin
  select * into t from public.game_tables where id = p_table;
  h := public._hand(p_table, p_seat);
  return (select m from jsonb_array_elements(public._legal(h, t.chain, t.opening)) m
          order by ((h->((m->>'i')::int)->>0) = (h->((m->>'i')::int)->>1)) desc,
                   (h->((m->>'i')::int)->>0)::int + (h->((m->>'i')::int)->>1)::int desc, random()
          limit 1);
end $$;

-- Timer: same as before (a person who runs out of time plays the first tile that fits);
-- a bot plays its own choice when its short timer ends.
create or replace function public._tick(p_table uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare t public.game_tables; m jsonb; v_seat int; v_bot boolean;
begin
  select * into t from public.game_tables where id = p_table for update skip locked;
  if not found or t.status <> 'playing' then return false; end if;
  if t.result is not null then
    if t.reveal_until <= now() then perform public._deal(p_table); return true; end if;
    return false;
  end if;
  if t.deadline is null or t.deadline > now() then return false; end if;
  v_seat := t.turn;
  v_bot := t.has_bots and exists (select 1 from public.table_seats where table_id = p_table and seat = v_seat and is_bot);
  loop  -- draw until a tile fits or the stock is empty
    select * into t from public.game_tables where id = p_table;
    exit when t.result is not null or t.turn <> v_seat or t.stock_count = 0
      or jsonb_array_length(public._legal(public._hand(p_table, v_seat), t.chain, t.opening)) > 0;
    perform public._draw(p_table, v_seat);
  end loop;
  select * into t from public.game_tables where id = p_table;
  if t.result is null and t.turn = v_seat then
    m := case when v_bot then public._bot_move(p_table, v_seat)
              else public._legal(public._hand(p_table, v_seat), t.chain, t.opening)->0 end;
    if m is not null then perform public._play(p_table, v_seat, (m->>'i')::int, m->>'side'); end if;
  end if;
  return true;
end $$;

-- "Revanj" against bots: no vote needed, a new bot match starts (it counts for the day).
create or replace function public.game_rematch(p_table uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_seat int; v_new uuid; s record;
begin
  v_seat := public._seat_of(p_table);
  select * into t from public.game_tables where id = p_table for update;
  if t.status <> 'finished' then raise exception 'table_unavailable'; end if;
  if t.rematch_id is not null then return t.rematch_id; end if;
  if t.has_bots then
    v_new := public._create_bot_table(auth.uid(), t.size, t.mode, t.target, t.stake, p_table);
    update public.game_tables set rematch_votes = array[v_seat], rematch_id = v_new, version = version + 1 where id = p_table;
    return v_new;
  end if;
  if not (v_seat = any(t.rematch_votes)) then t.rematch_votes := t.rematch_votes || v_seat; end if;
  update public.game_tables set rematch_votes = t.rematch_votes, version = version + 1 where id = p_table;
  if cardinality(t.rematch_votes) < t.size then return null; end if;
  for s in select user_id, seat from public.table_seats where table_id = p_table order by seat loop
    if v_new is null then
      v_new := public._create_table(s.user_id, t.size, t.mode, t.target, t.stake, p_table);
    else
      perform public._join(v_new, s.user_id);
    end if;
  end loop;
  update public.game_tables set rematch_id = v_new, version = version + 1 where id = p_table;
  return v_new;
exception when unique_violation then raise exception 'one_active_seat';
end $$;

-- Admin can't unsuspend a bot (that would show it in search and Top 10).
create or replace function public.admin_set_suspended(p_user uuid, p_suspended boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  if exists (select 1 from public.profiles where id = p_user and is_bot) then raise exception 'player_not_found'; end if;
  update public.profiles set suspended = p_suspended where id = p_user;
  perform public._audit(case when p_suspended then 'suspend' else 'unsuspend' end, p_user::text, '{}');
end $$;

-- ---------- settings (admin) ----------
create or replace function public.admin_set_setting(p_key text, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  raw text := p_value #>> '{}';
  n numeric; b boolean; v jsonb;
  bools text[] := array['sales_open','demo_mode','two_player_draw','kabes_same_ends','admin_require_mfa','bazik_payments','withdrawals_open'];
  -- key -> [min, max, whole number?]
  lim jsonb := '{
    "rake_percent": [0, 50, true], "demo_bonus": [0, 1000000, true], "min_stake": [1, 10000000, true], "max_stake": [1, 1000000000, true],
    "turn_seconds": [15, 120, true], "reveal_seconds": [2, 30, true], "token_htg_rate": [0, 1000, false],
    "withdraw_min_tokens": [1, 10000000, true], "withdraw_max_tokens": [1, 10000000, true], "withdraw_fee_percent": [0, 50, false],
    "withdraw_auto_daily_htg": [0, 1000000, true], "buy_htg_per_token": [0, 1000, false],
    "buy_min_tokens": [1, 10000000, true], "buy_max_tokens": [1, 10000000, true], "badge_pro_price_htg": [0, 75000, true],
    "demo_daily_games": [0, 1000, true], "bot_daily_games": [0, 1000, true], "badge_pro_days": [1, 366, true], "bot_seconds": [0, 10, true]}';
begin
  perform public._require_admin();
  if p_key = any(bools) then
    b := public._to_bool(raw);
    if b is null then raise exception 'setting_bool_expected'; end if;
    v := to_jsonb(b);
  elsif lim ? p_key then
    n := public._to_num(raw);
    if n is null then raise exception 'setting_number_expected'; end if;
    if (lim -> p_key ->> 2)::boolean and n <> trunc(n) then raise exception 'setting_whole_number'; end if;
    if n < (lim -> p_key ->> 0)::numeric or n > (lim -> p_key ->> 1)::numeric then raise exception 'setting_out_of_range'; end if;
    if p_key = 'max_stake' and n < public.setting_int('min_stake', 1) then raise exception 'setting_min_max'; end if;
    if p_key = 'min_stake' and n > public.setting_int('max_stake', 1000000) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_max_tokens' and n < public.setting_int('withdraw_min_tokens', 100) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_min_tokens' and n > public.setting_int('withdraw_max_tokens', 20000) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_max_tokens' and n < public.setting_int('buy_min_tokens', 10) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_min_tokens' and n > public.setting_int('buy_max_tokens', 30000) then raise exception 'setting_min_max'; end if;
    v := to_jsonb(n);
  elsif p_key in ('moncash_number','natcash_number') then
    if char_length(trim(coalesce(raw, ''))) > 40 then raise exception 'setting_out_of_range'; end if;
    v := to_jsonb(trim(coalesce(raw, '')));
  else
    raise exception 'invalid_setting';
  end if;
  insert into public.settings(key, value, updated_at) values (p_key, v, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  perform public._audit('setting', p_key, jsonb_build_object('value', v));
end $$;

-- ---------- permissions ----------
revoke execute on function public._is_pro(uuid), public._games_today(uuid, boolean), public._check_daily_games(uuid, boolean),
  public._seat_bot(uuid, uuid, int), public._create_bot_table(uuid, int, public.match_mode, int, bigint, uuid),
  public._bot_move(uuid, int), public._bot_deadline(), public._seat_user(uuid, uuid, int), public._join(uuid, uuid),
  public._tick(uuid), public._payment_deliver(public.payments, text, text, uuid)
  from public, anon, authenticated;
revoke execute on function public.play_limits(), public.table_create_bot(int, public.match_mode, int, bigint) from public, anon;
grant execute on function public.play_limits(), public.table_create_bot(int, public.match_mode, int, bigint),
  public.payment_create_badge(), public.pro_lookup(uuid[], text[]), public.game_rematch(uuid) to authenticated;

-- ===== patch-15-signup-webhook.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-15-signup-webhook.sql  (run AFTER patch-14-limits-bots.sql, in the Supabase SQL Editor)
-- Brown (2026-12-18): when someone creates an account, send their information,
-- above all their phone number, to his webhook (oto.quest flow).
--
-- * Sign-up now asks for a phone number (+509 and 8 digits). It is saved in profiles.phone.
--   phone_available(phone) lets the sign-up form check it first (format + not on another account).
-- * Right after the account is created, the database POSTs JSON to the URL in the setting
--   signup_webhook_url (Admin > Paramèt; empty = off), with pg_net (async: sign-up never waits
--   for the webhook and never fails because of it).
--   Body: { event, id, name, email, phone, phone_local, created_at, email_confirmed, source }
--   The password is never sent (the database does not even have it in clear).
-- * Bots (patch-14) are never sent.
-- Safe to run more than once.
-- =============================================================================

-- pg_net: HTTP calls from the database (Supabase: Database > Extensions > pg_net).
do $$ begin
  create extension if not exists pg_net;
exception when others then raise notice 'pg_net not available here: webhook calls will be skipped (%).', sqlerrm;
end $$;

insert into public.settings(key, value)
  values ('signup_webhook_url', to_jsonb('https://oto.quest/api/public/flows/eacbf47e46ebf238d605bf49150ed9c18843'::text))
on conflict (key) do nothing;

-- "3712 3456", "509 3712 3456", "+509-3712-3456" -> "+50937123456". Empty -> null. (Same rule as the profile page.)
create or replace function public._normalize_phone(p text)
returns text language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(p, ''), '[^0-9+]', '', 'g');
begin
  if d = '' then return null; end if;
  if d ~ '^[0-9]{8}$' then d := '+509' || d;
  elsif d ~ '^509[0-9]{8}$' then d := '+' || d;
  end if;
  if d !~ '^\+509[0-9]{8}$' then raise exception 'invalid_phone'; end if;
  return d;
end $$;

-- Sign-up form check: 'ok', 'invalid_phone' or 'phone_taken'.
create or replace function public.phone_available(p_phone text)
returns text language plpgsql stable security definer set search_path = public as $$
declare v text;
begin
  begin v := public._normalize_phone(p_phone); exception when others then return 'invalid_phone'; end;
  if v is null then return 'invalid_phone'; end if;
  if exists (select 1 from public.profiles where phone = v) then return 'phone_taken'; end if;
  return 'ok';
end $$;

-- Sends the new account to the webhook. Never raises: a webhook problem must not block a sign-up.
create or replace function public._signup_webhook(p_user uuid, p_email text)
returns void language plpgsql security definer set search_path = public as $$
declare v_url text := trim(coalesce(public.setting_text('signup_webhook_url', ''), '')); p public.profiles; v_body jsonb;
begin
  if v_url = '' or coalesce(p_email, '') like '%@bots.tize.invalid' then return; end if;
  select * into p from public.profiles where id = p_user;
  if not found or p.is_bot then return; end if;
  v_body := jsonb_build_object(
    'event', 'signup',
    'id', p.id,
    'name', p.name::text,
    'email', p_email,
    'phone', p.phone,
    'phone_local', case when p.phone is not null then substr(p.phone, 5) end,
    'created_at', p.created_at,
    'email_confirmed', false,
    'source', 'Tize Domino');
  begin
    perform net.http_post(url := v_url, body := v_body, headers := '{"Content-Type": "application/json"}'::jsonb);
  exception when others then
    raise warning 'signup webhook skipped: %', sqlerrm;
  end;
exception when others then
  raise warning 'signup webhook error: %', sqlerrm;
end $$;

-- New account: name + 18+ as before, phone from the sign-up form, demo tokens, then the webhook.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_name  text := trim(coalesce(new.raw_user_meta_data->>'name', ''));
  v_adult boolean := coalesce((new.raw_user_meta_data->>'adult')::boolean, false);
  v_phone text := public._normalize_phone(new.raw_user_meta_data->>'phone');   -- invalid_phone if badly written
begin
  if not v_adult then raise exception 'adult_required'; end if;
  if v_name !~ '^[[:alnum:]_ ]{3,16}$' then raise exception 'invalid_name'; end if;
  if exists (select 1 from public.profiles where name = v_name::citext) then raise exception 'name_taken'; end if;
  if v_phone is not null and exists (select 1 from public.profiles where phone = v_phone) then raise exception 'phone_taken'; end if;
  insert into public.profiles(id, name, is_adult, phone) values (new.id, v_name, true, v_phone);
  -- Every new player gets demo tokens (demo wallet only: they can never be withdrawn or mixed with real tokens).
  if public.setting_int('demo_bonus', 0) > 0 then
    perform public._ledger_move(new.id, public.setting_int('demo_bonus', 0), 'demo', 'enskripsyon', null, null, 'Demo tokens', null);
  end if;
  perform public._signup_webhook(new.id, new.email);
  return new;
end $$;

create or replace function public.admin_set_setting(p_key text, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  raw text := p_value #>> '{}';
  n numeric; b boolean; v jsonb;
  bools text[] := array['sales_open','demo_mode','two_player_draw','kabes_same_ends','admin_require_mfa','bazik_payments','withdrawals_open'];
  -- key -> [min, max, whole number?]
  lim jsonb := '{
    "rake_percent": [0, 50, true], "demo_bonus": [0, 1000000, true], "min_stake": [1, 10000000, true], "max_stake": [1, 1000000000, true],
    "turn_seconds": [15, 120, true], "reveal_seconds": [2, 30, true], "token_htg_rate": [0, 1000, false],
    "withdraw_min_tokens": [1, 10000000, true], "withdraw_max_tokens": [1, 10000000, true], "withdraw_fee_percent": [0, 50, false],
    "withdraw_auto_daily_htg": [0, 1000000, true], "buy_htg_per_token": [0, 1000, false],
    "buy_min_tokens": [1, 10000000, true], "buy_max_tokens": [1, 10000000, true], "badge_pro_price_htg": [0, 75000, true],
    "demo_daily_games": [0, 1000, true], "bot_daily_games": [0, 1000, true], "badge_pro_days": [1, 366, true], "bot_seconds": [0, 10, true]}';
begin
  perform public._require_admin();
  if p_key = any(bools) then
    b := public._to_bool(raw);
    if b is null then raise exception 'setting_bool_expected'; end if;
    v := to_jsonb(b);
  elsif lim ? p_key then
    n := public._to_num(raw);
    if n is null then raise exception 'setting_number_expected'; end if;
    if (lim -> p_key ->> 2)::boolean and n <> trunc(n) then raise exception 'setting_whole_number'; end if;
    if n < (lim -> p_key ->> 0)::numeric or n > (lim -> p_key ->> 1)::numeric then raise exception 'setting_out_of_range'; end if;
    if p_key = 'max_stake' and n < public.setting_int('min_stake', 1) then raise exception 'setting_min_max'; end if;
    if p_key = 'min_stake' and n > public.setting_int('max_stake', 1000000) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_max_tokens' and n < public.setting_int('withdraw_min_tokens', 100) then raise exception 'setting_min_max'; end if;
    if p_key = 'withdraw_min_tokens' and n > public.setting_int('withdraw_max_tokens', 20000) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_max_tokens' and n < public.setting_int('buy_min_tokens', 10) then raise exception 'setting_min_max'; end if;
    if p_key = 'buy_min_tokens' and n > public.setting_int('buy_max_tokens', 30000) then raise exception 'setting_min_max'; end if;
    v := to_jsonb(n);
  elsif p_key = 'signup_webhook_url' then   -- empty = no webhook
    if coalesce(trim(raw), '') <> '' and (trim(raw) !~ '^https://[^\s]+$' or char_length(trim(raw)) > 500) then raise exception 'setting_out_of_range'; end if;
    v := to_jsonb(coalesce(trim(raw), ''));
  elsif p_key in ('moncash_number','natcash_number') then
    if char_length(trim(coalesce(raw, ''))) > 40 then raise exception 'setting_out_of_range'; end if;
    v := to_jsonb(trim(coalesce(raw, '')));
  else
    raise exception 'invalid_setting';
  end if;
  insert into public.settings(key, value, updated_at) values (p_key, v, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  perform public._audit('setting', p_key, jsonb_build_object('value', v));
end $$;


revoke execute on function public._signup_webhook(uuid, text), public._normalize_phone(text) from public, anon, authenticated;
revoke execute on function public.phone_available(text) from public;
grant execute on function public.phone_available(text) to anon, authenticated;
grant execute on function public.admin_set_setting(text, jsonb) to authenticated;

-- ===== patch-16-demo-refill-month.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-16-demo-refill-month.sql  (run AFTER patch-15-signup-webhook.sql, in the Supabase SQL Editor)
-- Brown (2026-12-18): a player can top up the demo wallet only ONCE A MONTH (was once an hour).
--
-- * Month = calendar month in Haiti (America/Port-au-Prince): used in December -> again from 1 January.
-- * Only "Rechaje token demo" counts. The sign-up demo tokens and tokens an admin sends do not.
-- * If the wallet is already full (>= demo_bonus), nothing happens and the monthly refill is not used.
-- * play_limits() now also says refill_used and refill_next (for the button).
-- Real tokens are not touched. Safe to run more than once.
-- =============================================================================

create or replace function public._month_start()
returns timestamptz language sql stable as $$
  select date_trunc('month', now() at time zone 'America/Port-au-Prince') at time zone 'America/Port-au-Prince';
$$;

create or replace function public._demo_refilled_this_month(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.ledger where user_id = p_user and kind = 'demo' and ref = 'rechaj'
                 and created_at >= public._month_start());
$$;

-- Tops the player's demo wallet back up to demo_bonus, at most once a calendar month.
create or replace function public.demo_refill()
returns bigint language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_bonus bigint := public.setting_int('demo_bonus', 0);
begin
  select * into p from public.profiles where id = auth.uid() for update;
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if v_bonus <= 0 then raise exception 'demo_off'; end if;
  if p.demo_balance >= v_bonus then return p.demo_balance; end if;
  if public._demo_refilled_this_month(p.id) then raise exception 'demo_refill_wait'; end if;
  return public._ledger_move(p.id, v_bonus - p.demo_balance, 'demo', 'rechaj', null, null, 'Demo tokens', null);
end $$;

-- What the app shows: "2 / 5 pati demo jodi a", Pro end date.
create or replace function public.play_limits()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); v_pro boolean;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  v_pro := public._is_pro(me);
  return jsonb_build_object(
    'pro', v_pro,
    'pro_until', (select pro_until from public.profiles where id = me),
    'demo_used', public._games_today(me, false),
    'demo_limit', case when v_pro then 0 else greatest(public.setting_int('demo_daily_games', 5), 0) end,
    'bot_used', public._games_today(me, true),
    'bot_limit', case when v_pro then 0 else greatest(public.setting_int('bot_daily_games', 5), 0) end,
    'demo_limit_base', greatest(public.setting_int('demo_daily_games', 5), 0),
    'bot_limit_base', greatest(public.setting_int('bot_daily_games', 5), 0),
    'badge_days', public.setting_int('badge_pro_days', 30),
    'refill_used', public._demo_refilled_this_month(me),
    'refill_next', public._month_start() + interval '1 month');
end $$;

revoke execute on function public._demo_refilled_this_month(uuid) from public, anon, authenticated;
revoke execute on function public.demo_refill(), public.play_limits() from public, anon;
grant execute on function public.demo_refill(), public.play_limits() to authenticated;

-- ===== patch-17-championships.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-17-championships.sql  (run AFTER patch-16-demo-refill-month.sql, in the Supabase SQL Editor)
-- Brown (2026-12-19): championships ("chanpyona") launched by the admin.
--
-- * Admin creates a championship: 8 or 16 players, entry in REAL tokens (any amount), points (or pati)
--   target per match, no-show time limit in minutes, optional registration end time.
-- * Players register: the entry leaves their real wallet at once (held by the championship).
--   They can leave (full refund) until the admin starts it.
-- * If it does not fill (admin cancels, or the registration end time passes), everybody is refunded.
-- * When all seats are full, the admin presses "Start": the app draws the pairs at random.
--   2 players per table; the winner goes to the next round, until the final.
-- * Each match table opens with both players seated. Each player presses "Mwen la" (I am here).
--   When both are here, the match starts. If one is still absent when the admin's time limit ends,
--   he is disqualified and the other one goes through. If BOTH are absent, one of them is drawn at random.
-- * Pot = all entries. The platform keeps rake_percent (10 % by default) of the pot, the 2nd place gets
--   their entry back, the winner gets the rest. Example: 8 x 100 = 800 -> platform 80, 2nd 100, winner 620.
-- * Championship tables have no stake of their own: no token moves at the table, only at the end.
--   Anybody signed in can watch a championship table (spectator); hands stay private (RLS as before).
-- Safe to run more than once.
-- =============================================================================

insert into public.settings(key, value) values ('champ_rake_percent', '10') on conflict (key) do nothing;

-- ---------- tables ----------
create table if not exists public.championships (
  id              uuid primary key default gen_random_uuid(),
  name            text not null check (char_length(name) between 3 and 60),
  size            smallint not null check (size in (8, 16)),
  entry           bigint not null check (entry > 0),
  mode            public.match_mode not null default 'pwen',
  target          smallint not null,
  noshow_minutes  integer not null check (noshow_minutes between 1 and 240),
  rake_percent    numeric(5,2) not null default 10 check (rake_percent between 0 and 50),
  status          text not null default 'open' check (status in ('open','running','finished','cancelled')),
  reg_closes_at   timestamptz,
  pot             bigint not null default 0,
  rake            bigint,
  prize_first     bigint,
  prize_second    bigint,
  current_round   smallint not null default 0,
  winner_id       uuid references public.profiles(id),
  second_id       uuid references public.profiles(id),
  cancel_reason   text,
  created_by      uuid not null references public.profiles(id),
  created_at      timestamptz not null default now(),
  started_at      timestamptz,
  ended_at        timestamptz,
  version         integer not null default 0,
  constraint championships_target_check check ((mode = 'pati' and target between 1 and 15) or (mode = 'pwen' and target between 5 and 200))
);
create index if not exists championships_status_idx on public.championships (status, created_at desc);

create table if not exists public.championship_entries (
  champ_id          uuid not null references public.championships(id),
  user_id           uuid not null references public.profiles(id),
  name              text not null,
  escrow            bigint not null check (escrow > 0),
  status            text not null default 'held' check (status in ('held','refunded','settled')),
  eliminated_round  smallint,
  place             smallint,
  joined_at         timestamptz not null default now(),
  primary key (champ_id, user_id)
);
create index if not exists championship_entries_user_idx on public.championship_entries (user_id, joined_at desc);

create table if not exists public.championship_matches (
  id          bigint generated always as identity primary key,
  champ_id    uuid not null references public.championships(id),
  round       smallint not null,
  slot        smallint not null,
  p1          uuid not null references public.profiles(id),
  p2          uuid not null references public.profiles(id),
  table_id    uuid unique references public.game_tables(id),
  status      text not null default 'waiting' check (status in ('waiting','playing','done','cancelled')),
  p1_ready    boolean not null default false,
  p2_ready    boolean not null default false,
  deadline    timestamptz,
  winner_id   uuid references public.profiles(id),
  loser_id    uuid references public.profiles(id),
  forfeit     text check (forfeit in ('noshow','both_noshow')),
  created_at  timestamptz not null default now(),
  finished_at timestamptz,
  unique (champ_id, round, slot)
);
create index if not exists championship_matches_wait_idx on public.championship_matches (status, deadline);

alter table public.game_tables add column if not exists championship_id uuid references public.championships(id);
alter table public.table_seats add column if not exists champ boolean not null default false;
create index if not exists game_tables_champ_idx on public.game_tables (championship_id) where championship_id is not null;

-- One normal seat at a time, as before. A championship seat does not count here
-- (it is created by the app while the player may still be finishing another game).
drop index if exists public.one_active_seat;
create unique index if not exists one_active_seat on public.table_seats (user_id) where status = 'held' and not is_bot and not champ;

alter table public.championships        enable row level security;
alter table public.championship_entries enable row level security;
alter table public.championship_matches enable row level security;
drop policy if exists championships_select_all on public.championships;
create policy championships_select_all on public.championships for select to authenticated using (true);
grant select on public.championships to authenticated;
-- entries and matches: no policy = read only through champ_get() / champ_list().

-- ---------- money guards on championship tables ----------
-- A championship seat holds no stake: it can never be refunded or removed through the normal table
-- functions (table_leave, admin "cancel table"). Doing so raises, so the whole call is rolled back.
create or replace function public._champ_seat_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if old.champ then raise exception 'championship_table'; end if;
    return old;
  end if;
  if old.champ and new.status = 'refunded' then raise exception 'championship_table'; end if;
  return new;
end $$;
drop trigger if exists table_seats_champ_guard on public.table_seats;
create trigger table_seats_champ_guard before update or delete on public.table_seats
  for each row execute function public._champ_seat_guard();

-- No "Revanj" on a championship table.
create or replace function public._champ_table_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.championship_id is not null and new.rematch_votes is distinct from old.rematch_votes then
    raise exception 'championship_table';
  end if;
  return new;
end $$;
drop trigger if exists game_tables_champ_guard on public.game_tables;
create trigger game_tables_champ_guard before update on public.game_tables
  for each row when (new.championship_id is not null) execute function public._champ_table_guard();

-- ---------- helpers ----------
create or replace function public._champ_rounds(p_size int)
returns int language sql immutable as $$ select case p_size when 16 then 4 when 8 then 3 else 0 end $$;

create or replace function public._champ_has_match(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.table_seats s join public.game_tables t on t.id = s.table_id
                 where s.user_id = p_user and s.champ and s.status = 'held' and t.status in ('waiting','playing'));
$$;

-- Seating a person at a normal table: same as patch 14, but not while a championship match waits for him.
create or replace function public._seat_user(p_table uuid, p_user uuid, p_seat int)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; v_name text;
begin
  select * into t from public.game_tables where id = p_table for update;
  if t.championship_id is not null then raise exception 'championship_table'; end if;
  if public._champ_has_match(p_user) then raise exception 'championship_match_pending'; end if;
  perform public._check_can_stake(p_user, t.stake, t.is_demo);
  if t.is_demo then perform public._check_daily_games(p_user, t.has_bots); end if;
  select name into v_name from public.profiles where id = p_user;
  perform public._ledger_move(p_user, -t.stake, 'stake', 'tab', p_table, null, null, null);
  insert into public.table_seats(table_id, user_id, seat, escrow) values (p_table, p_user, p_seat, t.stake);
  insert into public.game_hands(table_id, seat, user_id) values (p_table, p_seat, p_user)
    on conflict (table_id, seat) do update set user_id = excluded.user_id, tiles = '[]';
  t.names[p_seat + 1] := v_name;
  update public.game_tables set pot = pot + t.stake, names = t.names, version = version + 1 where id = p_table;
end $$;

-- The table the app sends you to: a normal game in progress first, then a championship match.
create or replace function public.my_table()
returns uuid language sql stable security definer set search_path = public as $$
  select s.table_id from public.table_seats s join public.game_tables t on t.id = s.table_id
  where s.user_id = auth.uid() and s.status = 'held'
  order by (t.status = 'playing' and not s.champ) desc, s.champ desc, s.joined_at desc
  limit 1;
$$;

-- ---------- admin: create / start / cancel ----------
create or replace function public.champ_create(p_name text, p_size int, p_entry bigint, p_mode public.match_mode, p_target int,
  p_noshow_minutes int, p_rake_percent numeric default null, p_reg_closes_at timestamptz default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare me uuid := public._require_admin(); v_id uuid; v_rake numeric;
begin
  if char_length(trim(coalesce(p_name, ''))) not between 3 and 60 then raise exception 'championship_name'; end if;
  if p_size not in (8, 16) then raise exception 'invalid_size'; end if;
  if p_entry is null or p_entry < 1 or p_entry > 100000000 then raise exception 'invalid_stake'; end if;
  if p_target is null or not ((p_mode = 'pati' and p_target between 1 and 15) or (p_mode = 'pwen' and p_target between 5 and 200)) then
    raise exception 'invalid_target';
  end if;
  if p_noshow_minutes is null or p_noshow_minutes not between 1 and 240 then raise exception 'championship_noshow'; end if;
  v_rake := coalesce(p_rake_percent, public.setting_num('champ_rake_percent', 10));
  if v_rake < 0 or v_rake > 50 then raise exception 'setting_out_of_range'; end if;
  if p_reg_closes_at is not null and p_reg_closes_at <= now() then raise exception 'championship_date'; end if;
  insert into public.championships(name, size, entry, mode, target, noshow_minutes, rake_percent, reg_closes_at, created_by)
    values (trim(p_name), p_size, p_entry, p_mode, p_target, p_noshow_minutes, v_rake, p_reg_closes_at, me)
    returning id into v_id;
  perform public._audit('champ_create', v_id::text, jsonb_build_object('name', trim(p_name), 'size', p_size, 'entry', p_entry,
    'mode', p_mode, 'target', p_target, 'noshow_minutes', p_noshow_minutes, 'rake_percent', v_rake));
  return v_id;
end $$;

-- Opens a match table: both players seated, nobody pays anything here.
create or replace function public._champ_open_match(p_match bigint)
returns uuid language plpgsql security definer set search_path = public as $$
declare m public.championship_matches; c public.championships; v_id uuid; n1 text; n2 text;
begin
  select * into m from public.championship_matches where id = p_match for update;
  select * into c from public.championships where id = m.champ_id;
  select name into n1 from public.profiles where id = m.p1;
  select name into n2 from public.profiles where id = m.p2;
  insert into public.game_tables(created_by, size, mode, target, stake, names, championship_id,
      two_player_draw, kabes_same_ends, turn_seconds, reveal_seconds)
    values (c.created_by, 2, c.mode, c.target, c.entry, array[n1, n2], c.id,
      public.setting_bool('two_player_draw', true), public.setting_bool('kabes_same_ends', true),
      public.setting_int('turn_seconds', 45), public.setting_int('reveal_seconds', 8))
    returning id into v_id;
  insert into public.table_seats(table_id, user_id, seat, escrow, champ) values (v_id, m.p1, 0, c.entry, true), (v_id, m.p2, 1, c.entry, true);
  insert into public.game_hands(table_id, seat, user_id) values (v_id, 0, m.p1), (v_id, 1, m.p2);
  update public.championship_matches set table_id = v_id, status = 'waiting', p1_ready = false, p2_ready = false,
    deadline = now() + make_interval(mins => c.noshow_minutes) where id = p_match;
  return v_id;
end $$;

create or replace function public.champ_start(p_champ uuid)
returns int language plpgsql security definer set search_path = public as $$
declare c public.championships; v_ids uuid[]; v_n int; k int; v_match bigint; v_rake bigint;
begin
  perform public._require_admin();
  select * into c from public.championships where id = p_champ for update;
  if not found then raise exception 'championship_not_found'; end if;
  if c.status <> 'open' then raise exception 'championship_closed'; end if;
  select array_agg(user_id order by gen_random_uuid()) into v_ids
    from public.championship_entries where champ_id = p_champ and status = 'held';
  v_n := coalesce(array_length(v_ids, 1), 0);
  if v_n <> c.size then raise exception 'championship_not_full'; end if;
  v_rake := floor(c.pot * c.rake_percent / 100.0);
  update public.championships set status = 'running', started_at = now(), current_round = 1, rake = v_rake,
    prize_second = c.entry, prize_first = c.pot - v_rake - c.entry, version = version + 1 where id = p_champ;
  for k in 0 .. c.size / 2 - 1 loop
    insert into public.championship_matches(champ_id, round, slot, p1, p2)
      values (p_champ, 1, k, v_ids[2 * k + 1], v_ids[2 * k + 2]) returning id into v_match;
    perform public._champ_open_match(v_match);
  end loop;
  perform public._audit('champ_start', p_champ::text, jsonb_build_object('pot', c.pot, 'rake', v_rake));
  return c.size / 2;
end $$;

-- Gives every held entry back in full and closes the championship and its open tables.
create or replace function public._champ_refund_all(p_champ uuid, p_reason text)
returns int language plpgsql security definer set search_path = public as $$
declare c public.championships; e record; v_n int := 0;
begin
  select * into c from public.championships where id = p_champ for update;
  if not found or c.status not in ('open','running') then return 0; end if;
  for e in select * from public.championship_entries where champ_id = p_champ and status = 'held' for update loop
    perform public._ledger_move(e.user_id, e.escrow, 'refund', 'chanpyona anile', null, null, c.name, null);
    update public.championship_entries set status = 'refunded' where champ_id = p_champ and user_id = e.user_id;
    v_n := v_n + 1;
  end loop;
  update public.table_seats s set status = 'settled' from public.game_tables t
    where t.id = s.table_id and t.championship_id = p_champ and s.status = 'held';
  update public.game_tables set status = 'cancelled', ended_at = now(), deadline = null, version = version + 1
    where championship_id = p_champ and status in ('waiting','playing');
  update public.championship_matches set status = 'cancelled', finished_at = now() where champ_id = p_champ and status in ('waiting','playing');
  update public.championships set status = 'cancelled', ended_at = now(), cancel_reason = left(p_reason, 200), version = version + 1
    where id = p_champ;
  return v_n;
end $$;

create or replace function public.champ_cancel(p_champ uuid, p_reason text default null)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform public._require_admin();
  if not exists (select 1 from public.championships where id = p_champ and status in ('open','running')) then
    raise exception 'championship_closed';
  end if;
  n := public._champ_refund_all(p_champ, coalesce(nullif(trim(p_reason), ''), 'admin anile'));
  perform public._audit('champ_cancel', p_champ::text, jsonb_build_object('refunded', n, 'reason', p_reason));
  return n;
end $$;

-- ---------- players: register / leave ----------
create or replace function public.champ_join(p_champ uuid)
returns int language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); c public.championships; p public.profiles; v_n int; v_today bigint;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into c from public.championships where id = p_champ for update;
  if not found then raise exception 'championship_not_found'; end if;
  if c.status <> 'open' or (c.reg_closes_at is not null and c.reg_closes_at <= now()) then raise exception 'championship_closed'; end if;
  if exists (select 1 from public.championship_entries where champ_id = p_champ and user_id = me) then raise exception 'championship_already_in'; end if;
  select count(*) into v_n from public.championship_entries where champ_id = p_champ and status = 'held';
  if v_n >= c.size then raise exception 'championship_full'; end if;
  select * into p from public.profiles where id = me;
  if p.suspended or p.is_bot then raise exception 'account_suspended'; end if;
  if p.self_excluded_until is not null and p.self_excluded_until > now() then raise exception 'self_excluded'; end if;
  if p.daily_stake_limit is not null then
    select coalesce(-sum(delta) filter (where kind = 'stake'), 0) - coalesce(sum(delta) filter (where kind = 'refund'), 0)
      into v_today from public.ledger where user_id = me and wallet = 'real' and created_at > now() - interval '24 hours';
    if v_today + c.entry > p.daily_stake_limit then raise exception 'daily_limit'; end if;
  end if;
  perform public._ledger_move(me, -c.entry, 'stake', 'chanpyona', null, null, c.name, null);
  insert into public.championship_entries(champ_id, user_id, name, escrow) values (p_champ, me, p.name, c.entry);
  update public.championships set pot = pot + c.entry, version = version + 1 where id = p_champ;
  return v_n + 1;
end $$;

create or replace function public.champ_leave(p_champ uuid)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); c public.championships; e public.championship_entries;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into c from public.championships where id = p_champ for update;
  if not found then raise exception 'championship_not_found'; end if;
  if c.status <> 'open' then raise exception 'championship_started'; end if;
  select * into e from public.championship_entries where champ_id = p_champ and user_id = me and status = 'held' for update;
  if not found then raise exception 'championship_not_in'; end if;
  perform public._ledger_move(me, e.escrow, 'refund', 'chanpyona kite', null, null, c.name, null);
  delete from public.championship_entries where champ_id = p_champ and user_id = me;
  update public.championships set pot = pot - e.escrow, version = version + 1 where id = p_champ;
end $$;

-- ---------- matches ----------
create or replace function public._champ_start_table(p_table uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.game_tables set status = 'playing', started_at = now(), rake = 0, prize = 0,
    scores = array_fill(0, array[size]), kabes = array_fill(0, array[size]), starter = null, version = version + 1
  where id = p_table and status = 'waiting';
  update public.profiles p set matches_played = matches_played + 1
    from public.table_seats s where s.table_id = p_table and s.user_id = p.id;
  perform public._flag_shared_network(p_table);
  perform public._deal(p_table);
end $$;

-- Winner goes on. After the final: pay the winner and the 2nd, the platform keeps the rake.
create or replace function public._champ_advance(p_match bigint, p_winner uuid, p_loser uuid, p_forfeit text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.championships; m public.championship_matches; sib public.championship_matches; v_next bigint;
begin
  select * into m from public.championship_matches where id = p_match;
  select * into c from public.championships where id = m.champ_id for update;   -- one match at a time per championship
  select * into m from public.championship_matches where id = p_match for update;
  if m.status not in ('waiting','playing') or c.status <> 'running' then return; end if;
  update public.championship_matches set status = 'done', winner_id = p_winner, loser_id = p_loser, forfeit = p_forfeit,
    finished_at = now(), deadline = null where id = p_match;
  update public.championship_entries set eliminated_round = m.round where champ_id = c.id and user_id = p_loser;

  if m.round >= public._champ_rounds(c.size) then
    if c.prize_first > 0 then perform public._ledger_move(p_winner, c.prize_first, 'win', 'chanpyona', null, null, c.name, null); end if;
    if c.prize_second > 0 then perform public._ledger_move(p_loser, c.prize_second, 'win', 'chanpyona 2em', null, null, c.name, null); end if;
    update public.championship_entries set status = 'settled' where champ_id = c.id and status = 'held';
    update public.championship_entries set place = 1 where champ_id = c.id and user_id = p_winner;
    update public.championship_entries set place = 2 where champ_id = c.id and user_id = p_loser;
    update public.championships set status = 'finished', winner_id = p_winner, second_id = p_loser, ended_at = now(),
      version = version + 1 where id = c.id;
    return;
  end if;

  select * into sib from public.championship_matches where champ_id = c.id and round = m.round and slot = (m.slot # 1);
  if found and sib.status = 'done' then
    insert into public.championship_matches(champ_id, round, slot, p1, p2)
      values (c.id, m.round + 1, m.slot / 2,
              case when m.slot % 2 = 0 then p_winner else sib.winner_id end,
              case when m.slot % 2 = 0 then sib.winner_id else p_winner end)
      returning id into v_next;
    perform public._champ_open_match(v_next);
    update public.championships set current_round = greatest(current_round, m.round + 1) where id = c.id;
  end if;
  update public.championships set version = version + 1 where id = c.id;
end $$;

-- A match table finished normally (through _settle): move the bracket on.
create or replace function public._champ_table_finished()
returns trigger language plpgsql security definer set search_path = public as $$
declare m public.championship_matches;
begin
  select * into m from public.championship_matches where table_id = new.id;
  if not found or m.status <> 'playing' then return null; end if;
  perform public._champ_advance(m.id, new.winner_id, case when new.winner_id = m.p1 then m.p2 else m.p1 end, null);
  return null;
end $$;
drop trigger if exists game_tables_champ_finished on public.game_tables;
create trigger game_tables_champ_finished after update of status on public.game_tables
  for each row when (new.championship_id is not null and old.status = 'playing' and new.status = 'finished')
  execute function public._champ_table_finished();

-- "Mwen la": the player shows up. Both here = the match starts.
create or replace function public.champ_ready(p_table uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m public.championship_matches;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into m from public.championship_matches where table_id = p_table for update;
  if not found then raise exception 'table_unavailable'; end if;
  if me not in (m.p1, m.p2) then raise exception 'not_seated'; end if;
  if m.status <> 'waiting' then return jsonb_build_object('status', m.status); end if;
  if m.deadline <= now() then
    perform public._champ_noshow(m.id);   -- too late: the match is decided now
    return jsonb_build_object('status', 'late');
  end if;
  if me = m.p1 then m.p1_ready := true; else m.p2_ready := true; end if;
  update public.championship_matches set p1_ready = m.p1_ready, p2_ready = m.p2_ready,
    status = case when m.p1_ready and m.p2_ready then 'playing' else 'waiting' end where id = m.id;
  if m.p1_ready and m.p2_ready then
    perform public._champ_start_table(p_table);
  else
    update public.game_tables set version = version + 1 where id = p_table;   -- the other player sees "ready" live
  end if;
  update public.championships set version = version + 1 where id = m.champ_id;
  return jsonb_build_object('status', case when m.p1_ready and m.p2_ready then 'playing' else 'waiting' end);
end $$;

-- Time is up and someone is missing: the player who showed up wins. Nobody showed up: random.
create or replace function public._champ_noshow(p_match bigint)
returns void language plpgsql security definer set search_path = public as $$
declare m public.championship_matches; v_win uuid; v_lose uuid; v_forfeit text;
begin
  select * into m from public.championship_matches where id = p_match for update;
  if m.status <> 'waiting' or m.deadline > now() then return; end if;
  if m.p1_ready and not m.p2_ready then v_win := m.p1; v_lose := m.p2; v_forfeit := 'noshow';
  elsif m.p2_ready and not m.p1_ready then v_win := m.p2; v_lose := m.p1; v_forfeit := 'noshow';
  else
    v_forfeit := 'both_noshow';
    if random() < 0.5 then v_win := m.p1; v_lose := m.p2; else v_win := m.p2; v_lose := m.p1; end if;
  end if;
  update public.table_seats set status = 'settled' where table_id = m.table_id and status = 'held';
  update public.game_tables set status = 'finished', ended_at = now(), deadline = null,
    winner_seat = case when v_win = m.p1 then 0 else 1 end, winner_id = v_win, version = version + 1
  where id = m.table_id;
  perform public._champ_advance(m.id, v_win, v_lose, v_forfeit);
end $$;

-- Registration time over without a full championship -> refund everybody. Late players -> disqualified.
create or replace function public._champ_tick(p_champ uuid)
returns int language plpgsql security definer set search_path = public as $$
declare c public.championships; m record; n int := 0;
begin
  select * into c from public.championships where id = p_champ;
  if not found then return 0; end if;
  if c.status = 'open' and c.reg_closes_at is not null and c.reg_closes_at <= now()
     and (select count(*) from public.championship_entries where champ_id = p_champ and status = 'held') < c.size then
    perform public._champ_refund_all(p_champ, 'pa ranpli');
    return 1;
  end if;
  if c.status = 'running' then
    for m in select id from public.championship_matches where champ_id = p_champ and status = 'waiting' and deadline <= now() loop
      perform public._champ_noshow(m.id); n := n + 1;
    end loop;
  end if;
  return n;
end $$;

-- Any app showing the championship may call this when a countdown ends (the database checks the time).
create or replace function public.champ_tick(p_champ uuid)
returns int language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return public._champ_tick(p_champ);
end $$;

-- Safety net run by pg_cron.
create or replace function public.champ_tick_all()
returns int language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select id from public.championships where status in ('open','running') loop
    begin
      n := n + public._champ_tick(r.id);
    exception when others then null;   -- one bad championship must not stop the others
    end;
  end loop;
  return n;
end $$;

-- ---------- read ----------
create or replace function public.champ_list()
returns setof jsonb language sql stable security definer set search_path = public as $$
  select to_jsonb(x) from (
    select c.id, c.name, c.size, c.entry, c.mode, c.target, c.noshow_minutes, c.rake_percent, c.status, c.reg_closes_at,
      c.pot, c.created_at, c.started_at, c.ended_at, c.cancel_reason,
      -- the round being played now: the earliest round that still has an open match
      coalesce((select min(m.round) from public.championship_matches m where m.champ_id = c.id and m.status in ('waiting','playing')),
               c.current_round) as current_round,
      coalesce(c.rake, floor(c.size * c.entry * c.rake_percent / 100.0)::bigint) as rake,
      coalesce(c.prize_first, c.size * c.entry - floor(c.size * c.entry * c.rake_percent / 100.0)::bigint - c.entry) as prize_first,
      coalesce(c.prize_second, c.entry) as prize_second,
      (select count(*) from public.championship_entries e where e.champ_id = c.id and e.status <> 'refunded') as players,
      exists (select 1 from public.championship_entries e where e.champ_id = c.id and e.user_id = auth.uid() and e.status <> 'refunded') as entered,
      (select name from public.profiles where id = c.winner_id) as winner_name,
      public._champ_rounds(c.size) as rounds
    from public.championships c
    where c.status in ('open','running') or c.ended_at > now() - interval '30 days'
    order by (c.status = 'running') desc, (c.status = 'open') desc, coalesce(c.ended_at, c.created_at) desc
    limit 60) x;
$$;

create or replace function public.champ_get(p_champ uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select j into v from public.champ_list() j where (j->>'id')::uuid = p_champ;
  if v is null then
    select to_jsonb(c) - 'created_by' into v from public.championships c where id = p_champ;
    if v is null then raise exception 'championship_not_found'; end if;
  end if;
  return v || jsonb_build_object(
    'me', auth.uid(),
    'entries', coalesce((select jsonb_agg(jsonb_build_object('user_id', e.user_id, 'name', e.name, 'status', e.status,
        'eliminated_round', e.eliminated_round, 'place', e.place) order by e.place nulls last, e.joined_at)
      from public.championship_entries e where e.champ_id = p_champ and e.status <> 'refunded'), '[]'),
    'matches', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'round', m.round, 'slot', m.slot,
        'p1', m.p1, 'p2', m.p2, 'p1_name', t.names[1], 'p2_name', t.names[2], 'table_id', m.table_id, 'status', m.status,
        'p1_ready', m.p1_ready, 'p2_ready', m.p2_ready, 'deadline', m.deadline, 'winner_id', m.winner_id, 'forfeit', m.forfeit,
        'scores', t.scores, 'table_status', t.status) order by m.round, m.slot)
      from public.championship_matches m left join public.game_tables t on t.id = m.table_id where m.champ_id = p_champ), '[]'));
end $$;

-- ---------- realtime + cron ----------
do $$ begin
  alter publication supabase_realtime add table public.championships;
exception when duplicate_object then null; when undefined_object then null;
end $$;
do $$ begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'tize-champ-tick';
  perform cron.schedule('tize-champ-tick', '10 seconds', 'select public.champ_tick_all()');
exception when others then
  raise notice 'pg_cron not available (%): championship timers then run only when someone has the page open.', sqlerrm;
end $$;

-- ---------- permissions ----------
revoke execute on function public._champ_seat_guard(), public._champ_table_guard(), public._champ_rounds(int),
  public._champ_has_match(uuid), public._champ_open_match(bigint), public._champ_refund_all(uuid, text),
  public._champ_start_table(uuid), public._champ_advance(bigint, uuid, uuid, text), public._champ_table_finished(),
  public._champ_noshow(bigint), public._champ_tick(uuid), public.champ_tick_all(), public._seat_user(uuid, uuid, int)
  from public, anon, authenticated;
revoke execute on function public.champ_create(text, int, bigint, public.match_mode, int, int, numeric, timestamptz),
  public.champ_start(uuid), public.champ_cancel(uuid, text), public.champ_join(uuid), public.champ_leave(uuid),
  public.champ_ready(uuid), public.champ_tick(uuid), public.champ_list(), public.champ_get(uuid), public.my_table()
  from public, anon;
grant execute on function public.champ_create(text, int, bigint, public.match_mode, int, int, numeric, timestamptz),
  public.champ_start(uuid), public.champ_cancel(uuid, text), public.champ_join(uuid), public.champ_leave(uuid),
  public.champ_ready(uuid), public.champ_tick(uuid), public.champ_list(), public.champ_get(uuid), public.my_table()
  to authenticated;

-- ===== patch-18-champion-badge.sql (included here for fresh installs) =====
-- =============================================================================
-- patch-18-champion-badge.sql  (run AFTER patch-17-championships.sql, in the Supabase SQL Editor)
-- Brown (2026-12-19): the winner of a championship gets the "Chanpyon" badge for 1 month.
--
-- * Given automatically when the final ends (no payment). Length = setting champ_badge_days (30).
-- * Winning again while the badge is active adds another month to the end date.
-- * profiles.champion_until (active while in the future) and profiles.champion_wins (titles won).
-- * pro_lookup() now also says who is champion (champ_ids, champ_names), so the app shows the badge
--   next to the name everywhere the Pro badge appears.
-- Safe to run more than once.
-- =============================================================================

alter table public.profiles add column if not exists champion_until timestamptz;
alter table public.profiles add column if not exists champion_wins integer not null default 0;
insert into public.settings(key, value) values ('champ_badge_days', '30') on conflict (key) do nothing;

-- Champions of championships that ended before this patch get their month too (from the final).
update public.profiles p set champion_wins = x.n,
  champion_until = greatest(coalesce(p.champion_until, x.last_win), x.last_win + interval '30 days')
from (select winner_id, count(*)::int n, max(ended_at) last_win from public.championships
      where status = 'finished' and winner_id is not null group by winner_id) x
where p.id = x.winner_id and p.champion_wins = 0;

-- Winner goes on. After the final: pay the winner and the 2nd, the platform keeps the rake.
create or replace function public._champ_advance(p_match bigint, p_winner uuid, p_loser uuid, p_forfeit text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.championships; m public.championship_matches; sib public.championship_matches; v_next bigint;
begin
  select * into m from public.championship_matches where id = p_match;
  select * into c from public.championships where id = m.champ_id for update;   -- one match at a time per championship
  select * into m from public.championship_matches where id = p_match for update;
  if m.status not in ('waiting','playing') or c.status <> 'running' then return; end if;
  update public.championship_matches set status = 'done', winner_id = p_winner, loser_id = p_loser, forfeit = p_forfeit,
    finished_at = now(), deadline = null where id = p_match;
  update public.championship_entries set eliminated_round = m.round where champ_id = c.id and user_id = p_loser;

  if m.round >= public._champ_rounds(c.size) then
    if c.prize_first > 0 then perform public._ledger_move(p_winner, c.prize_first, 'win', 'chanpyona', null, null, c.name, null); end if;
    if c.prize_second > 0 then perform public._ledger_move(p_loser, c.prize_second, 'win', 'chanpyona 2em', null, null, c.name, null); end if;
    update public.championship_entries set status = 'settled' where champ_id = c.id and status = 'held';
    update public.championship_entries set place = 1 where champ_id = c.id and user_id = p_winner;
    update public.championship_entries set place = 2 where champ_id = c.id and user_id = p_loser;
    update public.championships set status = 'finished', winner_id = p_winner, second_id = p_loser, ended_at = now(),
      version = version + 1 where id = c.id;
    -- Champion badge: one month (champ_badge_days), added to the end date if he is already champion.
    update public.profiles set champion_wins = champion_wins + 1,
      champion_until = greatest(coalesce(champion_until, now()), now()) + make_interval(days => public.setting_int('champ_badge_days', 30)::int)
    where id = p_winner;
    return;
  end if;

  select * into sib from public.championship_matches where champ_id = c.id and round = m.round and slot = (m.slot # 1);
  if found and sib.status = 'done' then
    insert into public.championship_matches(champ_id, round, slot, p1, p2)
      values (c.id, m.round + 1, m.slot / 2,
              case when m.slot % 2 = 0 then p_winner else sib.winner_id end,
              case when m.slot % 2 = 0 then sib.winner_id else p_winner end)
      returning id into v_next;
    perform public._champ_open_match(v_next);
    update public.championships set current_round = greatest(current_round, m.round + 1) where id = c.id;
  end if;
  update public.championships set version = version + 1 where id = c.id;
end $$;

create or replace function public.pro_lookup(p_ids uuid[] default '{}', p_names text[] default '{}')
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if coalesce(array_length(p_ids, 1), 0) + coalesce(array_length(p_names, 1), 0) > 300 then raise exception 'too_many'; end if;
  return jsonb_build_object(
    'ids', coalesce((select jsonb_agg(p.id) from public.profiles p
                     where p.pro_until > now() and not p.suspended and p.id = any(coalesce(p_ids, '{}'))), '[]'::jsonb),
    'names', coalesce((select jsonb_agg(p.name::text) from public.profiles p
                       where p.pro_until > now() and not p.suspended and p.name = any(coalesce(p_names, '{}')::citext[])), '[]'::jsonb),
    'champ_ids', coalesce((select jsonb_agg(p.id) from public.profiles p
                     where p.champion_until > now() and not p.suspended and p.id = any(coalesce(p_ids, '{}'))), '[]'::jsonb),
    'champ_names', coalesce((select jsonb_agg(p.name::text) from public.profiles p
                       where p.champion_until > now() and not p.suspended and p.name = any(coalesce(p_names, '{}')::citext[])), '[]'::jsonb));
end $$;

revoke execute on function public._champ_advance(bigint, uuid, uuid, text) from public, anon, authenticated;
revoke execute on function public.pro_lookup(uuid[], text[]) from public, anon;
grant execute on function public.pro_lookup(uuid[], text[]) to authenticated;

-- ===== patch-19-champ-grants.sql (included here for fresh installs) =====
revoke all on public.championships, public.championship_entries, public.championship_matches from anon, authenticated;
grant select on public.championships to authenticated;
