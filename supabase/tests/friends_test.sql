-- Tests for patch-07-friends.sql (friends, online, table invitations). THROWAWAY database only.
-- Order: supabase_stub.sql, schema.sql (or schema + patches), then this file.
\set ON_ERROR_STOP 1
update public.settings set value = '500' where key = 'demo_bonus';
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000000f1', 'f1@x.ht', '{"name":"Fanfan","adult":true}'),
 ('00000000-0000-0000-0000-0000000000f2', 'f2@x.ht', '{"name":"Fito","adult":true}'),
 ('00000000-0000-0000-0000-0000000000f3', 'f3@x.ht', '{"name":"Gary","adult":true}');

create or replace function pg_temp.as_user(u uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', u::text, false);
$$;
create or replace function pg_temp.expect(p_sql text, p_err text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL expected % from %', p_err, p_sql;
exception when others then
  if sqlerrm like 'FAIL%' then raise; end if;
  if sqlerrm <> p_err then raise exception 'FAIL % gave % instead of %', p_sql, sqlerrm, p_err; end if;
end $$;

do $$
declare a uuid := '00000000-0000-0000-0000-0000000000f1'; b uuid := '00000000-0000-0000-0000-0000000000f2';
  c uuid := '00000000-0000-0000-0000-0000000000f3'; l jsonb; tid uuid; inv bigint; n int;
begin
  -- Search by start of name, case-insensitive, never yourself.
  perform pg_temp.as_user(a);
  select count(*) into n from public.player_search('fi'); if n <> 1 then raise exception 'FAIL search fi %', n; end if;
  select count(*) into n from public.player_search('fa'); if n <> 0 then raise exception 'FAIL search finds self'; end if;
  select count(*) into n from public.player_search('%'); if n <> 0 then raise exception 'FAIL wildcard search'; end if;

  -- Request, duplicate, self, unknown.
  if public.friend_request('fito') <> 'pending' then raise exception 'FAIL request'; end if;
  perform pg_temp.expect($q$ select public.friend_request('Fito') $q$, 'friend_request_pending');
  perform pg_temp.expect($q$ select public.friend_request('Fanfan') $q$, 'cannot_friend_self');
  perform pg_temp.expect($q$ select public.friend_request('Nobody') $q$, 'player_not_found');
  select x into l from public.friends_list() x; if l->>'status' <> 'outgoing' then raise exception 'FAIL outgoing %', l; end if;
  if (l->>'online')::boolean or l->'last_seen' <> 'null'::jsonb then raise exception 'FAIL presence shown before accept'; end if;

  -- B sees the incoming request; only B can accept.
  perform pg_temp.expect(format('select public.friend_respond(%L, true)', b), 'friend_request_not_found');
  perform pg_temp.as_user(b);
  select x into l from public.friends_list() x; if l->>'status' <> 'incoming' then raise exception 'FAIL incoming'; end if;
  perform public.friend_respond(a, true);
  perform pg_temp.expect($q$ select public.friend_request('Fanfan') $q$, 'already_friends');

  -- Online: heartbeat makes A online for B; presence_off makes A offline.
  perform pg_temp.as_user(a); perform public.heartbeat();
  perform pg_temp.as_user(b);
  select x into l from public.friends_list() x;
  if l->>'status' <> 'friend' or not (l->>'online')::boolean then raise exception 'FAIL online %', l; end if;
  perform pg_temp.as_user(a); perform public.presence_off();
  perform pg_temp.as_user(b);
  select x into l from public.friends_list() x; if (l->>'online')::boolean then raise exception 'FAIL still online'; end if;
  update public.presence set last_seen = now() where user_id = a;

  -- C is not a friend: no presence, cannot be invited.
  perform pg_temp.as_user(c);
  select count(*) into n from public.friends_list(); if n <> 0 then raise exception 'FAIL stranger list'; end if;

  -- Decline: the same person waits before asking again; the other side may ask.
  perform public.friend_request('Fanfan');
  perform pg_temp.as_user(a); perform public.friend_respond(c, false);
  perform pg_temp.as_user(c); perform pg_temp.expect($q$ select public.friend_request('Fanfan') $q$, 'friend_request_wait');
  perform pg_temp.as_user(a); if public.friend_request('Gary') <> 'pending' then raise exception 'FAIL re-ask by other side'; end if;
  -- Mutual request = accepted.
  perform pg_temp.as_user(c); if public.friend_request('Fanfan') <> 'accepted' then raise exception 'FAIL mutual'; end if;
  perform pg_temp.as_user(a); perform public.friend_remove(c);
  select count(*) into n from public.friends_list(); if n <> 1 then raise exception 'FAIL remove %', n; end if;

  -- Invitation: A creates a demo table, invites B; B sees it and accepts = seated, stake taken.
  perform pg_temp.as_user(a);
  tid := public.table_create(2, 'pati', 1, 100, true);
  perform pg_temp.expect(format('select public.table_invite(%L, %L)', tid, c), 'player_offline');   -- stranger and offline
  inv := public.table_invite(tid, b);
  if public.table_invite(tid, b) <> inv then raise exception 'FAIL duplicate invite'; end if;
  select x into l from public.friends_list() x;
  perform pg_temp.as_user(c);
  perform pg_temp.expect(format('select public.invite_respond(%s, true)', inv), 'invite_not_found');
  perform pg_temp.expect(format('select public.table_invite(%L, %L)', tid, a), 'not_seated');
  perform pg_temp.as_user(b);
  select x into l from public.my_invites() x;
  if l->>'from' <> 'Fanfan' or (l->>'stake')::int <> 100 or not (l->>'is_demo')::boolean then raise exception 'FAIL my_invites %', l; end if;
  -- Friend sees A at a table.
  select x into l from public.friends_list() x; if l->'table'->>'id' <> tid::text then raise exception 'FAIL friend table %', l; end if;
  if public.invite_respond(inv, true) <> tid then raise exception 'FAIL accept'; end if;
  if not exists (select 1 from public.table_seats where table_id = tid and user_id = b) then raise exception 'FAIL not seated'; end if;
  if (select demo_balance from public.profiles where id = b) <> 400 then raise exception 'FAIL stake'; end if;
  perform pg_temp.expect(format('select public.invite_respond(%s, true)', inv), 'invite_not_found');
  select count(*) into n from public.my_invites(); if n <> 0 then raise exception 'FAIL invite still listed'; end if;

  -- Ledger still balanced for both wallets.
  if exists (select 1 from public.profiles p left join public.ledger l2 on l2.user_id = p.id group by p.id, p.balance, p.demo_balance
             having p.balance <> coalesce(sum(l2.delta) filter (where l2.wallet = 'real'), 0)
                 or p.demo_balance <> coalesce(sum(l2.delta) filter (where l2.wallet = 'demo'), 0)) then
    raise exception 'FAIL ledger';
  end if;
  raise notice 'friends checks OK';
end $$;

-- Players cannot write these tables or read presence directly.
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000f3', false);
do $$ begin
  begin insert into public.friendships(user_a, user_b, requester, status) values
    ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000f3', '00000000-0000-0000-0000-0000000000f3', 'accepted');
    raise exception 'FAIL direct friendship insert'; exception when insufficient_privilege then null; end;
  begin perform 1 from public.presence; raise exception 'FAIL presence readable'; exception when insufficient_privilege then null; end;
  begin perform public._is_online('00000000-0000-0000-0000-0000000000f1'); raise exception 'FAIL internal callable'; exception when insufficient_privilege then null; end;
  if exists (select 1 from public.friendships where '00000000-0000-0000-0000-0000000000f3' not in (user_a, user_b)) then raise exception 'FAIL reads other friendships'; end if;
  if exists (select 1 from public.table_invites) then raise exception 'FAIL stranger reads invites'; end if;
  raise notice 'friends RLS OK';
end $$;
reset role;
