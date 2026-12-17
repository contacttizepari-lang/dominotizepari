-- Tests for patch-11-online-emoji.sql (everyone online, invite anyone online, table emoji). THROWAWAY database only.
\set ON_ERROR_STOP 1
update public.settings set value = '500' where key = 'demo_bonus';
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000011a1', 'o1@x.ht', '{"name":"Onyx","adult":true}'),
 ('00000000-0000-0000-0000-0000000011a2', 'o2@x.ht', '{"name":"Opal","adult":true}'),
 ('00000000-0000-0000-0000-0000000011a3', 'o3@x.ht', '{"name":"Oscar","adult":true}');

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
declare a uuid := '00000000-0000-0000-0000-0000000011a1'; b uuid := '00000000-0000-0000-0000-0000000011a2';
  c uuid := '00000000-0000-0000-0000-0000000011a3'; tid uuid; n int; l jsonb;
begin
  -- B and C online; A sees both (strangers), not himself.
  perform pg_temp.as_user(b); perform public.heartbeat();
  perform pg_temp.as_user(c); perform public.heartbeat();
  perform pg_temp.as_user(a); perform public.heartbeat();
  select count(*) into n from public.online_players('') x where x->>'name' in ('Opal','Oscar','Onyx');
  if n <> 2 then raise exception 'FAIL online list %', n; end if;
  select count(*) into n from public.online_players('op') x; if n <> 1 then raise exception 'FAIL online search'; end if;
  select x into l from public.online_players('Opal') x; if l->>'relation' <> 'none' then raise exception 'FAIL relation %', l; end if;

  -- C hides: gone from the list, cannot be invited by strangers.
  perform pg_temp.as_user(c); perform public.profile_set_show_online(false);
  perform pg_temp.as_user(a);
  select count(*) into n from public.online_players('Oscar'); if n <> 0 then raise exception 'FAIL hidden shown'; end if;

  -- A invites stranger B (online) to a demo table; B accepts.
  tid := public.table_create(2, 'pati', 1, 50, true);
  perform pg_temp.expect(format('select public.table_invite(%L, %L)', tid, c), 'player_offline');
  perform public.table_invite(tid, b);
  select x into l from public.online_players('Onyx') x;
  perform pg_temp.as_user(b);
  select x into l from public.online_players('Onyx') x;
  if l->'table'->>'id' <> tid::text then raise exception 'FAIL table shown %', l; end if;
  -- Offline stranger cannot be invited.
  update public.presence set last_seen = now() - interval '5 minutes' where user_id = b;
  perform pg_temp.as_user(a);
  perform pg_temp.expect(format('select public.table_invite(%L, %L)', tid, b), 'player_offline');
  update public.presence set last_seen = now() where user_id = b;
  perform pg_temp.as_user(b);
  perform public.invite_respond((select id from public.table_invites where table_id = tid and to_user = b), true);
  if (select status from public.game_tables where id = tid) <> 'playing' then raise exception 'FAIL not started'; end if;

  -- Emoji: seated players only, fixed list, rate limit.
  perform public.table_emote(tid, '🔥');
  perform pg_temp.expect(format('select public.table_emote(%L, %L)', tid, '🔥'), 'emoji_too_fast');
  perform pg_temp.expect(format('select public.table_emote(%L, %L)', tid, 'hello'), 'emoji_invalid');
  perform pg_temp.as_user(c);
  perform pg_temp.expect(format('select public.table_emote(%L, %L)', tid, '👍'), 'not_seated');
  perform pg_temp.as_user(a);
  perform public.table_emote(tid, '😂');
  if (select count(*) from public.table_emotes where table_id = tid) <> 2 then raise exception 'FAIL emote count'; end if;
  if (select seat from public.table_emotes where table_id = tid and user_id = b) <> 1 then raise exception 'FAIL emote seat'; end if;
  raise notice 'online + emoji checks OK';
end $$;

-- RLS: a player not at the table cannot read its emoji; cannot insert directly.
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000011a3', false);
do $$ begin
  if exists (select 1 from public.table_emotes) then raise exception 'FAIL outsider reads emoji'; end if;
  begin insert into public.table_emotes(table_id, user_id, seat, emoji)
      values ((select id from public.game_tables limit 1), '00000000-0000-0000-0000-0000000011a3', 0, '🔥');
    raise exception 'FAIL direct emoji insert'; exception when insufficient_privilege then null; end;
  raise notice 'emoji RLS OK';
end $$;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000011a1', false);
do $$ begin
  if (select count(*) from public.table_emotes) <> 2 then raise exception 'FAIL seated cannot read emoji'; end if;
  raise notice 'emoji seated read OK';
end $$;
reset role;
