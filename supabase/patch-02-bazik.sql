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
