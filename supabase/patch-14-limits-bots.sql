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
