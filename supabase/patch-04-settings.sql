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
