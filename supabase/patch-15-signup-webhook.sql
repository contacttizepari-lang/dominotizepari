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
