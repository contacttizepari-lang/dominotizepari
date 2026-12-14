-- Tests for patch-02-bazik.sql. THROWAWAY database only.
-- Order: supabase_stub.sql, schema.sql, patch-02-bazik.sql, then this file.
\set ON_ERROR_STOP 1
update public.settings set value = 'true' where key = 'demo_mode';
update public.settings set value = '1000' where key = 'demo_bonus';
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000000b1', 'b1@x.ht', '{"name":"Wanda","adult":true}'),
 ('00000000-0000-0000-0000-0000000000b2', 'b2@x.ht', '{"name":"Admina","adult":true}');
update public.profiles set role = 'admin' where name = 'Admina';
-- Real tokens for the test players (demo tokens are a separate wallet since patch-06).
select public._ledger_move(id, 1000 - balance, 'adjust', 'test', null, null, 'test funding', null) from public.profiles where balance < 1000 and name in ('Wanda','Admina');

create or replace function pg_temp.as_user(u uuid, aal text default 'aal1') returns void language sql as $$
  select set_config('request.jwt.claim.sub', u::text, false), set_config('request.jwt.claims', json_build_object('aal', aal)::text, false);
$$;
create or replace function pg_temp.bal(u uuid) returns bigint language sql as $$ select balance from public.profiles where id = u $$;

do $$
declare
  w uuid := '00000000-0000-0000-0000-0000000000b1'; a uuid := '00000000-0000-0000-0000-0000000000b2';
  r jsonb; r2 jsonb; ok boolean; s text;
begin
  perform pg_temp.as_user(w);
  -- closed by default
  begin perform public.withdrawal_request(100, 'moncash', '3712-3456', 'Wanda', 'Jn'); raise exception 'FAIL closed';
  exception when others then if sqlerrm <> 'withdrawals_closed' then raise exception 'FAIL closed: %', sqlerrm; end if; end;
  update public.settings set value = 'true' where key = 'withdrawals_open';
  begin perform public.withdrawal_request(100, 'moncash', '37123456', 'Wanda', 'Jn'); raise exception 'FAIL rate 0';
  exception when others then if sqlerrm <> 'withdrawals_closed' then raise exception 'FAIL rate0: %', sqlerrm; end if; end;
  update public.settings set value = '2.5' where key = 'token_htg_rate';
  update public.settings set value = '10' where key = 'withdraw_fee_percent';
  update public.settings set value = '500' where key = 'withdraw_auto_daily_htg';
  update public.settings set value = '10' where key = 'withdraw_min_tokens';
  if (public.shop_info()->>'withdrawals_open')::boolean is not true then raise exception 'FAIL shop_info'; end if;

  -- bad inputs
  begin perform public.withdrawal_request(5, 'moncash', '37123456', 'Wanda', 'Jn'); raise exception 'FAIL min';
  exception when others then if sqlerrm <> 'withdraw_too_small' then raise exception 'FAIL min: %', sqlerrm; end if; end;
  begin perform public.withdrawal_request(100, 'moncash', '123', 'Wanda', 'Jn'); raise exception 'FAIL phone';
  exception when others then if sqlerrm <> 'invalid_phone' then raise exception 'FAIL phone: %', sqlerrm; end if; end;
  begin perform public.withdrawal_request(100, 'moncash', '37123456', '', 'Jn'); raise exception 'FAIL name';
  exception when others then if sqlerrm <> 'name_required' then raise exception 'FAIL name: %', sqlerrm; end if; end;
  begin perform public.withdrawal_request(5000, 'moncash', '37123456', 'Wanda', 'Jn'); raise exception 'FAIL balance';
  exception when others then if sqlerrm <> 'insufficient_tokens' then raise exception 'FAIL balance: %', sqlerrm; end if; end;
  if exists (select 1 from public.withdrawals) then raise exception 'FAIL row left after error'; end if;
  if pg_temp.bal(w) <> 1000 then raise exception 'FAIL balance changed'; end if;

  -- 1) small: auto-approved, 100 tokens x 2.5 = 250 HTG - 10% = 225
  r := public.withdrawal_request(100, 'moncash', '+509 3712 3456', 'Wanda', 'Jn');
  if r->>'status' <> 'approved' or (r->>'amount_htg')::numeric <> 225 or (r->>'fee_htg')::numeric <> 25 then raise exception 'FAIL quote %', r; end if;
  if pg_temp.bal(w) <> 900 then raise exception 'FAIL hold'; end if;
  begin perform public.withdrawal_request(10, 'moncash', '37123456', 'Wanda', 'Jn'); raise exception 'FAIL second pending';
  exception when others then if sqlerrm <> 'withdrawal_pending' then raise exception 'FAIL pending: %', sqlerrm; end if; end;
  -- send once
  r2 := public.bz_withdrawal_claim((r->>'id')::uuid);
  if r2 is null or r2->>'phone' <> '37123456' then raise exception 'FAIL claim %', r2; end if;
  if public.bz_withdrawal_claim((r->>'id')::uuid) is not null then raise exception 'FAIL double claim'; end if;
  perform public.bz_withdrawal_txn((r->>'id')::uuid, 'TRF_1', '{}');
  if public.bz_withdrawal_result(r->>'reference', 'TRF_1', true, null, '{}') <> 'sent' then raise exception 'FAIL sent'; end if;
  if public.bz_withdrawal_result(r->>'reference', 'TRF_1', false, 'late fail', '{}') <> 'already_final' then raise exception 'FAIL final'; end if;
  if pg_temp.bal(w) <> 900 then raise exception 'FAIL refund after sent'; end if;

  -- 2) over the daily auto limit -> review; admin rejects -> refund once
  r := public.withdrawal_request(200, 'natcash', '41234567', 'Wanda', 'Jn');   -- 450 HTG, today 225+450 > 500
  if r->>'status' <> 'review' then raise exception 'FAIL review %', r; end if;
  if public.bz_withdrawal_claim((r->>'id')::uuid) is not null then raise exception 'FAIL claim before approval'; end if;
  perform pg_temp.as_user(a, 'aal1');
  begin perform public.admin_withdrawal_reject((r->>'id')::uuid, 'test reason'); raise exception 'FAIL mfa';
  exception when others then if sqlerrm <> 'mfa_required' then raise exception 'FAIL mfa: %', sqlerrm; end if; end;
  perform pg_temp.as_user(a, 'aal2');
  perform public.admin_withdrawal_reject((r->>'id')::uuid, 'test reason');
  begin perform public.admin_withdrawal_reject((r->>'id')::uuid, 'again'); raise exception 'FAIL double reject';
  exception when others then if sqlerrm <> 'withdrawal_closed' then raise exception 'FAIL reject2: %', sqlerrm; end if; end;
  if pg_temp.bal(w) <> 900 then raise exception 'FAIL reject refund % ', pg_temp.bal(w); end if;

  -- 3) review -> admin approves -> Bazik fails -> refund once
  perform pg_temp.as_user(w);
  r := public.withdrawal_request(200, 'moncash', '37123456', 'Wanda', 'Jn');
  perform pg_temp.as_user(a, 'aal2');
  perform public.admin_withdrawal_approve((r->>'id')::uuid);
  if public.bz_withdrawal_claim((r->>'id')::uuid) is null then raise exception 'FAIL claim approved'; end if;
  if public.bz_withdrawal_result(r->>'reference', null, false, 'Insufficient funds in wallet', '{}') <> 'failed' then raise exception 'FAIL fail'; end if;
  if public.bz_withdrawal_result(r->>'reference', null, false, 'dup', '{}') <> 'already_final' then raise exception 'FAIL dup fail'; end if;
  if pg_temp.bal(w) <> 900 then raise exception 'FAIL fail refund %', pg_temp.bal(w); end if;
  if (select count(*) from public.ledger where kind = 'refund' and ref = r->>'reference') <> 1 then raise exception 'FAIL refund count'; end if;

  -- 4) stuck in sending: admin resolves only after 10 minutes
  perform pg_temp.as_user(w);
  r := public.withdrawal_request(10, 'moncash', '37123456', 'Wanda', 'Jn');
  perform public.bz_withdrawal_claim((r->>'id')::uuid);
  perform pg_temp.as_user(a, 'aal2');
  begin perform public.admin_withdrawal_resolve((r->>'id')::uuid, false, 'checked dashboard'); raise exception 'FAIL too recent';
  exception when others then if sqlerrm <> 'withdrawal_too_recent' then raise exception 'FAIL recent: %', sqlerrm; end if; end;
  update public.withdrawals set updated_at = now() - interval '11 minutes' where id = (r->>'id')::uuid;
  perform public.admin_withdrawal_resolve((r->>'id')::uuid, false, 'checked dashboard');
  if pg_temp.bal(w) <> 900 then raise exception 'FAIL resolve refund'; end if;

  -- 5) Bazik payment: credit once, amount checked
  update public.token_packs set price_htg = 250 where tokens = 100;
  update public.settings set value = 'true' where key = 'sales_open';
  perform pg_temp.as_user(w);
  r := public.payment_create((select id from public.token_packs where tokens = 100), 'moncash', '37123456');
  perform public.bz_payment_attach((r->>'id')::uuid, w, 'BZK_sandbox_1', 'https://pay.example/x', '{}');
  begin perform public.bz_payment_attach((r->>'id')::uuid, w, 'BZK_sandbox_2', 'x', '{}'); raise exception 'FAIL reattach';
  exception when others then if sqlerrm <> 'payment_not_found' then raise exception 'FAIL reattach: %', sqlerrm; end if; end;
  if public.bz_payment_settle((r->>'id')::uuid, 'BZK_other', 't1', 250, true, '{}') <> 'order_mismatch' then raise exception 'FAIL order check'; end if;
  if public.bz_payment_settle((r->>'id')::uuid, 'BZK_sandbox_1', 't1', 100, true, '{}') <> 'amount_mismatch' then raise exception 'FAIL amount check'; end if;
  if pg_temp.bal(w) <> 900 then raise exception 'FAIL credited on mismatch'; end if;
  if public.bz_payment_settle((r->>'id')::uuid, 'BZK_sandbox_1', 't1', 250, true, '{}') <> 'confirmed' then raise exception 'FAIL confirm'; end if;
  if public.bz_payment_settle((r->>'id')::uuid, 'BZK_sandbox_1', 't1', 250, true, '{}') <> 'already_confirmed' then raise exception 'FAIL double'; end if;
  if pg_temp.bal(w) <> 1000 then raise exception 'FAIL purchase credit %', pg_temp.bal(w); end if;
  -- a manual payment can never be settled by a webhook
  r := public.payment_create((select id from public.token_packs where tokens = 100), 'moncash', '37123456');
  if public.bz_payment_settle((r->>'id')::uuid, null, 't2', 250, true, '{}') <> 'not_bazik' then raise exception 'FAIL manual guard'; end if;
  -- webhook idempotency
  if not public.bz_webhook_log('evt_1', 'sandbox', 'payment.succeeded', '{}') then raise exception 'FAIL log'; end if;
  if public.bz_webhook_log('evt_1', 'sandbox', 'payment.succeeded', '{}') then raise exception 'FAIL dup log'; end if;
  raise notice 'bazik money checks OK';
end $$;

-- Ledger integrity (must stay consistent)
do $$ begin
  if exists (select p.id from public.profiles p left join public.ledger l on l.user_id = p.id and l.wallet = 'real'
             group by p.id, p.balance having p.balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL ledger integrity'; end if;
  if exists (select p.id from public.profiles p left join public.ledger l on l.user_id = p.id and l.wallet = 'demo'
             group by p.id, p.demo_balance having p.demo_balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL demo ledger integrity'; end if;
  raise notice 'ledger integrity OK';
end $$;

-- Permissions: players cannot call the Edge Function helpers or write withdrawals.
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b1', false);
set role authenticated;
do $$ declare n int; begin
  begin perform public.bz_withdrawal_result('x', null, true, null, '{}'); raise exception 'FAIL bz callable';
  exception when insufficient_privilege then null; end;
  begin perform public.bz_payment_settle(gen_random_uuid(), null, null, 1, true, '{}'); raise exception 'FAIL settle callable';
  exception when insufficient_privilege then null; end;
  begin update public.withdrawals set status = 'sent'; raise exception 'FAIL withdrawal writable';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.webhook_events; raise exception 'FAIL webhook readable';
  exception when insufficient_privilege then null; end;
  select count(*) into n from public.withdrawals;
  if n <> 4 then raise exception 'FAIL own withdrawals visible: %', n; end if;
  raise notice 'bazik permission checks OK';
end $$;
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', false);
set role authenticated;
do $$ declare n int; begin
  select count(*) into n from public.withdrawals;
  if n <> 0 then raise exception 'FAIL other withdrawals visible'; end if;
  raise notice 'bazik RLS OK';
end $$;
reset role;
