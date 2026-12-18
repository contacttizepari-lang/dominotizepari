-- Tests for patch-14-limits-bots.sql (daily demo limits, monthly Pro badge, bots). THROWAWAY database only.
-- Order: supabase_stub.sql, schema.sql, patch-14-limits-bots.sql, then this file.
\set ON_ERROR_STOP 1
update public.settings set value = '5000' where key = 'demo_bonus';
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000014a1', 'l14a@x.ht', '{"name":"Lim14a","adult":true}'),
 ('00000000-0000-0000-0000-0000000014a2', 'l14b@x.ht', '{"name":"Lim14b","adult":true}'),
 ('00000000-0000-0000-0000-0000000014a3', 'l14c@x.ht', '{"name":"Adm14","adult":true}');
update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000014a3';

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
-- Runs a match to the end through the timer (bots play their own moves, the person auto-plays).
create or replace function pg_temp.finish(tid uuid, u uuid) returns int language plpgsql as $$
declare t public.game_tables; steps int := 0; bot_turns int := 0;
begin
  loop
    steps := steps + 1; if steps > 5000 then raise exception 'FAIL match did not finish'; end if;
    select * into t from public.game_tables where id = tid;
    exit when t.status = 'finished';
    if t.result is not null then
      update public.game_tables set reveal_until = now() - interval '1 second' where id = tid;
    else
      if exists (select 1 from public.table_seats where table_id = tid and seat = t.turn and is_bot) then
        bot_turns := bot_turns + 1;
        if t.deadline > now() + interval '3 seconds' then raise exception 'FAIL bot deadline too long %', t.deadline - now(); end if;
      end if;
      update public.game_tables set deadline = now() - interval '1 second' where id = tid;
    end if;
    perform pg_temp.as_user(u);
    perform public.game_tick(tid);
  end loop;
  return bot_turns;
end $$;

do $$
declare a uuid := '00000000-0000-0000-0000-0000000014a1'; b uuid := '00000000-0000-0000-0000-0000000014a2';
  adm uuid := '00000000-0000-0000-0000-0000000014a3';
  tid uuid; tid2 uuid; i int; r jsonb; n int; bots int; until1 timestamptz; pid uuid;
begin
  -- Bots exist, hidden, never Pro.
  select count(*) into bots from public.profiles where is_bot;
  if bots < 3 then raise exception 'FAIL bots %', bots; end if;
  perform pg_temp.as_user(a);
  if exists (select 1 from public.player_search('Bot') x) then raise exception 'FAIL bot visible in search'; end if;
  perform pg_temp.expect('select public.friend_request(''Bot Jak'')', 'player_not_found');

  -- Bot match: starts at once, demo only, 3 bots at a 4-player table.
  tid := public.table_create_bot(4, 'pati', 1, 10);
  if (select status from public.game_tables where id = tid) <> 'playing' then raise exception 'FAIL bot match not started'; end if;
  if not (select is_demo and has_bots from public.game_tables where id = tid) then raise exception 'FAIL bot table flags'; end if;
  if (select count(*) from public.table_seats where table_id = tid and is_bot) <> 3 then raise exception 'FAIL bot seats'; end if;
  perform pg_temp.as_user(b);
  perform pg_temp.expect(format('select public.table_join(%L)', tid), 'table_unavailable');
  -- b can play a bot match at the same time with the same bots.
  tid2 := public.table_create_bot(2, 'pwen', 5, 10);
  if pg_temp.finish(tid2, b) = 0 then raise exception 'FAIL bot never played'; end if;
  if pg_temp.finish(tid, a) = 0 then raise exception 'FAIL bot never played (4p)'; end if;
  if exists (select 1 from public.ledger where table_id in (tid, tid2) and wallet <> 'demo') then raise exception 'FAIL real wallet used'; end if;

  -- Daily limit: 5 bot matches (a has played 1).
  perform pg_temp.as_user(a);
  for i in 2 .. 5 loop
    tid := public.table_create_bot(2, 'pati', 1, 10);
    perform pg_temp.finish(tid, a);
  end loop;
  r := public.play_limits();
  if (r->>'bot_used')::int <> 5 or (r->>'bot_limit')::int <> 5 or (r->>'pro')::boolean then raise exception 'FAIL limits %', r; end if;
  perform pg_temp.expect('select public.table_create_bot(2, ''pati'', 1, 10)', 'bot_daily_limit');
  -- Rematch of a bot match also counts.
  perform pg_temp.expect(format('select public.game_rematch(%L)', tid), 'bot_daily_limit');

  -- Demo with people: separate counter, 5 per day.
  for i in 1 .. 5 loop
    perform pg_temp.as_user(a); tid := public.table_create(2, 'pati', 1, 10, true);
    perform pg_temp.as_user(b); perform public.table_join(tid);
    perform pg_temp.finish(tid, a);
  end loop;
  perform pg_temp.as_user(a);
  perform pg_temp.expect('select public.table_create(2, ''pati'', 1, 10, true)', 'demo_daily_limit');
  -- b played 5 too (+1 bot match): joining a 6th is refused.
  perform pg_temp.as_user(adm);
  tid := public.table_create(2, 'pati', 1, 10, true);
  perform pg_temp.as_user(b);
  perform pg_temp.expect(format('select public.table_join(%L)', tid), 'demo_daily_limit');
  perform pg_temp.as_user(adm); perform public.table_leave(tid);
  -- A table left before it starts does not count.
  perform pg_temp.as_user(adm);
  if (public.play_limits()->>'demo_used')::int <> 0 then raise exception 'FAIL left table counted'; end if;
  -- Real tables have no daily match limit.
  perform public._ledger_move(a, 100, 'adjust', 'test', null, null, 'test', null);
  perform pg_temp.as_user(a); tid := public.table_create(2, 'pati', 1, 10); perform public.table_leave(tid);

  -- Pro: unlimited. Admin gives one month.
  perform pg_temp.as_user(adm);
  perform public.admin_set_pro(a, true, 'test pro');
  select pro_until into until1 from public.profiles where id = a;
  if until1 < now() + interval '29 days' or until1 > now() + interval '31 days' then raise exception 'FAIL pro_until %', until1; end if;
  perform pg_temp.as_user(a);
  r := public.play_limits();
  if not (r->>'pro')::boolean or (r->>'bot_limit')::int <> 0 then raise exception 'FAIL pro limits %', r; end if;
  tid := public.table_create_bot(2, 'pati', 1, 10); perform pg_temp.finish(tid, a);
  tid := public.table_create(2, 'pati', 1, 10, true); perform public.table_leave(tid);
  if (public.pro_lookup(array[a], '{}')->'ids') <> jsonb_build_array(a) then raise exception 'FAIL pro lookup'; end if;

  -- Renewal: refused while more than 7 days left, adds 30 days to the end date.
  update public.settings set value = 'true' where key = 'bazik_payments';
  perform pg_temp.expect('select public.payment_create_badge()', 'badge_already_owned');
  update public.profiles set pro_until = now() + interval '3 days' where id = a;
  r := public.payment_create_badge(); pid := (r->>'id')::uuid;
  update public.payments set gateway = 'bazik' where id = pid;
  if public.bz_payment_settle(pid, null, 'T14', 500, true, '{}') <> 'confirmed' then raise exception 'FAIL settle'; end if;
  select pro_until into until1 from public.profiles where id = a;
  if until1 < now() + interval '32 days' or until1 > now() + interval '34 days' then raise exception 'FAIL renew adds to end %', until1; end if;

  -- Expired: not Pro any more, limits are back.
  update public.profiles set pro_until = now() - interval '1 minute' where id = a;
  if (public.pro_lookup(array[a], '{}')->'ids') <> '[]'::jsonb then raise exception 'FAIL expired still pro'; end if;
  perform pg_temp.expect('select public.table_create_bot(2, ''pati'', 1, 10)', 'bot_daily_limit');
  -- Buying again after expiry: 30 days from now.
  r := public.payment_create_badge(); pid := (r->>'id')::uuid;
  update public.payments set gateway = 'bazik' where id = pid;
  perform public.bz_payment_settle(pid, null, 'T14b', 500, true, '{}');
  select pro_until into until1 from public.profiles where id = a;
  if until1 < now() + interval '29 days' or until1 > now() + interval '31 days' then raise exception 'FAIL buy after expiry %', until1; end if;

  -- Admin cannot unsuspend a bot.
  perform pg_temp.as_user(adm);
  perform pg_temp.expect(format('select public.admin_set_suspended(%L, false)', (select id from public.profiles where is_bot limit 1)), 'player_not_found');

  -- Wallet integrity for everybody (bots included).
  if exists (select p.id from public.profiles p left join public.ledger l on l.user_id = p.id and l.wallet = 'demo'
             group by p.id, p.demo_balance having p.demo_balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL demo ledger'; end if;
  if exists (select p.id from public.profiles p left join public.ledger l on l.user_id = p.id and l.wallet = 'real'
             group by p.id, p.balance having p.balance <> coalesce(sum(l.delta), 0)) then raise exception 'FAIL real ledger'; end if;
  raise notice 'limits + bots checks OK';
end $$;
