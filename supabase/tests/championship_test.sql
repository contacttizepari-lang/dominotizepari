-- Tests for patch-17-championships.sql. THROWAWAY database only.
-- Order: supabase_stub.sql, schema.sql (it includes patch 17), then this file.
\set ON_ERROR_STOP 1
insert into auth.users(id, email, raw_user_meta_data)
select ('00000000-0000-0000-0000-0000000017' || lpad(i::text, 2, '0'))::uuid, 'c' || i || '@x.ht',
       jsonb_build_object('name', 'Champ' || i, 'adult', true)
from generate_series(1, 20) i;
update public.profiles set role = 'admin' where name = 'Champ20';

create or replace function pg_temp.u(i int) returns uuid language sql immutable as $$
  select ('00000000-0000-0000-0000-0000000017' || lpad(i::text, 2, '0'))::uuid $$;
create or replace function pg_temp.as_user(u uuid, aal text default 'aal2') returns void language sql as $$
  select set_config('request.jwt.claim.sub', u::text, false), set_config('request.jwt.claims', json_build_object('aal', aal)::text, false);
$$;
create or replace function pg_temp.expect(p_sql text, p_err text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL expected % from %', p_err, p_sql;
exception when others then
  if sqlerrm like 'FAIL%' then raise; end if;
  if sqlerrm <> p_err then raise exception 'FAIL % gave % instead of %', p_sql, sqlerrm, p_err; end if;
end $$;
create or replace function pg_temp.bal(i int) returns bigint language sql as $$ select balance from public.profiles where id = pg_temp.u(i) $$;
-- Plays a started match to the end through the timer.
create or replace function pg_temp.finish(tid uuid) returns void language plpgsql as $$
declare t public.game_tables; steps int := 0;
begin
  loop
    steps := steps + 1; if steps > 5000 then raise exception 'FAIL match did not finish'; end if;
    select * into t from public.game_tables where id = tid;
    exit when t.status = 'finished';
    if t.status <> 'playing' then raise exception 'FAIL table % is %', tid, t.status; end if;
    if t.result is not null then update public.game_tables set reveal_until = now() - interval '1 second' where id = tid;
    else update public.game_tables set deadline = now() - interval '1 second' where id = tid; end if;
    perform pg_temp.as_user(pg_temp.u(19));
    perform public.game_tick(tid);
  end loop;
end $$;

do $$
declare i int; c uuid; c2 uuid; c3 uuid; m record; t public.game_tables; total0 bigint; total1 bigint; r jsonb; n int;
  w uuid; s uuid; winners int; tid uuid;
begin
  for i in 1 .. 20 loop perform public._ledger_move(pg_temp.u(i), 1000, 'adjust', 'test', null, null, null, null); end loop;
  select sum(balance) into total0 from public.profiles;

  -- only an admin creates, values checked
  perform pg_temp.as_user(pg_temp.u(1));
  perform pg_temp.expect($q$select public.champ_create('Gwo chanpyona', 8, 100, 'pwen', 10, 5)$q$, 'not_admin');
  perform pg_temp.as_user(pg_temp.u(20));
  perform pg_temp.expect($q$select public.champ_create('Gwo chanpyona', 6, 100, 'pwen', 10, 5)$q$, 'invalid_size');
  perform pg_temp.expect($q$select public.champ_create('Gwo chanpyona', 8, 100, 'pwen', 300, 5)$q$, 'invalid_target');
  perform pg_temp.expect($q$select public.champ_create('Gwo chanpyona', 8, 100, 'pwen', 10, 0)$q$, 'championship_noshow');
  c := public.champ_create('Gwo chanpyona', 8, 100, 'pwen', 10, 5);
  if (select rake_percent from public.championships where id = c) <> 10 then raise exception 'FAIL default rake'; end if;

  -- registration: entry leaves the real wallet; leave = refund; full = refused
  for i in 1 .. 8 loop perform pg_temp.as_user(pg_temp.u(i)); perform public.champ_join(c); end loop;
  if pg_temp.bal(1) <> 900 then raise exception 'FAIL entry not taken: %', pg_temp.bal(1); end if;
  perform pg_temp.as_user(pg_temp.u(1));
  perform pg_temp.expect(format('select public.champ_join(%L)', c), 'championship_already_in');
  perform pg_temp.as_user(pg_temp.u(9));
  perform pg_temp.expect(format('select public.champ_join(%L)', c), 'championship_full');
  perform pg_temp.as_user(pg_temp.u(8)); perform public.champ_leave(c);
  if pg_temp.bal(8) <> 1000 then raise exception 'FAIL leave refund'; end if;
  perform pg_temp.as_user(pg_temp.u(20));
  perform pg_temp.expect(format('select public.champ_start(%L)', c), 'championship_not_full');
  perform pg_temp.as_user(pg_temp.u(8)); perform public.champ_join(c);
  if (select pot from public.championships where id = c) <> 800 then raise exception 'FAIL pot'; end if;
  r := (select x from public.champ_list() x where (x->>'id')::uuid = c);
  if (r->>'prize_first')::int <> 620 or (r->>'rake')::int <> 80 or (r->>'prize_second')::int <> 100 or (r->>'players')::int <> 8
     or not (r->>'entered')::boolean then raise exception 'FAIL list %', r; end if;

  -- start: random pairs, 4 tables, both players seated, nothing paid at the table
  perform pg_temp.as_user(pg_temp.u(1));
  perform pg_temp.expect(format('select public.champ_start(%L)', c), 'not_admin');
  perform pg_temp.as_user(pg_temp.u(20));
  if public.champ_start(c) <> 4 then raise exception 'FAIL start'; end if;
  perform pg_temp.as_user(pg_temp.u(9));
  perform pg_temp.expect(format('select public.champ_join(%L)', c), 'championship_closed');
  perform pg_temp.as_user(pg_temp.u(1));
  perform pg_temp.expect(format('select public.champ_leave(%L)', c), 'championship_started');
  if (select count(*) from public.championship_matches where champ_id = c and round = 1 and status = 'waiting') <> 4 then raise exception 'FAIL matches'; end if;
  if (select count(*) from public.game_tables where championship_id = c and status = 'waiting' and pot = 0) <> 4 then raise exception 'FAIL tables'; end if;
  if (select count(distinct u) from (select p1 u from public.championship_matches where champ_id = c union all select p2 from public.championship_matches where champ_id = c) z) <> 8 then
    raise exception 'FAIL pairing';
  end if;
  if pg_temp.bal(1) <> 900 then raise exception 'FAIL money moved at start'; end if;

  -- money guards: no leave, no admin cancel of the table, no other table while a match waits
  select * into m from public.championship_matches where champ_id = c and slot = 0;
  perform pg_temp.as_user(m.p1);
  if public.my_table() <> m.table_id then raise exception 'FAIL my_table'; end if;
  perform pg_temp.expect(format('select public.table_leave(%L)', m.table_id), 'championship_table');
  perform pg_temp.expect($q$select public.table_create(2, 'pwen', 10, 10)$q$, 'championship_match_pending');
  perform pg_temp.as_user(pg_temp.u(20));
  perform pg_temp.expect(format('select public.admin_cancel_table(%L)', m.table_id), 'championship_table');
  perform pg_temp.as_user(pg_temp.u(9));
  perform pg_temp.expect(format('select public.table_join(%L)', m.table_id), 'table_full');
  perform pg_temp.expect(format('select public.champ_ready(%L)', m.table_id), 'not_seated');

  -- slot 0: both show up and play
  perform pg_temp.as_user(m.p1);
  if public.champ_ready(m.table_id)->>'status' <> 'waiting' then raise exception 'FAIL ready 1'; end if;
  perform pg_temp.as_user(m.p2);
  if public.champ_ready(m.table_id)->>'status' <> 'playing' then raise exception 'FAIL ready 2'; end if;
  select * into t from public.game_tables where id = m.table_id;
  if t.status <> 'playing' or t.prize <> 0 or t.rake <> 0 then raise exception 'FAIL table start %', t.status; end if;
  -- a spectator sees the table but no hand
  perform pg_temp.as_user(pg_temp.u(15));
  set local role authenticated;
  if (select count(*) from public.game_tables where id = m.table_id) <> 1 then raise exception 'FAIL spectator table'; end if;
  if (select count(*) from public.game_hands where table_id = m.table_id) <> 0 then raise exception 'FAIL spectator sees a hand'; end if;
  if (select count(*) from public.championships where id = c) <> 1 then raise exception 'FAIL championships RLS'; end if;
  reset role;
  -- patch-19: players read championships only; entries and matches only through the champ_* functions
  if has_table_privilege('authenticated', 'public.championship_entries', 'select')
     or has_table_privilege('authenticated', 'public.championship_matches', 'select')
     or has_table_privilege('authenticated', 'public.championship_matches', 'truncate')
     or has_table_privilege('authenticated', 'public.championships', 'truncate')
     or has_table_privilege('anon', 'public.championships', 'select') then
    raise exception 'FAIL championship table grants';
  end if;
  perform pg_temp.finish(m.table_id);
  select * into m from public.championship_matches where id = m.id;
  if m.status <> 'done' or m.winner_id is null or m.forfeit is not null then raise exception 'FAIL slot 0 result'; end if;
  perform pg_temp.as_user(m.winner_id);
  perform pg_temp.expect(format('select public.game_rematch(%L)', m.table_id), 'championship_table');
  if (select count(*) from public.championship_matches where champ_id = c and round = 2) <> 0 then raise exception 'FAIL round 2 too early'; end if;

  -- slot 1: only p2 shows up -> p1 disqualified when the time is up
  select * into m from public.championship_matches where champ_id = c and round = 1 and slot = 1;
  perform pg_temp.as_user(m.p2); perform public.champ_ready(m.table_id);
  perform pg_temp.as_user(pg_temp.u(15));
  if public.champ_tick(c) <> 0 then raise exception 'FAIL tick too early'; end if;
  update public.championship_matches set deadline = now() - interval '1 second' where id = m.id;
  perform pg_temp.as_user(m.p1);
  if public.champ_ready(m.table_id)->>'status' <> 'late' then raise exception 'FAIL late'; end if;
  perform pg_temp.as_user(pg_temp.u(15));
  if public.champ_tick(c) <> 0 then raise exception 'FAIL tick after late'; end if;
  select * into m from public.championship_matches where id = m.id;
  if m.winner_id <> m.p2 or m.forfeit <> 'noshow' then raise exception 'FAIL noshow winner'; end if;
  if (select status from public.game_tables where id = m.table_id) <> 'finished' then raise exception 'FAIL noshow table'; end if;
  -- slots 0 and 1 done -> semi-final 0 opens with both winners
  select * into m from public.championship_matches where champ_id = c and round = 2 and slot = 0;
  if not found or m.p1 <> (select winner_id from public.championship_matches where champ_id = c and round = 1 and slot = 0)
     or m.p2 <> (select winner_id from public.championship_matches where champ_id = c and round = 1 and slot = 1) then
    raise exception 'FAIL semi-final pairing';
  end if;

  -- slot 2: nobody shows up -> one drawn at random; slot 3 played
  select * into m from public.championship_matches where champ_id = c and round = 1 and slot = 2;
  update public.championship_matches set deadline = now() - interval '1 second' where id = m.id;
  perform public.champ_tick_all();
  select * into m from public.championship_matches where id = m.id;
  if m.forfeit <> 'both_noshow' or m.winner_id not in (m.p1, m.p2) then raise exception 'FAIL both noshow'; end if;
  select * into m from public.championship_matches where champ_id = c and round = 1 and slot = 3;
  perform pg_temp.as_user(m.p1); perform public.champ_ready(m.table_id);
  perform pg_temp.as_user(m.p2); perform public.champ_ready(m.table_id);
  perform pg_temp.finish(m.table_id);

  -- semi-finals and final, played
  for n in 2 .. 3 loop
    for m in select * from public.championship_matches where champ_id = c and round = n order by slot loop
      perform pg_temp.as_user(m.p1); perform public.champ_ready(m.table_id);
      perform pg_temp.as_user(m.p2); perform public.champ_ready(m.table_id);
      perform pg_temp.finish(m.table_id);
    end loop;
    if n = 2 and (select count(*) from public.championship_matches where champ_id = c and round = 3) <> 1 then raise exception 'FAIL final not created'; end if;
  end loop;
  select winner_id, second_id into w, s from public.championships where id = c and status = 'finished';
  if w is null then raise exception 'FAIL not finished'; end if;
  if (select balance from public.profiles where id = w) <> 900 + 620 then raise exception 'FAIL winner paid %', (select balance from public.profiles where id = w); end if;
  if (select balance from public.profiles where id = s) <> 900 + 100 then raise exception 'FAIL second paid'; end if;
  select sum(balance) into total1 from public.profiles;
  if total0 - total1 <> 80 then raise exception 'FAIL platform should keep 80, kept %', total0 - total1; end if;
  if exists (select 1 from public.championship_entries where champ_id = c and status = 'held') then raise exception 'FAIL entries held'; end if;
  if exists (select 1 from public.table_seats ts join public.game_tables gt on gt.id = ts.table_id where gt.championship_id = c and ts.status = 'held') then
    raise exception 'FAIL seat still held';
  end if;
  -- champion badge (patch-18): one month, shown by pro_lookup
  if (select champion_wins from public.profiles where id = w) <> 1
     or (select champion_until from public.profiles where id = w) not between now() + interval '29 days' and now() + interval '31 days' then
    raise exception 'FAIL champion badge';
  end if;
  if exists (select 1 from public.profiles where id = s and champion_until is not null) then raise exception 'FAIL 2nd got the badge'; end if;
  perform pg_temp.as_user(pg_temp.u(15));
  r := public.pro_lookup(array[w, s], array[(select name::text from public.profiles where id = w)]);
  if r->'champ_ids' <> jsonb_build_array(w) or jsonb_array_length(r->'champ_names') <> 1 then raise exception 'FAIL pro_lookup champ %', r; end if;
  r := public.champ_get(c);
  if jsonb_array_length(r->'matches') <> 7 or jsonb_array_length(r->'entries') <> 8 or r->>'winner_name' is null then raise exception 'FAIL champ_get %', r; end if;
  perform pg_temp.as_user(w);
  if public.my_table() is not null then raise exception 'FAIL my_table after'; end if;
  perform pg_temp.as_user(pg_temp.u(20));
  perform pg_temp.expect(format('select public.champ_cancel(%L)', c), 'championship_closed');

  -- not full: admin cancels -> refunds
  c2 := public.champ_create('Ti chanpyona', 8, 50, 'pati', 3, 10);
  for i in 9 .. 11 loop perform pg_temp.as_user(pg_temp.u(i)); perform public.champ_join(c2); end loop;
  if pg_temp.bal(9) <> 950 then raise exception 'FAIL c2 entry'; end if;
  perform pg_temp.as_user(pg_temp.u(20));
  if public.champ_cancel(c2, 'pa ase moun') <> 3 then raise exception 'FAIL cancel count'; end if;
  if pg_temp.bal(9) <> 1000 then raise exception 'FAIL cancel refund'; end if;

  -- not full when registration ends -> refunds by the timer
  c2 := public.champ_create('Chanpyona dat', 8, 50, 'pwen', 5, 10, null, now() + interval '1 hour');
  perform pg_temp.as_user(pg_temp.u(12)); perform public.champ_join(c2);
  update public.championships set reg_closes_at = now() - interval '1 second' where id = c2;
  perform pg_temp.as_user(pg_temp.u(13));
  perform pg_temp.expect(format('select public.champ_join(%L)', c2), 'championship_closed');
  perform public.champ_tick_all();
  if (select status from public.championships where id = c2) <> 'cancelled' or pg_temp.bal(12) <> 1000 then raise exception 'FAIL auto cancel'; end if;

  -- running championship cancelled by the admin -> everyone gets the full entry back, tables closed
  perform pg_temp.as_user(pg_temp.u(20));
  c3 := public.champ_create('Chanpyona 16', 16, 10, 'pwen', 5, 10, 15);
  for i in 1 .. 16 loop perform pg_temp.as_user(pg_temp.u(i)); perform public.champ_join(c3); end loop;
  perform pg_temp.as_user(pg_temp.u(20));
  if public.champ_start(c3) <> 8 then raise exception 'FAIL 16 start'; end if;
  select * into m from public.championship_matches where champ_id = c3 and slot = 0;
  perform pg_temp.as_user(m.p1); perform public.champ_ready(m.table_id);
  perform pg_temp.as_user(m.p2); perform public.champ_ready(m.table_id);
  perform pg_temp.as_user(pg_temp.u(20));
  if public.champ_cancel(c3, 'tès') <> 16 then raise exception 'FAIL cancel running'; end if;
  if exists (select 1 from public.game_tables where championship_id = c3 and status <> 'cancelled') then raise exception 'FAIL tables not closed'; end if;
  select sum(balance) into total1 from public.profiles;
  if total0 - total1 <> 80 then raise exception 'FAIL money after cancel: %', total0 - total1; end if;
  -- after the cancel, players can sit at normal tables again
  perform pg_temp.as_user(m.p1);
  tid := public.table_create(2, 'pwen', 10, 10);
  perform public.table_leave(tid);

  -- integrity: every balance equals its ledger
  if exists (select 1 from public.profiles p left join public.ledger l on l.user_id = p.id and l.wallet = 'real'
             group by p.id, p.balance having p.balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL ledger integrity'; end if;
  raise notice 'championship tests OK';
end $$;
