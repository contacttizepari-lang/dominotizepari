-- Tests for patch-06-demo.sql (demo tokens separate from real tokens). THROWAWAY database only.
-- Order: supabase_stub.sql, schema.sql (or schema + patches), then this file.
\set ON_ERROR_STOP 1
update public.settings set value = '500' where key = 'demo_bonus';
update public.settings set value = '10' where key = 'rake_percent';
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000000d1', 'd1@x.ht', '{"name":"Demo1","adult":true}'),
 ('00000000-0000-0000-0000-0000000000d2', 'd2@x.ht', '{"name":"Demo2","adult":true}');

create or replace function pg_temp.as_user(u uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', u::text, false);
$$;

do $$
declare a uuid := '00000000-0000-0000-0000-0000000000d1'; b uuid := '00000000-0000-0000-0000-0000000000d2';
  tid uuid; t public.game_tables; steps int := 0; h jsonb; u uuid; mv jsonb; won_before int;
begin
  -- New players: demo tokens only, no real tokens.
  if (select balance from public.profiles where id = a) <> 0 then raise exception 'FAIL real balance given at signup'; end if;
  if (select demo_balance from public.profiles where id = a) <> 500 then raise exception 'FAIL demo bonus'; end if;

  -- Real table refused (no real tokens), demo table accepted.
  perform pg_temp.as_user(a);
  begin perform public.table_create(2, 'pati', 1, 100); raise exception 'FAIL real table without real tokens';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; if sqlerrm <> 'insufficient_tokens' then raise exception 'FAIL wrong error %', sqlerrm; end if; end;
  tid := public.table_create(2, 'pati', 1, 100, true);
  if not (select is_demo from public.game_tables where id = tid) then raise exception 'FAIL not demo'; end if;
  if (select demo_balance from public.profiles where id = a) <> 400 then raise exception 'FAIL demo stake'; end if;
  perform pg_temp.as_user(b); perform public.table_join(tid);
  select matches_won into won_before from public.profiles where id = a;

  -- Play to the end (timer path: every turn expires, the server plays for the player).
  loop
    steps := steps + 1; if steps > 5000 then raise exception 'FAIL demo match did not finish'; end if;
    select * into t from public.game_tables where id = tid;
    exit when t.status = 'finished';
    if t.result is not null then
      update public.game_tables set reveal_until = now() - interval '1 second' where id = tid;
    else
      update public.game_tables set deadline = now() - interval '1 second' where id = tid;
    end if;
    perform pg_temp.as_user(a);
    perform public.game_tick(tid);
  end loop;
  if (select rake from public.game_tables where id = tid) <> 0 then raise exception 'FAIL rake on demo'; end if;
  if (select demo_balance from public.profiles where id = a) + (select demo_balance from public.profiles where id = b) <> 1000 then raise exception 'FAIL demo not conserved'; end if;
  if (select balance from public.profiles where id = a) <> 0 or (select balance from public.profiles where id = b) <> 0 then raise exception 'FAIL real touched'; end if;
  if (select sum(matches_played) from public.profiles where id in (a, b)) <> 0 then raise exception 'FAIL demo counted in stats'; end if;
  if exists (select 1 from public.ledger where table_id = tid and wallet <> 'demo') then raise exception 'FAIL demo ledger wallet'; end if;

  -- Refill (patch-16): tops up to demo_bonus, once a calendar month. Sign-up tokens don't count.
  -- The loser of the match above refills; the winner's wallet is full, so nothing happens for them.
  u := case when (select demo_balance from public.profiles where id = a) < 500 then a else b end;
  perform pg_temp.as_user(u);
  if public.demo_refill() <> 500 then raise exception 'FAIL refill amount'; end if;
  if not (public.play_limits()->>'refill_used')::boolean then raise exception 'FAIL refill_used'; end if;
  perform public._ledger_move(u, -100, 'demo', 'test', null, null, 'test', null);
  begin perform public.demo_refill(); raise exception 'FAIL refill not limited';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; if sqlerrm <> 'demo_refill_wait' then raise exception 'FAIL refill error %', sqlerrm; end if; end;
  perform public._ledger_move(u, 100, 'demo', 'test', null, null, 'test', null);

  -- Demo tokens can never be withdrawn or used on a real table, admin adjust only touches real.
  begin perform public._ledger_move(a, -10, 'withdrawal', 'x', tid, null, null, null); raise exception 'FAIL withdrawal from demo';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  -- Real table works once the player has real tokens; demo wallet untouched.
  perform public._ledger_move(a, 300, 'adjust', 'test', null, null, 'test', null);
  perform pg_temp.as_user(a);
  tid := public.table_create(2, 'pati', 1, 100);
  if (select is_demo from public.game_tables where id = tid) then raise exception 'FAIL real table is demo'; end if;
  if (select balance from public.profiles where id = a) <> 200 then raise exception 'FAIL real stake'; end if;
  perform public.table_leave(tid);
  if (select balance from public.profiles where id = a) <> 300 then raise exception 'FAIL real refund'; end if;
  -- Direct writes refused.
  begin update public.profiles set demo_balance = 99999 where id = a; raise exception 'FAIL direct demo write';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  -- Wallet integrity.
  if exists (select p.id from public.profiles p left join public.ledger l on l.user_id = p.id and l.wallet = 'demo'
             group by p.id, p.demo_balance having p.demo_balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL demo ledger'; end if;
  if exists (select p.id from public.profiles p left join public.ledger l on l.user_id = p.id and l.wallet = 'real'
             group by p.id, p.balance having p.balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL real ledger'; end if;
  raise notice 'demo wallet checks OK';
exception when others then raise;
end $$;
