-- Tests for patch-09-admin-send.sql (admin sends real or demo tokens). THROWAWAY database only.
\set ON_ERROR_STOP 1
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000009b1', 'adm9@x.ht', '{"name":"Admin9","adult":true}'),
 ('00000000-0000-0000-0000-0000000009b2', 'ply9@x.ht', '{"name":"Player9","adult":true}');
update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000009b1';

create or replace function pg_temp.expect(p_sql text, p_err text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL expected % from %', p_err, p_sql;
exception when others then
  if sqlerrm like 'FAIL%' then raise; end if;
  if sqlerrm <> p_err then raise exception 'FAIL % gave % instead of %', p_sql, sqlerrm, p_err; end if;
end $$;

do $$
declare adm uuid := '00000000-0000-0000-0000-0000000009b1'; ply uuid := '00000000-0000-0000-0000-0000000009b2';
  real0 bigint; demo0 bigint; n0 int;
begin
  select balance, demo_balance into real0, demo0 from public.profiles where id = ply;
  -- A player cannot send; an admin without the 2-step code cannot either.
  perform set_config('request.jwt.claim.sub', ply::text, false);
  perform set_config('request.jwt.claims', '{"aal":"aal2"}', false);
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, 100, %L, %L)', ply, 'real', 'Bonis test'), 'not_admin');
  perform set_config('request.jwt.claim.sub', adm::text, false);
  perform set_config('request.jwt.claims', '{"aal":"aal1"}', false);
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, 100, %L, %L)', ply, 'real', 'Bonis test'), 'mfa_required');
  perform set_config('request.jwt.claims', '{"aal":"aal2"}', false);

  -- Checks.
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, 0, %L, %L)', ply, 'real', 'Bonis test'), 'send_amount_invalid');
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, -5, %L, %L)', ply, 'real', 'Bonis test'), 'send_amount_invalid');
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, 1000001, %L, %L)', ply, 'real', 'Bonis test'), 'send_amount_invalid');
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, 10, %L, %L)', ply, 'gold', 'Bonis test'), 'send_wallet_invalid');
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, 10, %L, %L)', ply, 'real', 'ok'), 'reason_required');
  perform pg_temp.expect(format('select public.admin_send_tokens(%L, 10, %L, %L)', gen_random_uuid(), 'real', 'Bonis test'), 'player_not_found');

  -- Real send: real balance only, ledger 'adjust' with the admin as actor, audit row.
  select count(*) into n0 from public.admin_audit where action = 'send_tokens';
  if public.admin_send_tokens(ply, 250, 'real', 'Bonis lansman') <> real0 + 250 then raise exception 'FAIL real return'; end if;
  if (select demo_balance from public.profiles where id = ply) <> demo0 then raise exception 'FAIL demo touched'; end if;
  if not exists (select 1 from public.ledger where user_id = ply and kind = 'adjust' and wallet = 'real' and delta = 250 and note = 'Bonis lansman') then
    raise exception 'FAIL real ledger';
  end if;
  -- Demo send: demo balance only.
  perform public.admin_send_tokens(ply, 300, 'demo', 'Plis token demo');
  if (select balance from public.profiles where id = ply) <> real0 + 250 then raise exception 'FAIL real touched by demo send'; end if;
  if (select demo_balance from public.profiles where id = ply) <> demo0 + 300 then raise exception 'FAIL demo send'; end if;
  if (select count(*) from public.admin_audit where action = 'send_tokens') <> n0 + 2 then raise exception 'FAIL audit'; end if;

  -- Both wallets still match the ledger.
  if exists (select 1 from public.profiles p left join public.ledger l on l.user_id = p.id group by p.id, p.balance, p.demo_balance
             having p.balance <> coalesce(sum(l.delta) filter (where l.wallet = 'real'), 0)
                 or p.demo_balance <> coalesce(sum(l.delta) filter (where l.wallet = 'demo'), 0)) then raise exception 'FAIL ledger'; end if;
  raise notice 'admin send checks OK';
end $$;

-- anon cannot call it.
set role anon;
do $$ begin
  begin perform public.admin_send_tokens('00000000-0000-0000-0000-0000000009b2', 10, 'real', 'Bonis test'); raise exception 'FAIL anon';
  exception when insufficient_privilege then null; end;
  raise notice 'admin send permission OK';
end $$;
reset role;
