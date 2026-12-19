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
