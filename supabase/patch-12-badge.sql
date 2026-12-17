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
