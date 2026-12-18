-- Tests for patch-12-badge.sql (Pro badge bought with Bazik MonCash). THROWAWAY database only.
\set ON_ERROR_STOP 1
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000012a1', 'p12a@x.ht', '{"name":"Pro12","adult":true}'),
 ('00000000-0000-0000-0000-0000000012a2', 'p12b@x.ht', '{"name":"Lot12","adult":true}'),
 ('00000000-0000-0000-0000-0000000012a3', 'p12c@x.ht', '{"name":"Adm12","adult":true}');
update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000012a3';

create or replace function pg_temp.expect(p_sql text, p_err text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL expected % from %', p_err, p_sql;
exception when others then
  if sqlerrm like 'FAIL%' then raise; end if;
  if sqlerrm <> p_err then raise exception 'FAIL % gave % instead of %', p_sql, sqlerrm, p_err; end if;
end $$;
create or replace function pg_temp.as_user(u uuid, aal text default 'aal1') returns void language sql as $$
  select set_config('request.jwt.claim.sub', u::text, false), set_config('request.jwt.claims', json_build_object('aal', aal)::text, false);
$$;

do $$
declare a uuid := '00000000-0000-0000-0000-0000000012a1'; b uuid := '00000000-0000-0000-0000-0000000012a2';
  adm uuid := '00000000-0000-0000-0000-0000000012a3';
  r jsonb; r2 jsonb; pid uuid; bal0 bigint; led0 int; s text; old_bazik jsonb;
begin
  select value into old_bazik from public.settings where key = 'bazik_payments';
  select balance into bal0 from public.profiles where id = a;
  select count(*) into led0 from public.ledger where user_id = a;
  perform pg_temp.as_user(a);
  if (public.shop_info()->>'badge_pro_price_htg')::numeric <> 500 then raise exception 'FAIL price %', public.shop_info(); end if;

  -- Bazik off: no badge sale.
  update public.settings set value = 'false' where key = 'bazik_payments';
  perform pg_temp.expect('select public.payment_create_badge()', 'bazik_off');
  update public.settings set value = 'true' where key = 'bazik_payments';
  -- Price 0 = not for sale.
  update public.settings set value = '0' where key = 'badge_pro_price_htg';
  perform pg_temp.expect('select public.payment_create_badge()', 'badge_unavailable');
  update public.settings set value = '500' where key = 'badge_pro_price_htg';

  r := public.payment_create_badge();
  pid := (r->>'id')::uuid;
  if (r->>'price_htg')::numeric <> 500 or r->>'item' <> 'badge_pro' then raise exception 'FAIL create %', r; end if;
  if (select tokens from public.payments where id = pid) <> 0 then raise exception 'FAIL tokens'; end if;
  -- A token payment with 0 tokens is still refused.
  begin
    insert into public.payments(user_id, tokens, price_htg, provider, payer_phone) values (a, 0, 10, 'moncash', '');
    raise exception 'FAIL zero-token purchase';
  exception when check_violation then null; end;

  perform public.bz_payment_attach(pid, a, 'ORD12', 'https://moncash.test/x', '{}');
  -- Wrong amount, wrong order, failure: no badge.
  if public.bz_payment_settle(pid, 'ORD12', 'T12', 100, true, '{}') <> 'amount_mismatch' then raise exception 'FAIL amount'; end if;
  if public.bz_payment_settle(pid, 'OTHER', 'T12', 500, true, '{}') <> 'order_mismatch' then raise exception 'FAIL order'; end if;
  if (select pro_since from public.profiles where id = a) is not null then raise exception 'FAIL pro too early'; end if;
  -- Paid: badge on, tokens and ledger untouched; second webhook does nothing.
  s := public.bz_payment_settle(pid, 'ORD12', 'T12', 500, true, '{}');
  if s <> 'confirmed' then raise exception 'FAIL settle %', s; end if;
  if (select pro_since from public.profiles where id = a) is null then raise exception 'FAIL no badge'; end if;
  if public.bz_payment_settle(pid, 'ORD12', 'T12', 500, true, '{}') <> 'already_confirmed' then raise exception 'FAIL twice'; end if;
  if (select balance from public.profiles where id = a) <> bal0 then raise exception 'FAIL balance moved'; end if;
  if (select count(*) from public.ledger where user_id = a) <> led0 then raise exception 'FAIL ledger moved'; end if;
  perform pg_temp.expect('select public.payment_create_badge()', 'badge_already_owned');

  -- Everyone can see who is Pro (by id or name); suspended players are hidden.
  perform pg_temp.as_user(b);
  r2 := public.pro_lookup(array[a, b], array['pro12', 'Lot12', 'Nobody']);
  if r2->'ids' <> jsonb_build_array(a) or r2->'names' <> '["Pro12"]'::jsonb then raise exception 'FAIL lookup %', r2; end if;
  -- Players cannot give themselves the badge.
  perform pg_temp.expect(format('select public.admin_set_pro(%L, true, %L)', b, 'mwen vle l'), 'not_admin');

  -- A failed Bazik payment gives nothing.
  r := public.payment_create_badge();
  perform public.bz_payment_attach((r->>'id')::uuid, b, 'ORD12B', 'https://moncash.test/y', '{}');
  if public.bz_payment_settle((r->>'id')::uuid, 'ORD12B', null, null, false, '{}') <> 'failed' then raise exception 'FAIL failed'; end if;
  if (select pro_since from public.profiles where id = b) is not null then raise exception 'FAIL badge on failure'; end if;

  -- Admin: confirm by hand (with a reference), give / remove, audited.
  r := public.payment_create_badge();
  update public.payments set provider_ref = 'REF12' where id = (r->>'id')::uuid;
  perform pg_temp.as_user(adm, 'aal2');
  if not public.admin_payment_confirm((r->>'id')::uuid) then raise exception 'FAIL admin confirm'; end if;
  if public.admin_payment_confirm((r->>'id')::uuid) then raise exception 'FAIL admin twice'; end if;
  if (select pro_since from public.profiles where id = b) is null then raise exception 'FAIL admin badge'; end if;
  perform pg_temp.expect(format('select public.admin_set_pro(%L, false, %L)', b, 'x'), 'reason_required');
  perform public.admin_set_pro(b, false, 'Peman ranbouse');
  if (select pro_until from public.profiles where id = b) is not null then raise exception 'FAIL remove'; end if;   -- patch-14: pro_since stays (first time Pro)
  perform public.admin_set_pro(b, true, 'Kado pou tounwa');
  if (select pro_since from public.profiles where id = b) is null then raise exception 'FAIL give'; end if;
  if (select count(*) from public.admin_audit where action in ('badge_give','badge_remove')) < 2 then raise exception 'FAIL audit'; end if;
  perform public.admin_set_setting('badge_pro_price_htg', '"750"');
  if public.setting_num('badge_pro_price_htg', 0) <> 750 then raise exception 'FAIL setting'; end if;
  perform pg_temp.expect($q$select public.admin_set_setting('badge_pro_price_htg', '"80000"')$q$, 'setting_out_of_range');
  update public.settings set value = '500' where key = 'badge_pro_price_htg';

  -- Token purchases still credit tokens exactly once.
  perform pg_temp.as_user(a);
  update public.settings set value = '2' where key = 'buy_htg_per_token';
  update public.settings set value = 'true' where key = 'sales_open';
  r := public.payment_create_custom(50, 'moncash', null);
  perform public.bz_payment_attach((r->>'id')::uuid, a, 'ORD12C', 'https://moncash.test/z', '{}');
  if public.bz_payment_settle((r->>'id')::uuid, 'ORD12C', 'T12C', 100, true, '{}') <> 'confirmed' then raise exception 'FAIL token buy'; end if;
  if (select balance from public.profiles where id = a) <> bal0 + 50 then raise exception 'FAIL token credit'; end if;
  update public.settings set value = old_bazik where key = 'bazik_payments';
  raise notice 'badge checks OK';
end $$;
