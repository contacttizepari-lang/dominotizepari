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
