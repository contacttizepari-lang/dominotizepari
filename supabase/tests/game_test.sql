-- Integration tests for schema.sql. Run on a THROWAWAY database only (see README).
\set ON_ERROR_STOP 1
update public.settings set value = 'true' where key = 'demo_mode';
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-00000000000a', 'a@x.ht', '{"name":"Ana","adult":true}'),
 ('00000000-0000-0000-0000-00000000000b', 'b@x.ht', '{"name":"Bob","adult":true}'),
 ('00000000-0000-0000-0000-00000000000c', 'c@x.ht', '{"name":"Cel","adult":true}'),
 ('00000000-0000-0000-0000-00000000000d', 'd@x.ht', '{"name":"Dan","adult":true}');
-- Real tokens for the test players (demo tokens are a separate wallet since patch-06).
select public._ledger_move(id, 1000 - balance, 'adjust', 'test', null, null, 'test funding', null) from public.profiles where balance < 1000 and not is_bot;
do $$ begin
  insert into auth.users(email, raw_user_meta_data) values ('k@x.ht', '{"name":"Kid","adult":false}');
  raise exception 'FAIL minor accepted';
exception when others then if sqlerrm like 'FAIL%' then raise; end if; end $$;
do $$ begin
  insert into auth.users(email, raw_user_meta_data) values ('k2@x.ht', '{"name":"ana","adult":true}');
  raise exception 'FAIL duplicate name accepted';
exception when others then if sqlerrm like 'FAIL%' then raise; end if; end $$;

create or replace function pg_temp.as_user(u uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', u::text, false);
$$;

-- Play many full matches through the public API, checking invariants at every step.
do $$
declare
  users uuid[] := array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b',
                        '00000000-0000-0000-0000-00000000000c','00000000-0000-0000-0000-00000000000d']::uuid[];
  k int; sz int; md public.match_mode; tg int; tid uuid; t public.game_tables; steps int; h jsonb; mv jsonb; u uuid;
  n_tiles int; n_uniq int; i int; total bigint; kabes_seen int := 0; finishes text[] := '{}';
begin
  for k in 1 .. 80 loop
    sz := case when k % 2 = 0 then 2 else 4 end;
    md := case when k % 4 < 2 then 'pati' else 'pwen' end;
    tg := case when md = 'pati' then (array[1,2,4,6])[1 + k % 4] else (array[5,15,30])[1 + k % 3] end;  -- custom targets too
    perform pg_temp.as_user(users[1]);
    tid := public.table_create(sz, md, tg, 10);
    for i in 2 .. sz loop perform pg_temp.as_user(users[i]); perform public.table_join(tid); end loop;
    steps := 0;
    loop
      steps := steps + 1;
      if steps > 5000 then raise exception 'FAIL match did not finish'; end if;
      select * into t from public.game_tables where id = tid;
      exit when t.status = 'finished';
      if t.status <> 'playing' then raise exception 'FAIL status %', t.status; end if;
      if t.result is not null then
        update public.game_tables set reveal_until = now() - interval '1 second' where id = tid;
        perform pg_temp.as_user(users[1]);
        perform public.game_tick(tid);
        continue;
      end if;
      -- invariants
      for i in 1 .. jsonb_array_length(t.chain) - 1 loop
        if t.chain->(i-1)->>1 <> t.chain->i->>0 then raise exception 'FAIL broken chain'; end if;
      end loop;
      select count(*), count(distinct least(e->>0, e->>1) || greatest(e->>0, e->>1)) into n_tiles, n_uniq from (
        select jsonb_array_elements(tiles) e from public.game_hands where table_id = tid
        union all select jsonb_array_elements(tiles) from public.game_stock where table_id = tid
        union all select jsonb_array_elements(t.chain)) z;
      if n_tiles <> 28 or n_uniq <> 28 then raise exception 'FAIL tiles % %', n_tiles, n_uniq; end if;
      u := users[t.turn + 1];
      perform pg_temp.as_user(u);
      if steps % 9 = 0 then
        -- timer expiry path
        update public.game_tables set deadline = now() - interval '1 second' where id = tid;
        perform public.game_tick(tid);
        continue;
      end if;
      h := public._hand(tid, t.turn);
      mv := public._legal(h, t.chain, t.opening);
      if jsonb_array_length(mv) > 0 then
        mv := mv->(floor(random() * jsonb_array_length(mv)))::int;
        perform public.game_play(tid, (mv->>'i')::int, mv->>'side');
      else
        perform public.game_draw(tid);
      end if;
    end loop;
    finishes := finishes || t.finish::text;
  end loop;
  select sum(balance) into total from public.profiles;
  if total <> 4000 then raise exception 'FAIL tokens not conserved: %', total; end if;
  if exists (select 1 from public.profiles p left join public.ledger l on l.user_id = p.id
             and l.wallet = 'real'
             group by p.id, p.balance having p.balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL ledger mismatch'; end if;
  if (select sum(matches_won) from public.profiles) <> 80 then raise exception 'FAIL wins count'; end if;
  raise notice '80 matches OK, finishes seen: %', (select array_agg(distinct f) from unnest(finishes) f);
end $$;

-- Rules unit checks on the SQL engine
do $$
declare tid uuid;
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
  tid := public.table_create(2, 'pwen', 30, 1);
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000000b');
  perform public.table_join(tid);
  -- force a position: ends 3 and 5, player to move holds only [3,5] → 2 kabès (8 pts)
  update public.game_tables set chain = '[[3,4],[4,5]]', turn = 0, opening = null, stock_count = 0 where id = tid;
  update public.game_hands set tiles = '[[3,5]]' where table_id = tid and seat = 0;
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000000a');
  perform public.game_play(tid, 0, 'L');
  if (select result->>'reason' from public.game_tables where id = tid) <> 'kabes' then raise exception 'FAIL kabes'; end if;
  if (select scores[1] from public.game_tables where id = tid) <> 8 then raise exception 'FAIL kabes points'; end if;
  -- double is never kabès
  update public.game_tables set result = null, chain = '[[3,4],[4,3]]', turn = 0, stock_count = 0 where id = tid;
  update public.game_hands set tiles = '[[3,3]]' where table_id = tid and seat = 0;
  perform public.game_play(tid, 0, 'R');
  if (select result->>'reason' from public.game_tables where id = tid) <> 'doub' then raise exception 'FAIL doub'; end if;
  -- one half fitting both ends is NOT kabès: 6/2 on ends 2 and 2 = tonbe
  update public.game_tables set result = null, chain = '[[2,4],[4,2]]', turn = 0, stock_count = 0, scores = '{0,0}' where id = tid;
  update public.game_hands set tiles = '[[6,2]]' where table_id = tid and seat = 0;
  perform public.game_play(tid, 0, 'R');
  if (select result->>'reason' from public.game_tables where id = tid) <> 'tonbe' then raise exception 'FAIL 6/2 on 2-2 must be tonbe'; end if;
  if (select scores[1] from public.game_tables where id = tid) <> 2 then raise exception 'FAIL tonbe points'; end if;
  -- each half on a different end: 6/2 on ends 6 and 2 = kabès
  update public.game_tables set result = null, chain = '[[6,4],[4,2]]', turn = 0, stock_count = 0, scores = '{0,0}' where id = tid;
  update public.game_hands set tiles = '[[2,6]]' where table_id = tid and seat = 0;
  perform public.game_play(tid, 0, 'R');
  if (select result->>'reason' from public.game_tables where id = tid) <> 'kabes' then raise exception 'FAIL 6/2 on 6-2 must be kabes'; end if;
  -- out of turn / illegal
  update public.game_tables set result = null, chain = '[[1,2]]', turn = 1 where id = tid;
  update public.game_hands set tiles = '[[6,6],[2,5]]' where table_id = tid and seat = 0;
  begin perform public.game_play(tid, 1, 'R'); raise exception 'FAIL out of turn';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  update public.game_tables set turn = 0 where id = tid;
  begin perform public.game_play(tid, 0, 'R'); raise exception 'FAIL illegal';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  -- blocked tie: no winner, nothing counted
  update public.game_hands set tiles = '[[0,2]]' where table_id = tid and seat = 0;
  update public.game_hands set tiles = '[[1,1]]' where table_id = tid and seat = 1;
  update public.game_tables set scores = '{0,0}' where id = tid;
  perform public._blocked(tid);
  if (select result->'winner' from public.game_tables where id = tid) <> 'null'::jsonb then raise exception 'FAIL tie'; end if;
  if (select scores from public.game_tables where id = tid) <> '{0,0}' then raise exception 'FAIL tie scores'; end if;
  perform public._refund_all(tid, 'test');
  raise notice 'rule checks OK';
end $$;

-- Money edge cases
do $$
declare tid uuid; tid2 uuid; pay jsonb; ok boolean;
  a uuid := '00000000-0000-0000-0000-00000000000a'; b uuid := '00000000-0000-0000-0000-00000000000b';
  c uuid := '00000000-0000-0000-0000-00000000000c'; d uuid := '00000000-0000-0000-0000-00000000000d'; bal bigint;
begin
  perform pg_temp.as_user(c);
  select balance into bal from public.profiles where id = c;
  tid := public.table_create(4, 'pati', 1, 50);
  begin perform public.table_create(2, 'pati', 1, 5); raise exception 'FAIL two seats';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  perform public.table_leave(tid);
  if (select balance from public.profiles where id = c) <> bal then raise exception 'FAIL refund'; end if;
  begin perform public.table_create(2, 'pati', 1, 999999); raise exception 'FAIL overdraft';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  -- rematch: both accept → new table seated and started
  perform pg_temp.as_user(a); tid := public.table_create(2, 'pati', 1, 5);
  perform pg_temp.as_user(b); perform public.table_join(tid);
  update public.game_tables set chain = '[[1,2]]', turn = 0, opening = null, stock_count = 0 where id = tid;
  update public.game_hands set tiles = '[[2,4]]' where table_id = tid and seat = 0;
  perform pg_temp.as_user(a); perform public.game_play(tid, 0, 'R');
  if (select status from public.game_tables where id = tid) <> 'finished' then raise exception 'FAIL finish'; end if;
  if public.game_rematch(tid) is not null then raise exception 'FAIL rematch early'; end if;
  perform pg_temp.as_user(b); tid2 := public.game_rematch(tid);
  if tid2 is null or (select status from public.game_tables where id = tid2) <> 'playing' then raise exception 'FAIL rematch'; end if;
  perform public._refund_all(tid2, 'test');
  -- payments: closed by default, then once only
  perform pg_temp.as_user(a);
  begin perform public.payment_create(1::smallint, 'moncash', '3712 3456'); raise exception 'FAIL sales closed';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  update public.token_packs set price_htg = 250 where tokens = 100;
  update public.settings set value = 'true' where key = 'sales_open';
  select balance into bal from public.profiles where id = a;
  pay := public.payment_create((select id from public.token_packs where tokens = 100), 'moncash', '3712 3456');
  if pay->>'phone' <> '+50937123456' then raise exception 'FAIL phone normalize'; end if;
  perform public.payment_submit_ref((pay->>'id')::uuid, 'mc-123456');
  -- admin needs role + aal2
  perform pg_temp.as_user(d);
  begin perform public.admin_payment_confirm((pay->>'id')::uuid); raise exception 'FAIL non-admin';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  update public.profiles set role = 'admin' where id = d;
  perform set_config('request.jwt.claims', '{"aal":"aal1"}', false);
  begin perform public.admin_payment_confirm((pay->>'id')::uuid); raise exception 'FAIL no mfa';
  exception when others then if sqlerrm not like '%mfa_required%' then raise; end if; end;
  perform set_config('request.jwt.claims', '{"aal":"aal2"}', false);
  ok := public.admin_payment_confirm((pay->>'id')::uuid); if not ok then raise exception 'FAIL confirm'; end if;
  ok := public.admin_payment_confirm((pay->>'id')::uuid); if ok then raise exception 'FAIL confirm twice'; end if;
  if (select balance from public.profiles where id = a) <> bal + 100 then raise exception 'FAIL credit'; end if;
  perform pg_temp.as_user(b);
  pay := public.payment_create((select id from public.token_packs where tokens = 100), 'moncash', '+50937000000');
  begin perform public.payment_submit_ref((pay->>'id')::uuid, 'MC-123456'); raise exception 'FAIL ref reuse';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  perform pg_temp.as_user(d);
  begin perform public.admin_adjust(a, 10, 'x'); raise exception 'FAIL no reason';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  perform public.admin_adjust(a, 10, 'Konpansasyon');
  perform public.admin_reset_password(a, 'nouvo-modpas');
  if (select count(*) from public.admin_audit) < 3 then raise exception 'FAIL audit'; end if;
  -- append-only + balance guard
  begin update public.ledger set delta = 1; raise exception 'FAIL ledger update';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin update public.profiles set balance = 999999 where id = a; raise exception 'FAIL direct balance';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  perform set_config('request.jwt.claims', '', false);
  raise notice 'money + admin checks OK';
end $$;

-- RLS as a signed-in player
do $$
declare tid uuid;
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000000a'); tid := public.table_create(2, 'pati', 1, 1);
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000000b'); perform public.table_join(tid);
  perform set_config('tize.test_table', tid::text, false);
end $$;
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
do $$
declare tid uuid := current_setting('tize.test_table')::uuid;
begin
  if (select count(*) from public.profiles) <> 1 then raise exception 'FAIL profiles visible'; end if;
  if (select count(*) from public.game_hands where table_id = tid) <> 1 then raise exception 'FAIL other hand visible'; end if;
  if (select count(*) from public.game_tables where id = tid) <> 1 then raise exception 'FAIL table not visible'; end if;
  begin perform 1 from public.game_stock; raise exception 'FAIL stock readable';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.settings; raise exception 'FAIL settings readable';
  exception when insufficient_privilege then null; end;
  begin update public.game_hands set tiles = '[]' where table_id = tid; raise exception 'FAIL hand write';
  exception when insufficient_privilege then null; end;
  begin update public.profiles set balance = 1; raise exception 'FAIL balance write';
  exception when insufficient_privilege then null; end;
  begin perform public._play(tid, 0, 0, 'R'); raise exception 'FAIL internal fn callable';
  exception when insufficient_privilege then null; end;
  begin perform public._ledger_move(auth.uid(), 100, 'win', null, null, null, null, null); raise exception 'FAIL ledger fn callable';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_users('', 0); raise exception 'FAIL admin fn';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  perform public.game_tick(tid);   -- allowed, harmless before the deadline
  if (select count(*) from public.leaderboard_top(10)) < 1 then raise exception 'FAIL leaderboard'; end if;
  raise notice 'RLS checks OK';
end $$;
reset role;
set role anon;
do $$ begin
  begin perform 1 from public.profiles; raise exception 'FAIL anon profiles';
  exception when insufficient_privilege then null; end;
  begin perform public.table_create(2, 'pati', 1, 1); raise exception 'FAIL anon rpc';
  exception when insufficient_privilege then null; end;
  if not public.name_available('Nouvo') or public.name_available('ana') then raise exception 'FAIL name_available'; end if;
  raise notice 'anon checks OK';
end $$;
reset role;

-- Custom targets: inside the limits accepted, outside refused.
update public.settings set value = 'true' where key = 'demo_mode';
insert into auth.users(id, email, raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000e1', 'e1@x.ht', '{"name":"Eva","adult":true}');
-- Real tokens for the test players (demo tokens are a separate wallet since patch-06).
select public._ledger_move(id, 1000 - balance, 'adjust', 'test', null, null, 'test funding', null) from public.profiles where balance < 1000 and not is_bot;

do $$ declare tid uuid; v int; begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000e1', false);
  foreach v in array array[0, 16, -1] loop
    begin perform public.table_create(2, 'pati', v, 10); raise exception 'FAIL pati target % accepted', v;
    exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  end loop;
  foreach v in array array[4, 201] loop
    begin perform public.table_create(2, 'pwen', v, 10); raise exception 'FAIL pwen target % accepted', v;
    exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  end loop;
  begin perform public.table_create(2, 'pati', null, 10); raise exception 'FAIL null target accepted';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  begin insert into public.game_tables(created_by, size, mode, target, stake, names) values ('00000000-0000-0000-0000-00000000000a', 2, 'pati', 40, 10, '{null,null}');
    raise exception 'FAIL constraint missing';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  tid := public.table_create(2, 'pati', 15, 10);
  perform public.table_leave(tid);
  tid := public.table_create(2, 'pwen', 200, 10);
  perform public.table_leave(tid);
  raise notice 'custom target checks OK';
end $$;
