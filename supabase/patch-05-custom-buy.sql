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
