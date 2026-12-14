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
  ('kabes_same_ends',   'true'),     -- same number on both ends + matching non-double = 2 kabès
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
  check ((mode = 'pati' and target in (1,2,3,5)) or (mode = 'pwen' and target in (10,20,30,50,100)))
);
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
  -- 2 kabès is decided BEFORE the tile leaves the hand and the ends change
  if jsonb_array_length(h) = 1 and a <> b and n > 0 then
    v_kabes := (a = e0 or b = e0) and (a = e1 or b = e1) and (t.kabes_same_ends or e0 <> e1);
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
  if not ((p_mode = 'pati' and p_target in (1,2,3,5)) or (p_mode = 'pwen' and p_target in (10,20,30,50,100))) then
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
